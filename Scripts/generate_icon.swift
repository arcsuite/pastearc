#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Renders an Apple Icon Composer `.icon` bundle directly into a multi-size `.icns`
/// and a 1024×1024 master PNG preview (and optional Dark preview if 5th arg given).
/// Honors `fill-specializations` (Light, Dark, Tinted), `linear-gradient` & `solid` fills,
/// `position-specializations`, `hidden` flags, and group transparency-layer shadows.

enum Theme: String {
    case light
    case dark
    case tinted
    case clear
}

func continuousSquirclePath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    let clamped = min(cornerRadius, min(rect.width, rect.height) * 0.5)
    return RoundedRectangle(cornerRadius: clamped, style: .continuous).path(in: rect).cgPath
}

func parseIconColor(_ str: String) -> CGColor {
    let isP3 = str.hasPrefix("display-p3:")
    let cleaned = str
        .replacingOccurrences(of: "display-p3:", with: "")
        .replacingOccurrences(of: "srgb:", with: "")
    let parts = cleaned.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count >= 3 else {
        return CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    }
    let a = parts.count >= 4 ? CGFloat(parts[3]) : 1.0
    if isP3, let p3 = CGColorSpace(name: CGColorSpace.displayP3),
       let col = CGColor(colorSpace: p3, components: [CGFloat(parts[0]), CGFloat(parts[1]), CGFloat(parts[2]), a]) {
        return col
    }
    return CGColor(srgbRed: CGFloat(parts[0]), green: CGFloat(parts[1]), blue: CGFloat(parts[2]), alpha: a)
}

enum FillSpec {
    case solid(CGColor)
    case linearGradient([CGColor])
}

func parseFillValue(_ val: [String: Any]?) -> FillSpec? {
    guard let val else { return nil }
    if let solidStr = val["solid"] as? String {
        return .solid(parseIconColor(solidStr))
    }
    if let gradArr = val["linear-gradient"] as? [String], gradArr.count >= 2 {
        return .linearGradient(gradArr.map(parseIconColor))
    }
    return nil
}

func resolveFill(from dict: [String: Any], theme: Theme) -> FillSpec? {
    if let specs = dict["fill-specializations"] as? [[String: Any]] {
        var chosen: [String: Any]? = nil
        if theme == .dark {
            chosen = specs.first { ($0["appearance"] as? String) == "dark" }
        } else if theme == .tinted || theme == .clear {
            chosen = specs.first { ($0["appearance"] as? String) == "tinted" }
        }
        if chosen == nil {
            chosen = specs.first { $0["appearance"] == nil }
        }
        if let parsed = parseFillValue(chosen?["value"] as? [String: Any]) {
            return parsed
        }
    }
    if let directFill = dict["fill"] as? [String: Any] {
        return parseFillValue(directFill)
    }
    return nil
}

func resolveTransform(from layer: [String: Any]) -> (scale: CGFloat, tx: CGFloat, ty: CGFloat) {
    if let specs = layer["position-specializations"] as? [[String: Any]] {
        let chosen = specs.first { ($0["idiom"] as? String) == "macOS" } ?? specs.first
        if let val = chosen?["value"] as? [String: Any] {
            let scale = CGFloat((val["scale"] as? NSNumber)?.doubleValue ?? 1.0)
            var tx: CGFloat = 0
            var ty: CGFloat = 0
            if let arr = val["translation-in-points"] as? [NSNumber], arr.count >= 2 {
                tx = CGFloat(arr[0].doubleValue)
                ty = CGFloat(arr[1].doubleValue)
            }
            return (scale, tx, ty)
        }
    }
    if let val = layer["position"] as? [String: Any] {
        let scale = CGFloat((val["scale"] as? NSNumber)?.doubleValue ?? 1.0)
        var tx: CGFloat = 0
        var ty: CGFloat = 0
        if let arr = val["translation-in-points"] as? [NSNumber], arr.count >= 2 {
            tx = CGFloat(arr[0].doubleValue)
            ty = CGFloat(arr[1].doubleValue)
        }
        return (scale, tx, ty)
    }
    return (1.0, 0.0, 0.0)
}

