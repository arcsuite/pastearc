import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import AppCore
import CoreModels
import ContentIntelligence
import PasteDispatch
import StorageEngine
import PlatformServices

/// Lightweight main-actor cache preserving HTML source for transient external rich-text drags
/// so `CSV → MD` and `To .md File` work seamlessly without touching SQLite.

extension RadialMorphOrchestrator {
    // MARK: - Text-to-File Export & Content-Aware File Transforms

    func exportTextToDropFileAsync(_ item: ClipItem, fileExtension: String) async -> RadialMorphExecutionResult {
        var content = item.plainTextPreview
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showTransientFeedback("Nothing to export")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Empty text")
        }

        if fileExtension == "md" {
            if item.kind == .code {
                let detected = CodeLanguageDetector.detect(in: content)
                let langTag = detected == .unknown ? "" : detected.rawValue
                let fence = RadialActionEngine.safeMarkdownFence(for: content)
                content = "\(fence)\(langTag)\n\(content)\n\(fence)\n"
            } else if item.kind == .richText {
                var htmlStr = ExternalDragHTMLCache.html(forHash: item.contentHash)
                if htmlStr == nil, let blobRef = item.blobReference, let blobStore {
                    let blobData = try? await blobStore.load(reference: blobRef)
                    htmlStr = blobData.flatMap { String(data: $0, encoding: .utf8) }
                }
                if let htmlStr, let converted = TabularConverter.htmlToMarkdown(htmlStr) {
                    content = converted
                }
            }
        }

