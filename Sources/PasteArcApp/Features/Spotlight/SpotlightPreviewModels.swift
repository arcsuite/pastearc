import Foundation
import CoreModels

enum ImagePreviewTool: Equatable {
    case none
    case squisher
    case colors
    case ocr
}

@MainActor
@Observable
final class InlineClipEditorState {
    var draftTitle: String = ""
    var draftBody: String = ""
    var loadedItemID: UUID?
    var isSecretRevealed: Bool = false
    var showFullCode: Bool = false
    var activeImageTool: ImagePreviewTool = .none
    var trackerSnapTrigger: Int = 0
    var copiedPillKey: String?
    var shimmerCounter: Int = 0

    func sync(with item: ClipItem) {
        guard loadedItemID != item.id else { return }
        loadedItemID = item.id
        draftTitle = item.title ?? ""
        draftBody = item.plainTextPreview
        isSecretRevealed = false
        showFullCode = false
        activeImageTool = .none
        copiedPillKey = nil
    }

    func flashCopiedPill(_ key: String) {
        copiedPillKey = key
        shimmerCounter += 1
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            if self?.copiedPillKey == key {
                self?.copiedPillKey = nil
            }
        }
    }
}
