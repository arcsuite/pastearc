import AppKit
import SwiftUI

/// Declarative item for a 100% native AppKit `NSMenu` context menu.
/// Guarantees crisp, monochrome SF Symbol icons on macOS 14–27 where SwiftUI's
/// `.contextMenu` bridge strips `Label(..., systemImage:)` icons by default.
@MainActor
public enum NativeMenuEntry {
    case item(
        title: String,
        systemImage: String? = nil,
        isEnabled: Bool = true,
        isChecked: Bool = false,
        action: () -> Void
    )
    case submenu(
        title: String,
        systemImage: String? = nil,
        children: [NativeMenuEntry]
    )
    case separator
}

@MainActor
private final class NativeMenuActionTrampoline: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
        super.init()
    }

    @objc func invoke(_ sender: Any?) {
        handler()
    }
}

@MainActor
public enum NativeMenuBuilder {
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

    public static func buildMenu(from entries: [NativeMenuEntry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        populate(menu: menu, with: entries)
        return menu
    }

    private static func populate(menu: NSMenu, with entries: [NativeMenuEntry]) {
        var lastWasSeparator = true
        for entry in entries {
            switch entry {
            case .separator:
                if !lastWasSeparator {
                    menu.addItem(.separator())
                    lastWasSeparator = true
                }
            case .item(let title, let systemImage, let isEnabled, let isChecked, let action):
                let trampoline = NativeMenuActionTrampoline(action)
                let item = NSMenuItem(
                    title: title,
                    action: isEnabled ? #selector(NativeMenuActionTrampoline.invoke(_:)) : nil,
                    keyEquivalent: ""
                )
                item.target = isEnabled ? trampoline : nil
                item.representedObject = trampoline
                item.isEnabled = isEnabled
                item.state = isChecked ? .on : .off
                if let systemImage,
                   let image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)?
                       .withSymbolConfiguration(symbolConfig) {
                    image.isTemplate = true
                    item.image = image
                }
                menu.addItem(item)
                lastWasSeparator = false
            case .submenu(let title, let systemImage, let children):
                guard !children.isEmpty else { continue }
                let parentItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                if let systemImage,
                   let image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)?
                       .withSymbolConfiguration(symbolConfig) {
                    image.isTemplate = true
                    parentItem.image = image
                }
                let sub = NSMenu()
                sub.autoenablesItems = false
                populate(menu: sub, with: children)
                parentItem.submenu = sub
                menu.addItem(parentItem)
                lastWasSeparator = false
            }
        }
        // Trim trailing separator if any
        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }
    }
}

@MainActor
private final class NativeContextMenuHostView: NSView {
    var menuBuilder: (() -> [NativeMenuEntry])?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContextClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick else { return nil }
        return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let entries = menuBuilder?(), !entries.isEmpty else { return nil }
        return NativeMenuBuilder.buildMenu(from: entries)
    }
}

private struct NativeContextMenuRepresentable: NSViewRepresentable {
    let menuBuilder: () -> [NativeMenuEntry]

    func makeNSView(context: Context) -> NativeContextMenuHostView {
        let view = NativeContextMenuHostView(frame: .zero)
        view.menuBuilder = menuBuilder
        return view
    }

    func updateNSView(_ nsView: NativeContextMenuHostView, context: Context) {
        nsView.menuBuilder = menuBuilder
    }
}

public extension View {
    /// Attaches a 100% native AppKit right-click / Control-click `NSMenu` with guaranteed
    /// SF Symbol icons while remaining completely transparent to left-clicks, drags, hovers, and scrolling.
    func nativeContextMenu(_ entries: @escaping () -> [NativeMenuEntry]) -> some View {
        overlay(NativeContextMenuRepresentable(menuBuilder: entries))
    }
}
