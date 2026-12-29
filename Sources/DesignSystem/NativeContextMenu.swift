import AppKit
import ObjectiveC
import SwiftUI

public extension NSMenuItem {
    /// Opts this menu item back into showing its SF Symbol or custom image on macOS 27 (Golden Gate)+,
    /// where AppKit hides `NSMenuItem.image` by default (`preferredImageVisibility == .automatic`)
    /// for applications linked against macOS 26.0+ SDKs (Apple Radar 170477566).
    /// Safe no-op on macOS 14–26.
    @MainActor
    func enableMacOS27IconVisibility() {
        guard image != nil else { return }
        let setSel = NSSelectorFromString("setPreferredImageVisibility:")
        guard responds(to: setSel),
              let imp = class_getMethodImplementation(type(of: self), setSel) else { return }
        typealias SetVisibilityFn = @convention(c) (AnyObject, Selector, Int) -> Void
        let fn = unsafeBitCast(imp, to: SetVisibilityFn.self)
        // AppKit NSMenuItem.ImageVisibility: .automatic = 0, .visible = 1, .hidden = 2
        fn(self, setSel, 1)
    }
}

public extension NSMenu {
    /// Recursively opts every item (and submenu item) carrying an image into `.visible` on macOS 27+.
    @MainActor
    func enableMacOS27IconVisibilityRecursively() {
        for item in items {
            item.enableMacOS27IconVisibility()
            item.submenu?.enableMacOS27IconVisibilityRecursively()
        }
    }
}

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
/// `.contextMenu` bridge and macOS 27's default `.automatic` visibility strip icons.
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
        menu.enableMacOS27IconVisibilityRecursively()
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
                item.enableMacOS27IconVisibility()
                menu.addItem(item)
                lastWasSeparator = false
            case .submenu(let title, let systemImage, let children):
                guard !children.isEmpty else { continue }
                let parentItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                parentItem.image = makeSymbolImage(systemImage)
                parentItem.enableMacOS27IconVisibility()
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

/// Centralized local event router for `.nativeContextMenu` hosts.
/// Guarantees right-clicks and Control+Clicks are delivered reliably on `.nonactivatingPanel`
/// windows over Full-Screen Spaces and secondary Desktops without ever depending on
/// `NSApp.currentEvent` during `NSView.hitTest(_:)`.
@MainActor
private final class NativeContextMenuRouter {
    static let shared = NativeContextMenuRouter()

    private struct WeakHost {
        weak var view: NativeContextMenuHostView?
    }

    private var hosts: [WeakHost] = []
    private var monitor: Any?

    private init() {}

    func register(_ host: NativeContextMenuHostView) {
        hosts.removeAll { $0.view == nil || $0.view === host }
        hosts.append(WeakHost(view: host))
        installMonitorIfNeeded()
    }

    func unregister(_ host: NativeContextMenuHostView) {
        hosts.removeAll { $0.view == nil || $0.view === host }
        if hosts.isEmpty {
            removeMonitor()
        }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleContextClick(event) ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handleContextClick(_ event: NSEvent) -> Bool {
        let isContextClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick, let win = event.window else { return false }
        guard !NativeContextMenuState.shared.isMenuOpen else { return false }

        hosts.removeAll { $0.view == nil }
        let winPt = event.locationInWindow
        // Walk from most recently mounted (topmost) to oldest; verify visible & within enclosing ScrollView clip rect.
        for entry in hosts.reversed() {
            guard let host = entry.view,
                  host.window === win,
                  !host.isHiddenOrHasHiddenAncestor,
                  host.bounds.width > 1,
                  host.bounds.height > 1 else {
                continue
            }
            if let sv = host.enclosingScrollView {
                let ptInScroll = sv.convert(winPt, from: nil)
                guard sv.bounds.contains(ptInScroll) else { continue }
            }
            let localPt = host.convert(winPt, from: nil)
            if host.bounds.contains(localPt) {
                host.presentContextMenu(with: event)
                return true
            }
        }
        return false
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            NativeContextMenuRouter.shared.register(self)
        } else {
            NativeContextMenuRouter.shared.unregister(self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Stay 100% transparent to SwiftUI hits, drags, hovers, and taps;
        // `NativeContextMenuRouter` intercepts `.rightMouseDown` & Control+Click cleanly.
        nil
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
        // Handled directly via `NSMenu.popUp` so Full-Screen non-activating panels
        // never trigger Space switching or double menus.
        nil
    }

    func presentContextMenu(with event: NSEvent) {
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
    /// SF Symbol icons (including macOS 27 `preferredImageVisibility = .visible`) and
    /// Full-Screen `.nonactivatingPanel` reliability while remaining completely transparent
    /// to left-clicks, drags, hovers, and scrolling.
    func nativeContextMenu(_ entries: @escaping () -> [NativeMenuEntry]) -> some View {
        overlay(NativeContextMenuRepresentable(menuBuilder: entries))
    }
}
