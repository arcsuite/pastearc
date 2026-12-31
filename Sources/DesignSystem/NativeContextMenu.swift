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

/// Shared main-actor state tracking whether a native AppKit context menu or Full-Screen-safe
/// floating menu panel is currently open.
/// Floating `.nonactivatingPanel` controllers (`FloatingPanelController`, `MenuBarController`,
/// `InlineGhostPanelController`, `AirClipPanelController`) consult this flag so opening a
/// right-click or dropdown menu over a Full-Screen Space or secondary Desktop never triggers auto-dismissal.
@MainActor
public final class NativeContextMenuState {
    public static let shared = NativeContextMenuState()
    public var isMenuOpen: Bool = false
    private init() {}
}

/// Declarative item for a 100% native AppKit `NSMenu` (Desktop Spaces) and
/// Full-Screen-safe floating menu panel (Native Full-Screen & Split View Spaces).
/// Guarantees crisp, monochrome SF Symbol icons on macOS 14–27 where SwiftUI's
/// `.contextMenu` bridge and macOS 27's default `.automatic` visibility strip icons.
@MainActor
public enum NativeMenuEntry {
    case item(
        title: String,
        systemImage: String? = nil,
        isEnabled: Bool = true,
        isChecked: Bool = false,
        isDestructive: Bool = false,
        action: () -> Void
    )
    case submenu(
        title: String,
        systemImage: String? = nil,
        children: [NativeMenuEntry]
    )
    case sectionHeader(String)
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
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)

    public static func buildMenu(from entries: [NativeMenuEntry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.showsStateColumn = true
        menu.font = NSFont.menuFont(ofSize: 13)
        populate(menu: menu, with: entries)
        menu.enableMacOS27IconVisibilityRecursively()
        return menu
    }

    static func makeSymbolImage(_ systemName: String?) -> NSImage? {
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
            case .sectionHeader(let title):
                let header = NSMenuItem.sectionHeader(title: title)
                menu.addItem(header)
                lastWasSeparator = true
            case .item(let title, let systemImage, let isEnabled, let isChecked, let isDestructive, let action):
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
                if isDestructive && isEnabled {
                    item.attributedTitle = NSAttributedString(
                        string: title,
                        attributes: [
                            .font: NSFont.menuFont(ofSize: 13),
                            .foregroundColor: NSColor.systemRed
                        ]
                    )
                }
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

// MARK: - Full-Screen Space Detection & Unified Menu Presenter

/// Presents menus reliably across normal Desktop Spaces, Native Full-Screen Spaces,
/// Split View Spaces, and secondary displays.
///
/// Why `.nonactivatingPanel` windows always use `FullScreenSafeContextMenuPanel`:
/// 1. When a `.nonactivatingPanel` (Main Stage, Air Clips, Menu Bar popover, Inline Ghost HUD)
///    floats over another app's Native Full-Screen or Split View Space, macOS WindowServer does
///    not grant `NSMenu.popUp` popup windows `.fullScreenAuxiliary`, placing them invisibly on
///    the hidden Desktop Space behind the Full-Screen app.
/// 2. Heuristic Space detection (`NSScreen.visibleFrame` / `CGWindowListCopyWindowInfo`) has
///    false negatives on macOS 15–27 (notched displays, always-visible menu bar in Full-Screen,
///    multi-monitor Quartz/Cocoa coordinate differences, or `showInDock` active state).
/// 3. Attaching `FullScreenSafeContextMenuPanel` directly as a child window of `hostWindow`
///    (`addChildWindow(_:ordered:.above)`) with `[.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]`
///    guarantees 100% visibility on every Space with native `.menu` Liquid Glass material and crisp SF Symbols.
@MainActor
public enum NativeMenuPresenter {
    /// Mirrors PasteArc's active `surfaceAppearance == .solid` setting so floating
    /// context & dropdown menus switch seamlessly between Liquid Glass and Solid (Light & Dark).
    public static var isSolidSurface: Bool = false

    /// Optional registration hook invoked whenever a `FullScreenSafeContextMenuPanel` is created,
    /// keeping `DesignSystem` decoupled while allowing `PasteArcWindowRegistry` to track every menu panel.
    public static var onPanelCreated: (@MainActor (NSPanel) -> Void)? = nil

    /// Returns `true` whenever `window` is a `.nonactivatingPanel` overlay or currently displayed
    /// over another application's Native Full-Screen or Split View Space.
    public static func shouldUseFloatingMenuPanel(for window: NSWindow?) -> Bool {
        guard let window else { return false }
        if window is NSPanel, window.styleMask.contains(.nonactivatingPanel) {
            return true
        }
        return isOverFullScreenSpace(window: window)
    }

    /// Fallback heuristic for non-`.nonactivatingPanel` auxiliary windows (e.g., Shake Wheel Studio)
    /// to detect whether they are currently over another app's Native Full-Screen or Split View Space.
    public static func isOverFullScreenSpace(window: NSWindow?) -> Bool {
        guard let window else { return false }
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return false }

        let notchTop = screen.safeAreaInsets.top
        let verticalChrome = screen.frame.height - screen.visibleFrame.height
        if verticalChrome <= (notchTop + 4) {
            return true
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let effectiveHeight = screen.frame.height - notchTop
        if let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] {
            for info in infoList {
                guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                      let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                      let rawBounds = info[kCGWindowBounds as String],
                      let rect = CGRect(dictionaryRepresentation: rawBounds as! CFDictionary) else {
                    continue
                }
                // Allow up to ~52pt for an always-visible Menu Bar / notch strip in Full-Screen Spaces.
                if rect.height >= effectiveHeight - 52 && rect.width >= screen.frame.width * 0.35 {
                    if rect.minX >= screen.frame.minX - 8 && rect.minX < screen.frame.maxX {
                        return true
                    }
                }
            }
        }

        return false
    }

    /// Presents declarative `[NativeMenuEntry]` items at `localPoint` inside `hostView`.
    public static func present(
        entries: [NativeMenuEntry],
        at localPoint: NSPoint,
        in hostView: NSView,
        anchorScreenRect: NSRect? = nil
    ) {
        guard !entries.isEmpty else { return }
        if shouldUseFloatingMenuPanel(for: hostView.window), let window = hostView.window {
            let winPt = hostView.convert(localPoint, to: nil)
            let screenPt = window.convertPoint(toScreen: winPt)
            let rows = FullScreenMenuRow.from(entries: entries)
            FullScreenSafeContextMenuSession.shared.show(
                rows: rows,
                at: screenPt,
                anchorRect: anchorScreenRect,
                hostWindow: window,
                screen: window.screen ?? NSScreen.main ?? NSScreen.screens.first
            )
            return
        }

        let menu = NativeMenuBuilder.buildMenu(from: entries)
        NativeContextMenuState.shared.isMenuOpen = true
        defer { NativeContextMenuState.shared.isMenuOpen = false }
        menu.popUp(positioning: nil, at: localPoint, in: hostView)
    }

    /// Presents an existing AppKit `NSMenu` (e.g., Air Clip right-click menu) at `localPoint` inside `hostView`,
    /// automatically routing `.nonactivatingPanel` overlays through `FullScreenSafeContextMenuPanel`.
    public static func present(
        menu: NSMenu,
        at localPoint: NSPoint,
        in hostView: NSView
    ) {
        menu.enableMacOS27IconVisibilityRecursively()
        if shouldUseFloatingMenuPanel(for: hostView.window), let window = hostView.window {
            let winPt = hostView.convert(localPoint, to: nil)
            let screenPt = window.convertPoint(toScreen: winPt)
            let rows = FullScreenMenuRow.from(menu: menu)
            guard !rows.isEmpty else { return }
            FullScreenSafeContextMenuSession.shared.show(
                rows: rows,
                at: screenPt,
                anchorRect: nil,
                hostWindow: window,
                screen: window.screen ?? NSScreen.main ?? NSScreen.screens.first
            )
            return
        }

        NativeContextMenuState.shared.isMenuOpen = true
        defer { NativeContextMenuState.shared.isMenuOpen = false }
        menu.popUp(positioning: nil, at: localPoint, in: hostView)
    }

    /// Dismisses any currently open Full-Screen-safe floating menu panel.
    public static func dismissFullScreenMenuIfOpen() {
        FullScreenSafeContextMenuSession.shared.dismiss()
    }
}

// MARK: - Full-Screen-Safe Floating Menu Panel (Native Liquid Glass .menu Material)

@MainActor
private enum FullScreenMenuRow {
    case item(
        title: String,
        image: NSImage?,
        isEnabled: Bool,
        isChecked: Bool,
        isDestructive: Bool,
        action: () -> Void
    )
    case submenu(
        title: String,
        image: NSImage?,
        children: [FullScreenMenuRow]
    )
    case sectionHeader(String)
    case separator

    var isSelectable: Bool {
        switch self {
        case .item(_, _, let isEnabled, _, _, _): return isEnabled
        case .submenu(_, _, let children): return !children.isEmpty
        case .sectionHeader, .separator: return false
        }
    }

    static func from(entries: [NativeMenuEntry]) -> [FullScreenMenuRow] {
        var result: [FullScreenMenuRow] = []
        var lastWasSeparator = true
        for entry in entries {
            switch entry {
            case .separator:
                if !lastWasSeparator {
                    result.append(.separator)
                    lastWasSeparator = true
                }
            case .sectionHeader(let title):
                result.append(.sectionHeader(title))
                lastWasSeparator = true
            case .item(let title, let systemImage, let isEnabled, let isChecked, let isDestructive, let action):
                result.append(.item(
                    title: title,
                    image: NativeMenuBuilder.makeSymbolImage(systemImage),
                    isEnabled: isEnabled,
                    isChecked: isChecked,
                    isDestructive: isDestructive,
                    action: action
                ))
                lastWasSeparator = false
            case .submenu(let title, let systemImage, let children):
                let subRows = from(entries: children)
                guard !subRows.isEmpty else { continue }
                result.append(.submenu(
                    title: title,
                    image: NativeMenuBuilder.makeSymbolImage(systemImage),
                    children: subRows
                ))
                lastWasSeparator = false
            }
        }
        while case .separator = result.last {
            result.removeLast()
        }
        return result
    }

    static func from(menu: NSMenu) -> [FullScreenMenuRow] {
        var result: [FullScreenMenuRow] = []
        var lastWasSeparator = true
        for item in menu.items where !item.isHidden {
            if item.isSeparatorItem {
                if !lastWasSeparator {
                    result.append(.separator)
                    lastWasSeparator = true
                }
                continue
            }
            if #available(macOS 14.0, *), item.isSectionHeader {
                result.append(.sectionHeader(item.title))
                lastWasSeparator = true
                continue
            }
            if let sub = item.submenu {
                let subRows = from(menu: sub)
                guard !subRows.isEmpty else { continue }
                result.append(.submenu(
                    title: item.title,
                    image: item.image,
                    children: subRows
                ))
                lastWasSeparator = false
                continue
            }
            let target = item.target
            let selector = item.action
            let enabled = item.isEnabled && selector != nil
            let isChecked = item.state == .on
            let image = item.image
            let capturedItem = item
            result.append(.item(
                title: item.title,
                image: image,
                isEnabled: enabled,
                isChecked: isChecked,
                isDestructive: false,
                action: {
                    guard let selector else { return }
                    _ = NSApp.sendAction(selector, to: target, from: capturedItem)
                }
            ))
            lastWasSeparator = false
        }
        while case .separator = result.last {
            result.removeLast()
        }
        return result
    }
}