        let stem = Self.sanitizedFilenameStem(from: item.title ?? content, fallback: "Note")
        Self.pruneStaleTempFiles()
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let fileURL = outDir.appendingPathComponent("\(stem).\(fileExtension)")
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            let byteSize = content.utf8.count
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)

            PasteboardCoordinator.shared.writeFileURLs([fileURL])
            FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
            showTransientFeedback("Created \(fileURL.lastPathComponent) (\(sizeStr))")

            let chained = ClipItem(
                contentHash: "chain-\(UUID().uuidString)",
                kind: .file,
                title: fileURL.lastPathComponent,
                plainTextPreview: fileURL.lastPathComponent,
                sourceBundleID: item.sourceBundleID,
                sourceAppName: item.sourceAppName,
                payloadByteSize: byteSize,
                fileURLStrings: [fileURL.absoluteString]
            )
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: ".\(fileExtension) · \(sizeStr)",
                previewSnippet: "\(fileURL.lastPathComponent) (\(sizeStr))",
                chainedItem: chained,
                payloadOverride: .fileURLs([fileURL])
            )
        } catch {
            showTransientFeedback("Could not create .\(fileExtension) file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Export failed")
        }
    }

    func extractTextFromFilesAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            showTransientFeedback("File no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }

        let extracted: String? = await Task.detached(priority: .userInitiated) {
            var chunks: [String] = []
            for url in urls.prefix(5) {
                if let text = Self.readReadableText(from: url), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    chunks.append(urls.count > 1 ? "=== \(url.lastPathComponent) ===\n\(text)" : text)
                }
            }
            let joined = chunks.joined(separator: "\n\n")
            return joined.isEmpty ? nil : joined
        }.value

        guard let extracted else {
            showTransientFeedback("No readable text in file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No readable text")
        }

        let charStr = "\(extracted.count) chars"
        copyCustomText(extracted, label: "Extracted Text (\(charStr))")
        return Self.makeTextResult(extracted, sourceItem: item, fallbackTitle: "Extracted Text")
    }

    func convertFileToMarkdownDropFileAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("File no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }

        let converted: (markdown: String, stem: String)? = await Task.detached(priority: .userInitiated) {
            let ext = first.pathExtension.lowercased()
            let stem = first.deletingPathExtension().lastPathComponent
            if ext == "xlsx", let mdTable = XLSXTableExtractor.extractMarkdownTable(from: first) {
                return (mdTable, stem)
            }
            if (ext == "csv" || ext == "tsv"), let raw = try? String(contentsOf: first, encoding: .utf8),
               let mdTable = TabularConverter.delimitedToMarkdown(raw) {
                return (mdTable, stem)
            }
            if (ext == "html" || ext == "htm"), let raw = try? String(contentsOf: first, encoding: .utf8),
               let md = TabularConverter.htmlToMarkdown(raw) {
                return (md, stem)
            }
            if let text = Self.readReadableText(from: first), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let title = "# \(stem)\n\n"
                let body = (ext == "md" || ext == "markdown") ? text : (title + text)
                return (body, stem)
            }
            return nil
        }.value

        guard let converted else {
            showTransientFeedback("Cannot convert this file to Markdown")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Unsupported file type")
        }

        Self.pruneStaleTempFiles()
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let safeStem = Self.sanitizedFilenameStem(from: converted.stem, fallback: "Converted")
            let mdURL = outDir.appendingPathComponent("\(safeStem).md")
            try converted.markdown.write(to: mdURL, atomically: true, encoding: .utf8)
            let byteSize = converted.markdown.utf8.count
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)

            PasteboardCoordinator.shared.writeFileURLs([mdURL])
            FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
            showTransientFeedback("Converted to \(mdURL.lastPathComponent) (\(sizeStr))")

            let chained = ClipItem(
                contentHash: "chain-\(UUID().uuidString)",
                kind: .file,
                title: mdURL.lastPathComponent,
                plainTextPreview: mdURL.lastPathComponent,
                sourceBundleID: item.sourceBundleID,
                sourceAppName: item.sourceAppName,
                payloadByteSize: byteSize,
                fileURLStrings: [mdURL.absoluteString]
            )
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: ".md · \(sizeStr)",
                previewSnippet: "\(mdURL.lastPathComponent) (\(sizeStr))",
                chainedItem: chained,
                payloadOverride: .fileURLs([mdURL])
            )
        } catch {
            showTransientFeedback("Could not write Markdown file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Conversion failed")
        }
    }

    func compressFilesToZIPAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            showTransientFeedback("File no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }

        Self.pruneStaleTempFiles()
        let zipResult: (zipURL: URL, byteSize: Int)? = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let outDir = fm.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                let baseName: String
                let sourceToZip: URL
                if urls.count == 1 {
                    sourceToZip = urls[0]
                    baseName = urls[0].deletingPathExtension().lastPathComponent
                } else {
                    let stagingDir = outDir.appendingPathComponent("Archive-\(urls.count)-Items", isDirectory: true)
                    try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                    for u in urls {
                        let dest = stagingDir.appendingPathComponent(u.lastPathComponent)
                        try? fm.copyItem(at: u, to: dest)
                    }
                    sourceToZip = stagingDir
                    baseName = "Archive-\(urls.count)-Items"
                }

                let safeName = Self.sanitizedFilenameStem(from: baseName, fallback: "Archive")
                let zipURL = outDir.appendingPathComponent("\(safeName).zip")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", sourceToZip.path, zipURL.path]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0,
                      fm.fileExists(atPath: zipURL.path) else {
                    return nil
                }
                let size = (try? zipURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return (zipURL, size)
            } catch {
                return nil
            }
        }.value

        guard let zipResult else {
            showTransientFeedback("Could not create ZIP archive")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "ZIP failed")
        }

        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(zipResult.byteSize), countStyle: .file)
        PasteboardCoordinator.shared.writeFileURLs([zipResult.zipURL])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Created \(zipResult.zipURL.lastPathComponent) (\(sizeStr))")

        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .file,
            title: zipResult.zipURL.lastPathComponent,
            plainTextPreview: zipResult.zipURL.lastPathComponent,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            payloadByteSize: zipResult.byteSize,
            fileURLStrings: [zipResult.zipURL.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "ZIP · \(sizeStr)",
            previewSnippet: "\(zipResult.zipURL.lastPathComponent) (\(sizeStr))",
            chainedItem: chained,
            payloadOverride: .fileURLs([zipResult.zipURL])
        )
    }

    func exportImageToPDFDropFileAsync(_ item: ClipItem) async -> RadialMorphExecutionResult {
        let isImageCapable = (item.kind == .image)
            || (item.kind == .file && RadialFileSubType.classify(fileURLStrings: item.fileURLStrings) == .imageSingle)
        guard isImageCapable, let url = resolveImageURL(for: item) else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        let stem = Self.sanitizedFilenameStem(from: url.deletingPathExtension().lastPathComponent, fallback: "Image")
        Self.pruneStaleTempFiles()
        let pdfResult: (pdfURL: URL, byteSize: Int)? = await Task.detached(priority: .userInitiated) {
            guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let result = MediaSquisher.transform(data: raw, scaleFactor: 1.0, format: .pdf, quality: 1.0, crop: .original),
                  result.uti == ImageOutputFormat.pdf.uti else {
                return nil
            }
            let fm = FileManager.default
            let outDir = fm.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                let pdfURL = outDir.appendingPathComponent("\(stem).pdf")
                try result.data.write(to: pdfURL, options: [.atomic])
                return (pdfURL, result.data.count)
            } catch {
                return nil
            }
        }.value

        guard let pdfResult else {
            showTransientFeedback("Could not export image as PDF")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "PDF export failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(pdfResult.byteSize), countStyle: .file)
        PasteboardCoordinator.shared.writeFileURLs([pdfResult.pdfURL])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Exported \(pdfResult.pdfURL.lastPathComponent) (\(sizeStr))")
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .file,
            title: pdfResult.pdfURL.lastPathComponent,
            plainTextPreview: pdfResult.pdfURL.lastPathComponent,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            payloadByteSize: pdfResult.byteSize,
            fileURLStrings: [pdfResult.pdfURL.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "PDF · \(sizeStr)",
            previewSnippet: "\(pdfResult.pdfURL.lastPathComponent) (\(sizeStr))",
            chainedItem: chained,
            payloadOverride: .fileURLs([pdfResult.pdfURL])
        )
    }

    func convertDocumentWithTextutilAsync(for item: ClipItem, targetFormat: String, fileExtension: String) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("File no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }

        Self.pruneStaleTempFiles()
        let converted: (outURL: URL, byteSize: Int)? = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let outDir = fm.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Document")
                let outURL = outDir.appendingPathComponent("\(stem).\(fileExtension)")
                let ext = first.pathExtension.lowercased()
                let textutilNativeInputs: Set<String> = ["txt", "rtf", "rtfd", "html", "htm", "doc", "docx", "odt", "wordml", "webarchive"]
                let inputURL: URL
                if textutilNativeInputs.contains(ext) {
                    inputURL = first
                } else if let text = Self.readReadableText(from: first), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let tempTxt = outDir.appendingPathComponent("\(stem)-source.txt")
                    try text.write(to: tempTxt, atomically: true, encoding: .utf8)
                    inputURL = tempTxt
                } else {
                    return nil
                }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
                process.arguments = ["-convert", targetFormat, "-output", outURL.path, inputURL.path]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0, fm.fileExists(atPath: outURL.path) else {
                    return nil
                }
                let size = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return (outURL, size)
            } catch {
                return nil
            }
        }.value

        guard let converted else {
            showTransientFeedback("Cannot convert file to .\(fileExtension)")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Conversion failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(converted.byteSize), countStyle: .file)
        PasteboardCoordinator.shared.writeFileURLs([converted.outURL])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Converted to \(converted.outURL.lastPathComponent) (\(sizeStr))")
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .file,
            title: converted.outURL.lastPathComponent,
            plainTextPreview: converted.outURL.lastPathComponent,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            payloadByteSize: converted.byteSize,
            fileURLStrings: [converted.outURL.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: ".\(fileExtension) · \(sizeStr)",
            previewSnippet: "\(converted.outURL.lastPathComponent) (\(sizeStr))",
            chainedItem: chained,
            payloadOverride: .fileURLs([converted.outURL])
        )
    }

    func unzipArchiveAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Archive no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }

        Self.pruneStaleTempFiles()
        let extracted: (targetURL: URL, itemCount: Int)? = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Extracted")
            let outRoot = fm.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
                .appendingPathComponent(stem, isDirectory: true)
            do {
                try fm.createDirectory(at: outRoot, withIntermediateDirectories: true)
                let process = Process()
                if first.pathExtension.lowercased() == "zip" {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    process.arguments = ["-x", "-k", first.path, outRoot.path]
                } else {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                    process.arguments = ["-xf", first.path, "-C", outRoot.path]
                }
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return nil }
                let children = (try? fm.contentsOfDirectory(at: outRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                let visible = children.filter { $0.lastPathComponent != "__MACOSX" }
                guard !visible.isEmpty else { return nil }
                if visible.count == 1 {
                    return (visible[0], 1)
                }
                return (outRoot, visible.count)
            } catch {
                return nil
            }
        }.value

        guard let extracted else {
            showTransientFeedback("Could not extract archive")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Unzip failed")
        }
        PasteboardCoordinator.shared.writeFileURLs([extracted.targetURL])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Extracted \(extracted.targetURL.lastPathComponent)")
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .file,
            title: extracted.targetURL.lastPathComponent,
            plainTextPreview: extracted.targetURL.lastPathComponent,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            fileURLStrings: [extracted.targetURL.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "Unzipped",
            previewSnippet: extracted.targetURL.lastPathComponent,
            chainedItem: chained,
            payloadOverride: .fileURLs([extracted.targetURL])
        )
    }

    func combineFilesToPDFAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            showTransientFeedback("Files no longer exist on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Files unavailable")
        }

        Self.pruneStaleTempFiles()
        let merged: (pdfURL: URL, pageCount: Int, byteSize: Int)? = await Task.detached(priority: .userInitiated) {
            let combined = PDFDocument()
            var pageIndex = 0
            for url in urls {
                if url.pathExtension.lowercased() == "pdf", let doc = PDFDocument(url: url) {
                    for i in 0..<doc.pageCount {
                        if let page = doc.page(at: i) {
                            combined.insert(page, at: pageIndex)
                            pageIndex += 1
                        }
                    }
                } else if let img = NSImage(contentsOf: url), let page = PDFPage(image: img) {
                    combined.insert(page, at: pageIndex)
                    pageIndex += 1
                }
            }
            guard pageIndex > 0 else { return nil }
            let fm = FileManager.default
            let outDir = fm.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                let base = urls.count == 1
                    ? Self.sanitizedFilenameStem(from: urls[0].deletingPathExtension().lastPathComponent, fallback: "Document")
                    : "Combined-\(pageIndex)-Pages"
                let pdfURL = outDir.appendingPathComponent("\(base).pdf")
                guard combined.write(to: pdfURL) else { return nil }
                let size = (try? pdfURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return (pdfURL, pageIndex, size)
            } catch {
                return nil
            }
        }.value

        guard let merged else {
            showTransientFeedback("Could not combine files into PDF")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Combine PDF failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(merged.byteSize), countStyle: .file)
        PasteboardCoordinator.shared.writeFileURLs([merged.pdfURL])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Combined \(merged.pageCount) pages into \(merged.pdfURL.lastPathComponent) (\(sizeStr))")
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .file,
            title: merged.pdfURL.lastPathComponent,
            plainTextPreview: merged.pdfURL.lastPathComponent,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            payloadByteSize: merged.byteSize,
            fileURLStrings: [merged.pdfURL.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "\(merged.pageCount)p PDF · \(sizeStr)",
            previewSnippet: "\(merged.pdfURL.lastPathComponent) (\(sizeStr))",
            chainedItem: chained,
            payloadOverride: .fileURLs([merged.pdfURL])
        )
    }

    func extractAudioFromVideoAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Video file no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }

        showTransientFeedback("Extracting Audio Track…")
        Self.pruneStaleTempFiles()
        let audioResult: (audioURL: URL, byteSize: Int)? = await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: first)
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
                  let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                return nil
            }
            let fm = FileManager.default
            let outDir = fm.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Audio")
                let outURL = outDir.appendingPathComponent("\(stem).m4a")
                session.outputURL = outURL
                session.outputFileType = .m4a
                await session.export()
                guard session.status == .completed, fm.fileExists(atPath: outURL.path) else {
                    return nil
                }
                let size = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return (outURL, size)
            } catch {
                return nil
            }
        }.value

        guard let audioResult else {
            showTransientFeedback("No extractable audio track found")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No audio track")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(audioResult.byteSize), countStyle: .file)
        PasteboardCoordinator.shared.writeFileURLs([audioResult.audioURL])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Extracted \(audioResult.audioURL.lastPathComponent) (\(sizeStr))")
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .file,
            title: audioResult.audioURL.lastPathComponent,
            plainTextPreview: audioResult.audioURL.lastPathComponent,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            payloadByteSize: audioResult.byteSize,
            fileURLStrings: [audioResult.audioURL.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "M4A · \(sizeStr)",
            previewSnippet: "\(audioResult.audioURL.lastPathComponent) (\(sizeStr))",
            chainedItem: chained,
            payloadOverride: .fileURLs([audioResult.audioURL])
        )
    }

    func extractVideoThumbnailAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Video file no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }

        Self.pruneStaleTempFiles()
        let frameResult: (data: Data, tempURL: URL, width: Int, height: Int)? = await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: first)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            let durationSeconds = (try? await asset.load(.duration).seconds) ?? 0
            let targetSeconds = durationSeconds.isFinite && durationSeconds > 0 ? min(1.0, durationSeconds * 0.1) : 0
            let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)
            let cgImage: CGImage?
            if let pair = try? await generator.image(at: targetTime) {
                cgImage = pair.image
            } else if let fallback = try? await generator.image(at: .zero) {
                cgImage = fallback.image
            } else {
                cgImage = nil
            }
            guard let frame = cgImage else { return nil }
            let outData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(outData, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(dest, frame, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
            let pngData = outData as Data
            let videoStem = first.deletingPathExtension().lastPathComponent
            let tempURL = Self.makeCleanTempImageURL(stem: "\(videoStem)-frame", ext: "png")
            try? pngData.write(to: tempURL, options: [.atomic])
            return (pngData, tempURL, frame.width, frame.height)
        }.value

        guard let frameResult else {
            showTransientFeedback("Could not extract video frame")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Frame extraction failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(frameResult.data.count), countStyle: .file)
        PasteboardCoordinator.shared.writeImageData(frameResult.data, uti: UTType.png.identifier, tempFileURL: frameResult.tempURL)
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Extracted Video Frame · \(frameResult.width)×\(frameResult.height) (\(sizeStr))")
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .image,
            title: "\(first.deletingPathExtension().lastPathComponent)-Frame.png",
            plainTextPreview: "Video Frame",
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            payloadByteSize: frameResult.data.count,
            fileURLStrings: [frameResult.tempURL.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "\(frameResult.width)×\(frameResult.height) · \(sizeStr)",
            previewSnippet: "Video Frame (\(sizeStr))",
            chainedItem: chained,
            payloadOverride: .imageData(frameResult.data, uti: UTType.png.identifier)
        )
    }
}