func drawFill(_ fill: FillSpec, in rect: CGRect, ctx: CGContext) {
    let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    switch fill {
    case .solid(let color):
        ctx.setFillColor(color)
        ctx.fill(rect)
    case .linearGradient(let colors):
        if let grad = CGGradient(colorsSpace: p3, colors: colors as CFArray, locations: nil) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }
}

func loadCGImage(at url: URL) -> CGImage? {
    guard let nsImg = NSImage(contentsOf: url) else { return nil }
    var rect = NSRect(origin: .zero, size: nsImg.size)
    return nsImg.cgImage(forProposedRect: &rect, context: nil, hints: nil)
}

func renderIconBundle(at iconBundleURL: URL, json: [String: Any], size: Int, theme: Theme = .light) -> Data? {
    let s = CGFloat(size)
    let isDark = (theme == .dark || theme == .tinted)
    let assetsDir = iconBundleURL.appendingPathComponent("Assets")
    let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: p3,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Standard macOS HIG squircle: 824×824 inside 1024×1024
    let inset = s * (100.0 / 1024.0)
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let squircle = continuousSquirclePath(in: rect, cornerRadius: cornerRadius)

    // 1. Soft macOS ambient drop shadow behind outer squircle chassis
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.015),
        blur: s * 0.032,
        color: CGColor(colorSpace: p3, components: [0, 0, 0, isDark ? 0.52 : 0.24])
    )
    ctx.addPath(squircle)
    ctx.setFillColor(
        isDark
            ? CGColor(colorSpace: p3, components: [0.10, 0.12, 0.15, 1.0])!
            : CGColor(colorSpace: p3, components: [0.87, 0.93, 0.98, 1.0])!
    )
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip to outer squircle and composite background + groups
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    if let bgFill = resolveFill(from: json, theme: theme) {
        drawFill(bgFill, in: rect, ctx: ctx)
    }

    // Specular inner rim along raised outer bezel
    let bevelInset = max(0.6, s * 0.0032)
    let bevelRect = rect.insetBy(dx: bevelInset, dy: bevelInset)
    let bevelPath = continuousSquirclePath(in: bevelRect, cornerRadius: max(4.0, cornerRadius - bevelInset))
    ctx.addPath(bevelPath)
    ctx.setStrokeColor(
        isDark
            ? CGColor(colorSpace: p3, components: [0.86, 0.90, 0.98, 0.16])!
            : CGColor(colorSpace: p3, components: [1.0, 1.0, 1.0, 0.88])!
    )
    ctx.setLineWidth(max(0.8, s * 0.0032))
    ctx.strokePath()

    let groups = (json["groups"] as? [[String: Any]]) ?? []
    for group in groups.reversed() {
        if (group["hidden"] as? Bool) == true { continue }

        let (groupScale, groupTx, groupTy) = resolveTransform(from: group)
        let shadowDict = group["shadow"] as? [String: Any]
        let shadowKind = shadowDict?["kind"] as? String ?? "none"
        let shadowOpacity = CGFloat((shadowDict?["opacity"] as? NSNumber)?.doubleValue ?? 0.0)
        let hasGroupShadow = (shadowKind != "none" && shadowOpacity > 0.001)

        ctx.saveGState()
        if hasGroupShadow {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -rect.height * 0.016),
                blur: rect.width * 0.036,
                color: CGColor(colorSpace: p3, components: [0, 0, 0, min(0.85, shadowOpacity * (isDark ? 0.92 : 0.44))])
            )
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        let layers = (group["layers"] as? [[String: Any]]) ?? []
        for layer in layers.reversed() {
            if (layer["hidden"] as? Bool) == true { continue }
            guard let imageName = layer["image-name"] as? String else { continue }
            let imgURL = assetsDir.appendingPathComponent(imageName)
            guard let cgImg = loadCGImage(at: imgURL) else { continue }

            let (layerScale, layerTx, layerTy) = resolveTransform(from: layer)
            let effectiveScale = groupScale * layerScale
            let effectiveTx = groupTx + layerTx * groupScale
            let effectiveTy = groupTy + layerTy * groupScale
            let opacity = CGFloat((layer["opacity"] as? NSNumber)?.doubleValue ?? 1.0)
            let drawW = rect.width * effectiveScale
            let drawH = rect.height * effectiveScale
            let ptScale = rect.width / 1024.0
            let drawRect = CGRect(
                x: rect.midX - drawW * 0.5 + effectiveTx * ptScale,
                y: rect.midY - drawH * 0.5 - effectiveTy * ptScale,
                width: drawW,
                height: drawH
            )

            ctx.saveGState()
            ctx.setAlpha(opacity)
            if let fill = resolveFill(from: layer, theme: theme) {
                ctx.clip(to: drawRect, mask: cgImg)
                drawFill(fill, in: drawRect, ctx: ctx)
            } else {
                ctx.draw(cgImg, in: drawRect)
            }
            ctx.restoreGState()
        }

        if hasGroupShadow {
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }

    ctx.restoreGState()

    // 3. Outer hairline keyline
    ctx.addPath(squircle)
    ctx.setStrokeColor(
        isDark
            ? CGColor(colorSpace: p3, components: [0.0, 0.0, 0.0, 0.55])!
            : CGColor(colorSpace: p3, components: [0.118, 0.130, 0.150, 0.24])!
    )
    ctx.setLineWidth(max(1.0, s * 0.0040))
    ctx.strokePath()

    guard let outCG = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: outCG)
    return rep.representation(using: .png, properties: [:])
}