/// Borderless, non-activating `NSPanel` matching `SpotlightPanel`'s proven Full-Screen Space
/// collection behavior (`[.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]`) and attached
/// as a child window of the host panel so context and dropdown menus float visibly above Native
/// Full-Screen Spaces with zero Space switching.
@MainActor
public final class FullScreenSafeContextMenuPanel: NSPanel {
    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        NativeMenuPresenter.onPanelCreated?(self)
    }
}

/// RAII event-monitor token scoped to `NativeContextMenu` so local/global AppKit monitors
/// are always deterministically removed on `invalidate()` or `deinit` (zero leaked monitors).
@MainActor
private final class MenuScopedEventMonitor {
    private final class TokenBox: @unchecked Sendable {
        var token: Any?
        func invalidate() {
            guard let token else { return }
            self.token = nil
            if Thread.isMainThread {
                NSEvent.removeMonitor(token)
            } else {
                DispatchQueue.main.async {
                    NSEvent.removeMonitor(token)
                }
            }
        }
        deinit { invalidate() }
    }

    private let box = TokenBox()

    static func local(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> MenuScopedEventMonitor {
        let monitor = MenuScopedEventMonitor()
        monitor.box.token = NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
        return monitor
    }

    static func global(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> MenuScopedEventMonitor {
        let monitor = MenuScopedEventMonitor()
        monitor.box.token = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
        return monitor
    }

    func invalidate() {
        box.invalidate()
    }
}

@MainActor
private final class FullScreenSafeContextMenuSession {
    static let shared = FullScreenSafeContextMenuSession()

    private var panelStack: [FullScreenMenuLevel] = []
    private var localMouseMonitor: MenuScopedEventMonitor?
    private var globalMouseMonitor: MenuScopedEventMonitor?
    private var localKeyMonitor: MenuScopedEventMonitor?
    private var activeScreen: NSScreen?
    private var shownAt: Date = .distantPast

    private init() {}

    func show(
        rows: [FullScreenMenuRow],
        at screenPoint: NSPoint,
        anchorRect: NSRect?,
        hostWindow: NSWindow?,
        screen: NSScreen?
    ) {
        dismiss()
        guard !rows.isEmpty else { return }

        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        activeScreen = targetScreen
        shownAt = Date()
        NativeContextMenuState.shared.isMenuOpen = true

        let level = makeLevel(rows: rows, depth: 0)
        let origin = computeRootOrigin(
            size: level.panel.frame.size,
            screenPoint: screenPoint,
            anchorRect: anchorRect,
            screen: targetScreen
        )
        level.panel.setFrameOrigin(origin)
        panelStack = [level]
        let targetWindowLevel = NSWindow.Level(
            rawValue: max((hostWindow?.level.rawValue ?? 0) + 1, NSWindow.Level.popUpMenu.rawValue + 2)
        )
        if let hostWindow {
            level.panel.sharingType = hostWindow.sharingType
            hostWindow.addChildWindow(level.panel, ordered: .above)
        }
        // Re-apply level after `addChildWindow` (AppKit syncs child level to parent during attach).
        level.panel.level = targetWindowLevel
        presentPanelWithMicroFade(level.panel)
        installMonitors()
    }

    func dismiss() {
        removeMonitors()
        for level in panelStack.reversed() {
            level.panel.parent?.removeChildWindow(level.panel)
            level.panel.orderOut(nil)
            level.panel.contentView = nil
        }
        panelStack.removeAll()
        activeScreen = nil
        shownAt = .distantPast
        NativeContextMenuState.shared.isMenuOpen = false
    }

    private func makeLevel(rows: [FullScreenMenuRow], depth: Int) -> FullScreenMenuLevel {
        let level = FullScreenMenuLevel(
            rows: rows,
            depth: depth,
            onHoverRow: { [weak self] rowIndex in
                self?.handleHover(depth: depth, rowIndex: rowIndex)
            },
            onClickRow: { [weak self] rowIndex in
                self?.handleActivate(depth: depth, rowIndex: rowIndex)
            }
        )
        return level
    }

    private func handleHover(depth: Int, rowIndex: Int?) {
        guard panelStack.indices.contains(depth) else { return }
        let level = panelStack[depth]
        level.setHighlightedRow(rowIndex)

        // Close any deeper submenus if hovering a non-submenu or a different submenu row
        if let rowIndex, level.rows.indices.contains(rowIndex),
           case .submenu(_, _, let children) = level.rows[rowIndex] {
            if panelStack.count > depth + 1, panelStack[depth + 1].parentRowIndex == rowIndex {
                return
            }
            closeLevels(fromDepth: depth + 1)
            openSubmenu(children: children, fromDepth: depth, parentRowIndex: rowIndex)
        } else {
            closeLevels(fromDepth: depth + 1)
        }
    }

    private func handleActivate(depth: Int, rowIndex: Int) {
        guard panelStack.indices.contains(depth) else { return }
        let level = panelStack[depth]
        guard level.rows.indices.contains(rowIndex) else { return }
        switch level.rows[rowIndex] {
        case .item(_, _, let isEnabled, _, _, let action):
            guard isEnabled else { return }
            dismiss()
            Task { @MainActor in
                action()
            }
        case .submenu(_, _, let children):
            if panelStack.count > depth + 1, panelStack[depth + 1].parentRowIndex == rowIndex {
                return
            }
            closeLevels(fromDepth: depth + 1)
            openSubmenu(children: children, fromDepth: depth, parentRowIndex: rowIndex)
        case .sectionHeader, .separator:
            break
        }
    }

    private func openSubmenu(children: [FullScreenMenuRow], fromDepth: Int, parentRowIndex: Int) {
        guard panelStack.indices.contains(fromDepth) else { return }
        let parentLevel = panelStack[fromDepth]
        let childLevel = makeLevel(rows: children, depth: fromDepth + 1)
        childLevel.parentRowIndex = parentRowIndex

        let rowScreenRect = parentLevel.screenRect(forRowAt: parentRowIndex)
        let origin = computeSubmenuOrigin(
            size: childLevel.panel.frame.size,
            parentRowScreenRect: rowScreenRect,
            parentPanelFrame: parentLevel.panel.frame,
            screen: activeScreen
        )
        childLevel.panel.setFrameOrigin(origin)
        childLevel.panel.sharingType = parentLevel.panel.sharingType
        panelStack.append(childLevel)
        parentLevel.panel.addChildWindow(childLevel.panel, ordered: .above)
        childLevel.panel.level = parentLevel.panel.level
        presentPanelWithMicroFade(childLevel.panel)
    }

    private func closeLevels(fromDepth: Int) {
        guard fromDepth < panelStack.count else { return }
        while panelStack.count > fromDepth {
            let popped = panelStack.removeLast()
            popped.panel.parent?.removeChildWindow(popped.panel)
            popped.panel.orderOut(nil)
            popped.panel.contentView = nil
        }
    }

    private func presentPanelWithMicroFade(_ panel: FullScreenSafeContextMenuPanel) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0.0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.09
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }
    }

