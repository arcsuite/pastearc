import AppKit
import SwiftUI

/// Shared main-actor state tracking whether a native AppKit context menu is currently open.
/// Floating `.nonactivatingPanel` controllers (`FloatingPanelController`, `MenuBarController`,
/// `InlineGhostPanelController`, `AirClipPanelController`) consult this flag so opening a
/// right-click menu over a Full-Screen Space or secondary Desktop never triggers auto-dismissal.
@MainActor
public final class NativeContextMenuState {
    public static let shared = NativeContextMenuState()
    public var isMenuOpen: Bool = false
    private init() {}
}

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
        menu.showsStateColumn = true
        menu.font = NSFont.menuFont(ofSize: 13)
        populate(menu: menu, with: entries)
        return menu
    }

    private static func makeSymbolImage(_ systemName: String?) -> NSImage? {
        guard let systemName, !systemName.isEmpty,
              let base = NSImage(systemSymbolName: systemName, accessibilityDescription: nil) else {
            return nil
        }
        let configured = base.withSymbolConfiguration(symbolConfig) ?? base
        configured.isTemplate = true
        return configured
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
                item.image = makeSymbolImage(systemImage)
                menu.addItem(item)
                lastWasSeparator = false
            case .submenu(let title, let systemImage, let children):
                guard !children.isEmpty else { continue }
                let parentItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                parentItem.image = makeSymbolImage(systemImage)
                let sub = NSMenu()
                sub.autoenablesItems = false
                sub.showsStateColumn = true
                sub.font = NSFont.menuFont(ofSize: 13)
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

    /// Critical for `.nonactivatingPanel` overlays over Full-Screen Spaces and other Desktops:
    /// AppKit delivers right-clicks immediately even when `NSApp.isActive == false`.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContextClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick else { return nil }
        return super.hitTest(point)
    }

    override func rightMouseDown(with event: NSEvent) {
        presentContextMenu(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            presentContextMenu(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // Handled directly in `rightMouseDown(with:)` / `mouseDown(with:)` via `NSMenu.popUp`
        // so Full-Screen non-activating panels never trigger Space switching or double menus.
        nil
    }

    private func presentContextMenu(with event: NSEvent) {
        guard let entries = menuBuilder?(), !entries.isEmpty else { return }
        let menu = NativeMenuBuilder.buildMenu(from: entries)
        let localPoint = convert(event.locationInWindow, from: nil)
        NativeContextMenuState.shared.isMenuOpen = true
        defer { NativeContextMenuState.shared.isMenuOpen = false }
        menu.popUp(positioning: nil, at: localPoint, in: self)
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
    /// SF Symbol icons and Full-Screen `.nonactivatingPanel` reliability while remaining
    /// completely transparent to left-clicks, drags, hovers, and scrolling.
    func nativeContextMenu(_ entries: @escaping () -> [NativeMenuEntry]) -> some View {
        overlay(NativeContextMenuRepresentable(menuBuilder: entries))
    }
}