/// Encodes PNG icon representations directly into a valid Apple `.icns` container.
func writeICNS(entries: [(ostype: String, png: Data)], to url: URL) throws {
    var body = Data()
    for entry in entries {
        guard let tag = entry.ostype.data(using: .ascii), tag.count == 4 else { continue }
        var blockLen = UInt32(8 + entry.png.count).bigEndian
        body.append(tag)
        withUnsafeBytes(of: &blockLen) { body.append(contentsOf: $0) }
        body.append(entry.png)
    }

    var fileData = Data()
    fileData.append("icns".data(using: .ascii)!)
    var totalLen = UInt32(8 + body.count).bigEndian
    withUnsafeBytes(of: &totalLen) { fileData.append(contentsOf: $0) }
    fileData.append(body)
    try fileData.write(to: url)
}

guard CommandLine.arguments.count >= 4 else {
    fputs("Usage: generate_icon.swift <input.icon> <output.icns> <output_1024.png> [output_dark_1024.png]\n", stderr)
    exit(1)
}

let inputIconURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outICNS = URL(fileURLWithPath: CommandLine.arguments[2])
let outPNG = URL(fileURLWithPath: CommandLine.arguments[3])
let outDarkPNG: URL? = CommandLine.arguments.count >= 5 ? URL(fileURLWithPath: CommandLine.arguments[4]) : nil

let jsonData = try Data(contentsOf: inputIconURL.appendingPathComponent("icon.json"))
guard let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
    fputs("Failed to parse icon.json\n", stderr)
    exit(1)
}

let icnsChunks: [(String, Int)] = [
    ("icp4", 16),
    ("ic11", 32),
    ("icp5", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

var renderedBySize: [Int: Data] = [:]
for sz in Set(icnsChunks.map(\.1)).sorted() {
    guard let png = renderIconBundle(at: inputIconURL, json: json, size: sz, theme: .light) else {
        fputs("Failed to render size \(sz)\n", stderr)
        exit(1)
    }
    renderedBySize[sz] = png
    if sz == 1024 {
        try png.write(to: outPNG)
    }
}

if let outDarkPNG, let darkPNG = renderIconBundle(at: inputIconURL, json: json, size: 1024, theme: .dark) {
    try darkPNG.write(to: outDarkPNG)
}

let entries = icnsChunks.compactMap { (tag, sz) -> (String, Data)? in
    guard let data = renderedBySize[sz] else { return nil }
    return (tag, data)
}

try writeICNS(entries: entries, to: outICNS)
print("Generated \(outICNS.path) (\(entries.count) chunks) and \(outPNG.path) from \(inputIconURL.path)")