    private func computeRootOrigin(
        size: NSSize,
        screenPoint: NSPoint,
        anchorRect: NSRect?,
        screen: NSScreen?
    ) -> NSPoint {
        let bounds = (screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 8, dy: 8)
        var x: CGFloat
        var y: CGFloat
        if let anchorRect {
            // Dropdown button menu: align below button (or above if near bottom edge)
            x = anchorRect.minX
            y = anchorRect.minY - size.height - 4
            if y < bounds.minY {
                y = anchorRect.maxY + 4
            }
        } else {
            // Context menu: top-left at cursor
            x = screenPoint.x
            y = screenPoint.y - size.height
        }

        if x + size.width > bounds.maxX {
            x = max(bounds.minX, (anchorRect?.maxX ?? screenPoint.x) - size.width)
        }
        if x < bounds.minX { x = bounds.minX }
        if y < bounds.minY { y = bounds.minY }
        if y + size.height > bounds.maxY {
            y = max(bounds.minY, bounds.maxY - size.height)
        }
        return NSPoint(x: round(x), y: round(y))
    }

    private func computeSubmenuOrigin(
        size: NSSize,
        parentRowScreenRect: NSRect,
        parentPanelFrame: NSRect,
        screen: NSScreen?
    ) -> NSPoint {
        let bounds = (screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 8, dy: 8)
        var x = parentPanelFrame.maxX - 2
        if x + size.width > bounds.maxX {
            x = parentPanelFrame.minX - size.width + 2
        }
        var y = parentRowScreenRect.maxY + 5 - size.height
        if y < bounds.minY { y = bounds.minY }
        if y + size.height > bounds.maxY {
            y = max(bounds.minY, bounds.maxY - size.height)
        }
        if x < bounds.minX { x = bounds.minX }
        return NSPoint(x: round(x), y: round(y))
    }

    private func installMonitors() {
        localMouseMonitor = MenuScopedEventMonitor.local(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            guard Date().timeIntervalSince(self.shownAt) > 0.08 else { return event }
            let screenPt = NSEvent.mouseLocation
            let insideAnyPanel = self.panelStack.contains { $0.panel.frame.contains(screenPt) }
            if !insideAnyPanel {
                self.dismiss()
            }
            return event
        }

        globalMouseMonitor = MenuScopedEventMonitor.global(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard Date().timeIntervalSince(self.shownAt) > 0.15 else { return }
                let screenPt = NSEvent.mouseLocation
                let insideAnyPanel = self.panelStack.contains { $0.panel.frame.contains(screenPt) }
                if !insideAnyPanel {
                    self.dismiss()
                }
            }
        }

        localKeyMonitor = MenuScopedEventMonitor.local(matching: .keyDown) { [weak self] event in
            guard let self, !self.panelStack.isEmpty else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func removeMonitors() {
        localMouseMonitor?.invalidate()
        localMouseMonitor = nil
        globalMouseMonitor?.invalidate()
        globalMouseMonitor = nil
        localKeyMonitor?.invalidate()
        localKeyMonitor = nil
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let top = panelStack.last else { return false }
        let topDepth = panelStack.count - 1
        switch event.keyCode {
        case 53: // Escape
            dismiss()
            return true
        case 125: // Down Arrow
            if let next = top.nextSelectableIndex(after: top.highlightedRowIndex, delta: 1) {
                top.setHighlightedRow(next)
            }
            return true
        case 126: // Up Arrow
            if let prev = top.nextSelectableIndex(after: top.highlightedRowIndex, delta: -1) {
                top.setHighlightedRow(prev)
            }
            return true
        case 124: // Right Arrow
            if let idx = top.highlightedRowIndex,
               top.rows.indices.contains(idx),
               case .submenu(_, _, let children) = top.rows[idx] {
                openSubmenu(children: children, fromDepth: topDepth, parentRowIndex: idx)
                if let child = panelStack.last, let first = child.nextSelectableIndex(after: nil, delta: 1) {
                    child.setHighlightedRow(first)
                }
            }
            return true
        case 123: // Left Arrow
            if panelStack.count > 1 {
                closeLevels(fromDepth: panelStack.count - 1)
            }
            return true
        case 36, 76: // Return / Keypad Enter
            if let idx = top.highlightedRowIndex {
                handleActivate(depth: topDepth, rowIndex: idx)
            }
            return true
        default:
            return false
        }
    }
}

@MainActor
private final class FullScreenMenuLevel {
    let rows: [FullScreenMenuRow]
    let depth: Int
    var parentRowIndex: Int?
    private(set) var highlightedRowIndex: Int?
    let panel: FullScreenSafeContextMenuPanel
    private var rowViews: [Int: FullScreenMenuRowView] = [:]

    private static let verticalInset: CGFloat = 6
    private static let horizontalInset: CGFloat = 6
    private static let rowHeight: CGFloat = 26
    private static let separatorHeight: CGFloat = 11
    private static let headerHeight: CGFloat = 22

    init(
        rows: [FullScreenMenuRow],
        depth: Int,
        onHoverRow: @escaping (Int?) -> Void,
        onClickRow: @escaping (Int) -> Void
    ) {
        self.rows = rows
        self.depth = depth

        let showCheckColumn = rows.contains {
            if case .item(_, _, _, let isChecked, _, _) = $0 { return isChecked }
            return false
        }
        let showIconColumn = rows.contains {
            switch $0 {
            case .item(_, let img, _, _, _, _): return img != nil
            case .submenu(_, let img, _): return img != nil
            default: return false
            }
        }

        let font = NSFont.menuFont(ofSize: 13)
        let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        var maxTitleWidth: CGFloat = 116
        var hasSubmenu = false
        for row in rows {
            switch row {
            case .item(let title, _, _, _, _, _):
                let w = (title as NSString).size(withAttributes: [.font: font]).width
                maxTitleWidth = max(maxTitleWidth, w)
            case .submenu(let title, _, _):
                hasSubmenu = true
                let w = (title as NSString).size(withAttributes: [.font: font]).width
                maxTitleWidth = max(maxTitleWidth, w)
            case .sectionHeader(let title):
                let w = (title as NSString).size(withAttributes: [.font: headerFont]).width
                maxTitleWidth = max(maxTitleWidth, w)
            case .separator:
                break
            }
        }

        let leadingCols: CGFloat = (showCheckColumn ? 16 : 0) + (showIconColumn ? 22 : 0)
        let trailingCols: CGFloat = hasSubmenu ? 20 : 8
        let contentWidth = min(352, max(180, ceil(maxTitleWidth + leadingCols + trailingCols + 26)))
        let panelWidth = contentWidth + Self.horizontalInset * 2

        let totalContentHeight: CGFloat = rows.reduce(Self.verticalInset * 2) { acc, row in
            switch row {
            case .item, .submenu: return acc + Self.rowHeight
            case .separator: return acc + Self.separatorHeight
            case .sectionHeader: return acc + Self.headerHeight
            }
        }
        let maxScreenHeight = (NSScreen.main?.frame.height ?? 900) - 32
        let panelHeight = min(totalContentHeight, maxScreenHeight)

        let panel = FullScreenSafeContextMenuPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        )
        self.panel = panel

        let docView = FlippedMenuDocumentView(
            frame: NSRect(x: 0, y: 0, width: panelWidth, height: totalContentHeight)
        )

        var y: CGFloat = Self.verticalInset
        for (idx, row) in rows.enumerated() {
            switch row {
            case .separator:
                let sep = NSView(frame: NSRect(
                    x: Self.horizontalInset + 10,
                    y: y + 5,
                    width: contentWidth - 20,
                    height: 1
                ))
                sep.wantsLayer = true
                sep.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor
                docView.addSubview(sep)
                y += Self.separatorHeight

            case .sectionHeader(let title):
                let label = NSTextField(labelWithString: title)
                label.font = headerFont
                label.textColor = .secondaryLabelColor
                label.lineBreakMode = .byTruncatingTail
                label.frame = NSRect(
                    x: Self.horizontalInset + 10,
                    y: y + 4,
                    width: contentWidth - 20,
                    height: 15
                )
                docView.addSubview(label)
                y += Self.headerHeight

            case .item(let title, let image, let isEnabled, let isChecked, let isDestructive, _):
                let rowView = FullScreenMenuRowView(
                    frame: NSRect(x: Self.horizontalInset, y: y, width: contentWidth, height: Self.rowHeight),
                    title: title,
                    image: image,
                    isEnabled: isEnabled,
                    isChecked: isChecked,
                    isDestructive: isDestructive,
                    hasSubmenu: false,
                    showCheckColumn: showCheckColumn,
                    showIconColumn: showIconColumn,
                    onHoverChanged: { hovering in
                        if hovering { onHoverRow(idx) }
                    },
                    onClick: {
                        onClickRow(idx)
                    }
                )
                docView.addSubview(rowView)
                rowViews[idx] = rowView
                y += Self.rowHeight

            case .submenu(let title, let image, _):
                let rowView = FullScreenMenuRowView(
                    frame: NSRect(x: Self.horizontalInset, y: y, width: contentWidth, height: Self.rowHeight),
                    title: title,
                    image: image,
                    isEnabled: true,
                    isChecked: false,
                    isDestructive: false,
                    hasSubmenu: true,
                    showCheckColumn: showCheckColumn,
                    showIconColumn: showIconColumn,
                    onHoverChanged: { hovering in
                        if hovering { onHoverRow(idx) }
                    },
                    onClick: {
                        onClickRow(idx)
                    }
                )
                docView.addSubview(rowView)
                rowViews[idx] = rowView
                y += Self.rowHeight
            }
        }

        let innerContent: NSView
        if totalContentHeight > panelHeight {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.documentView = docView
            innerContent = scroll
        } else {
            innerContent = docView
        }

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useSolidSurface = NativeMenuPresenter.isSolidSurface || reduceTransparency
        if useSolidSurface {
            // Crisp opaque Solid menu surface matching PasteArc's Solid Light & Solid Dark appearance
            let solidView = SolidMenuContainerView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
            solidView.addSubview(innerContent)
            panel.contentView = solidView
        } else if #available(macOS 26.0, *) {
            // Native macOS 26/27 Liquid Glass menu surface matching PasteArc's LiquidStageContainer
            let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
            glass.style = .regular
            glass.cornerRadius = 14
            glass.tintColor = NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark
                    ? NSColor.windowBackgroundColor.withAlphaComponent(0.32)
                    : NSColor.white.withAlphaComponent(0.42)
            }
            glass.contentView = innerContent
            panel.contentView = glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
            effect.material = .menu
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 12
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            effect.layer?.borderWidth = 0.5
            effect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            effect.addSubview(innerContent)
            panel.contentView = effect
        }
    }

    func setHighlightedRow(_ newIndex: Int?) {
        if let old = highlightedRowIndex, old != newIndex {
            rowViews[old]?.isHighlighted = false
        }
        highlightedRowIndex = newIndex
        if let newIndex {
            rowViews[newIndex]?.isHighlighted = true
        }
    }

    func screenRect(forRowAt index: Int) -> NSRect {
        guard let view = rowViews[index] else { return panel.frame }
        let inWindow = view.convert(view.bounds, to: nil)
        return panel.convertToScreen(inWindow)
    }

    func nextSelectableIndex(after current: Int?, delta: Int) -> Int? {
        let count = rows.count
        guard count > 0 else { return nil }
        var idx = current ?? (delta > 0 ? -1 : count)
        for _ in 0..<count {
            idx = (idx + delta + count) % count
            if rows[idx].isSelectable {
                return idx
            }
        }
        return nil
    }
}

private final class FlippedMenuDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Crisp opaque Solid menu surface container that adapts automatically to Light and Dark Mode.
private final class SolidMenuContainerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (isDark
                ? NSColor(srgbRed: 0.145, green: 0.149, blue: 0.160, alpha: 1.0)
                : NSColor.windowBackgroundColor).cgColor
            layer?.borderWidth = 1.0
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor.black.withAlphaComponent(0.14)).cgColor
        }
    }
}

@MainActor
private final class FullScreenMenuRowView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private let isEnabledRow: Bool
    private let isDestructiveRow: Bool
    private let onHoverChanged: (Bool) -> Void
    private let onClick: () -> Void
    private let titleField: NSTextField
    private let iconView: NSImageView?
    private let checkView: NSImageView?
    private let chevronView: NSImageView?
    private var trackingAreaRef: NSTrackingArea?

    var isHighlighted: Bool = false {
        didSet {
            guard oldValue != isHighlighted else { return }
            updateAppearance()
        }
    }

    init(
        frame: NSRect,
        title: String,
        image: NSImage?,
        isEnabled: Bool,
        isChecked: Bool,
        isDestructive: Bool,
        hasSubmenu: Bool,
        showCheckColumn: Bool,
        showIconColumn: Bool,
        onHoverChanged: @escaping (Bool) -> Void,
        onClick: @escaping () -> Void
    ) {
        self.isEnabledRow = isEnabled
        self.isDestructiveRow = isDestructive
        self.onHoverChanged = onHoverChanged
        self.onClick = onClick

        let label = NSTextField(labelWithString: title)
        label.font = NSFont.menuFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        self.titleField = label

        if showCheckColumn && isChecked,
           let checkImg = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)) {
            checkImg.isTemplate = true
            let iv = NSImageView(image: checkImg)
            iv.imageScaling = .scaleProportionallyDown
            self.checkView = iv
        } else {
            self.checkView = nil
        }

        if let image {
            let iv = NSImageView(image: image)
            iv.imageScaling = .scaleProportionallyDown
            self.iconView = iv
        } else {
            self.iconView = nil
        }

        if hasSubmenu,
           let chevImg = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)) {
            chevImg.isTemplate = true
            let iv = NSImageView(image: chevImg)
            iv.imageScaling = .scaleProportionallyDown
            self.chevronView = iv
        } else {
            self.chevronView = nil
        }

        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        var x: CGFloat = 9
        if showCheckColumn {
            if let checkView {
                checkView.frame = NSRect(x: x, y: (frame.height - 12) / 2, width: 12, height: 12)
                addSubview(checkView)
            }
            x += 16
        }
        if showIconColumn {
            if let iconView {
                iconView.frame = NSRect(x: x, y: (frame.height - 15) / 2, width: 15, height: 15)
                addSubview(iconView)
            }
            x += 22
        }

        let trailingPad: CGFloat = hasSubmenu ? 22 : 10
        titleField.frame = NSRect(
            x: x,
            y: (frame.height - 17) / 2,
            width: max(40, frame.width - x - trailingPad),
            height: 17
        )
        addSubview(titleField)

        if let chevronView {
            chevronView.frame = NSRect(x: frame.width - 18, y: (frame.height - 11) / 2, width: 9, height: 11)
            addSubview(chevronView)
        }

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabledRow else { return }
        onHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard isEnabledRow else { return }
        onHoverChanged(false)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabledRow else { return }
        isHighlighted = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabledRow else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick()
        }
    }

    private func updateAppearance() {
        let activeHighlight = isHighlighted && isEnabledRow
        let highlightColor: NSColor = isDestructiveRow
            ? NSColor.systemRed.withAlphaComponent(0.90)
            : NSColor.controlAccentColor.withAlphaComponent(0.90)
        layer?.backgroundColor = activeHighlight
            ? highlightColor.cgColor
            : NSColor.clear.cgColor

        let textColor: NSColor
        if !isEnabledRow {
            textColor = .tertiaryLabelColor
        } else if activeHighlight {
            textColor = .white
        } else if isDestructiveRow {
            textColor = .systemRed
        } else {
            textColor = .labelColor
        }

        titleField.textColor = textColor
        iconView?.contentTintColor = textColor
        checkView?.contentTintColor = activeHighlight ? .white : .labelColor
        chevronView?.contentTintColor = activeHighlight ? .white : .secondaryLabelColor
    }
}

// MARK: - SwiftUI Full-Screen-Safe Dropdown Menu Button

/// Drop-in replacement for SwiftUI `Menu` inside `.nonactivatingPanel` overlays (e.g. Spotlight Command Bar).
/// - On normal Desktop Spaces: pops up a 100% native `NSMenu` with macOS 27 `preferredImageVisibility = .visible`.
/// - Over Native Full-Screen Spaces: pops up `FullScreenSafeContextMenuPanel` directly above the Full-Screen app.
public struct NativeMenuButton<Label: View>: View {
    private let entriesBuilder: () -> [NativeMenuEntry]
    private let labelBuilder: () -> Label
    @State private var anchorBox = NativeMenuAnchorBox()

    public init(
        entries: @escaping () -> [NativeMenuEntry],
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.entriesBuilder = entries
        self.labelBuilder = label
    }

    public var body: some View {
        Button {
            presentMenu()
        } label: {
            labelBuilder()
        }
        .buttonStyle(.plain)
        .background(NativeMenuAnchorRepresentable(box: anchorBox))
    }

    private func presentMenu() {
        guard let anchorView = anchorBox.view, let window = anchorView.window else { return }
        let entries = entriesBuilder()
        guard !entries.isEmpty else { return }
        let localPt = NSPoint(x: 0, y: anchorView.isFlipped ? anchorView.bounds.maxY + 2 : -2)
        let rectInWin = anchorView.convert(anchorView.bounds, to: nil)
        let anchorScreenRect = window.convertToScreen(rectInWin)
        NativeMenuPresenter.present(
            entries: entries,
            at: localPt,
            in: anchorView,
            anchorScreenRect: anchorScreenRect
        )
    }
}

@MainActor
private final class NativeMenuAnchorBox {
    weak var view: NSView?
}

private struct NativeMenuAnchorRepresentable: NSViewRepresentable {
    let box: NativeMenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        box.view = v
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

// MARK: - Centralized Right-Click Router for `.nativeContextMenu`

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
    private var monitor: MenuScopedEventMonitor?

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
        monitor = MenuScopedEventMonitor.local(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleContextClick(event) ? nil : event
        }
    }

    private func removeMonitor() {
        monitor?.invalidate()
        monitor = nil
    }

    private func handleContextClick(_ event: NSEvent) -> Bool {
        let isContextClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick, let win = event.window else { return false }
        guard !(win is FullScreenSafeContextMenuPanel) else { return false }

        // If a Full-Screen menu is already open and the user right-clicks a different item,
        // dismiss the old menu first and immediately open the new one.
        if NativeContextMenuState.shared.isMenuOpen {
            NativeMenuPresenter.dismissFullScreenMenuIfOpen()
        }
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
        // Handled directly via `NativeMenuPresenter` so Full-Screen non-activating panels
        // never trigger Space switching or hidden-behind-FullScreen menus.
        nil
    }

    func presentContextMenu(with event: NSEvent) {
        guard let entries = menuBuilder?(), !entries.isEmpty else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        NativeMenuPresenter.present(entries: entries, at: localPoint, in: self)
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
    /// Attaches a 100% native AppKit right-click / Control-click menu with guaranteed
    /// SF Symbol icons (including macOS 27 `preferredImageVisibility = .visible`) and
    /// Full-Screen `.nonactivatingPanel` visibility while remaining completely transparent
    /// to left-clicks, drags, hovers, and scrolling.
    func nativeContextMenu(_ entries: @escaping () -> [NativeMenuEntry]) -> some View {
        overlay(NativeContextMenuRepresentable(menuBuilder: entries))
    }
}
