import AppKit
import Foundation
import DesignSystem

/// Suite 21: Modern Features & Regression Guard (Runtime AppKit NSMenu, Full-Screen Space Safety,
/// App-Wide Accessibility Reset Detection & Feature-Toggle / Secret-Clip Isolation).
@MainActor
func runModernFeaturesAndRegressionSuite(check: (Bool, String) -> Void) {
    // MARK: - 21A: NativeMenuBuilder & NativeContextMenuState Real Runtime AppKit Verification
    var invokedCount = 0
    let testEntries: [NativeMenuEntry] = [
        .separator, // leading separator must be stripped
        .item(title: "Paste", systemImage: "doc.on.clipboard", isEnabled: true, isChecked: false) {
            invokedCount += 1
        },
        .separator,
        .separator, // consecutive separator must be deduplicated
        .item(title: "Force Plain Text", systemImage: "text.alignleft", isEnabled: true, isChecked: true) {},
        .item(title: "Unavailable Action", systemImage: "lock.fill", isEnabled: false, isChecked: false) {
            invokedCount += 99
        },
        .submenu(
            title: "Transform",
            systemImage: "wand.and.stars",
            children: [
                .separator,
                .item(title: "UPPERCASE", systemImage: "textformat.size.larger") {},
                .separator
            ]
        ),
        .submenu(title: "Empty Submenu", systemImage: "folder", children: []), // empty submenu must be omitted
        .separator // trailing separator must be stripped
    ]

    let builtMenu = NativeMenuBuilder.buildMenu(from: testEntries)
    check(builtMenu.autoenablesItems == false, "Suite21A: NativeMenuBuilder disables autoenablesItems")
    check(builtMenu.showsStateColumn == true, "Suite21A: NativeMenuBuilder enables showsStateColumn for checkmarks")
    check(builtMenu.items.count == 5, "Suite21A: NativeMenuBuilder strips leading/trailing/duplicate separators & empty submenus (got \(builtMenu.items.count))")

    if builtMenu.items.count == 5 {
        let pasteItem = builtMenu.items[0]
        let sepItem = builtMenu.items[1]
        let checkedItem = builtMenu.items[2]
        let disabledItem = builtMenu.items[3]
        let subParent = builtMenu.items[4]

        check(pasteItem.title == "Paste" && pasteItem.isEnabled, "Suite21A: primary item preserves title & enabled state")
        check(pasteItem.image != nil && pasteItem.image?.isTemplate == true, "Suite21A: primary item attaches template SF Symbol image")
        check(sepItem.isSeparatorItem, "Suite21A: single separator preserved between groups")
        check(checkedItem.state == .on && checkedItem.image != nil, "Suite21A: isChecked sets NSMenuItem.state == .on with icon")
        check(!disabledItem.isEnabled && disabledItem.action == nil && disabledItem.target == nil, "Suite21A: disabled item clears target/action cleanly")
        check(subParent.image != nil && subParent.image?.isTemplate == true, "Suite21A: submenu parent attaches template SF Symbol image")
        check(subParent.submenu?.items.count == 1 && subParent.submenu?.items.first?.image != nil, "Suite21A: submenu strips stray separators and preserves child SF Symbol icon")

        // Verify macOS 27 (Golden Gate)+ preferredImageVisibility == .visible (1) so AppKit never hides SF Symbol icons
        let getVisSel = NSSelectorFromString("preferredImageVisibility")
        if pasteItem.responds(to: getVisSel) {
            let primaryVis = pasteItem.value(forKey: "preferredImageVisibility") as? Int
            let subParentVis = subParent.value(forKey: "preferredImageVisibility") as? Int
            let subChildVis = subParent.submenu?.items.first?.value(forKey: "preferredImageVisibility") as? Int
            check(primaryVis == 1, "Suite21A: macOS 27+ sets preferredImageVisibility == .visible (1) on primary item (got \(String(describing: primaryVis)))")
            check(subParentVis == 1 && subChildVis == 1, "Suite21A: macOS 27+ sets preferredImageVisibility == .visible (1) on submenu parent & child")
        }

        // Invoke action trampoline directly to verify zero-leak closure execution
        if let target = pasteItem.target as? NSObject, let action = pasteItem.action {
            target.perform(action, with: pasteItem)
        }
        check(invokedCount == 1, "Suite21A: NativeMenuActionTrampoline executes item closure exactly once")
    }

    check(NativeContextMenuState.shared.isMenuOpen == false, "Suite21A: NativeContextMenuState.isMenuOpen defaults to false")
    NativeContextMenuState.shared.isMenuOpen = true
    check(NativeContextMenuState.shared.isMenuOpen == true, "Suite21A: NativeContextMenuState.isMenuOpen toggles cleanly")
    NativeContextMenuState.shared.isMenuOpen = false

    // MARK: - 21B: Source-Wide Zero SwiftUI .contextMenu Regression & Full-Screen Space Safety
    let sourceRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Sources", isDirectory: true)
    let readSrc: (String) -> String? = { relPath in
        try? String(contentsOf: sourceRoot.appendingPathComponent(relPath), encoding: .utf8)
    }

    let appRoot = sourceRoot.appendingPathComponent("PasteArcApp", isDirectory: true)
    if FileManager.default.fileExists(atPath: appRoot.path) {
        var strayContextMenuFiles: [String] = []
        if let enumerator = FileManager.default.enumerator(at: appRoot, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
                for rawLine in content.components(separatedBy: .newlines) {
                    let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*") { continue }
                    if trimmed.contains(".contextMenu") {
                        strayContextMenuFiles.append(fileURL.lastPathComponent)
                        break
                    }
                }
            }
        }
        check(
            strayContextMenuFiles.isEmpty,
            "Suite21B: Zero SwiftUI .contextMenu regressions across PasteArcApp (found: \(strayContextMenuFiles.joined(separator: ", ")))"
        )
    }

    if let nativeMenuSrc = readSrc("DesignSystem/NativeContextMenu.swift") {
        check(nativeMenuSrc.contains("override func acceptsFirstMouse(for event: NSEvent?) -> Bool"), "Suite21B: NativeContextMenuHostView overrides acceptsFirstMouse for inactive Full-Screen panels")
        check(nativeMenuSrc.contains("override func rightMouseDown(with event: NSEvent)"), "Suite21B: NativeContextMenuHostView handles rightMouseDown directly")
        check(nativeMenuSrc.contains("NativeMenuPresenter.present(entries: entries, at: localPoint, in: self)"), "Suite21B: NativeContextMenuHostView routes through NativeMenuPresenter for Full-Screen Space visibility")
        check(nativeMenuSrc.contains("final class FullScreenSafeContextMenuPanel: NSPanel"), "Suite21B: FullScreenSafeContextMenuPanel provides .fullScreenAuxiliary floating menu above Full-Screen Spaces")
        check(nativeMenuSrc.contains("hostWindow.addChildWindow(level.panel, ordered: .above)"), "Suite21B: FullScreenSafeContextMenuPanel attaches as child window of host panel for guaranteed Full-Screen Space placement")
        check(nativeMenuSrc.contains("collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]"), "Suite21B: FullScreenSafeContextMenuPanel matches SpotlightPanel Space collectionBehavior (no .transient)")
        check(nativeMenuSrc.contains("override func mouseDown(with event: NSEvent)"), "Suite21B: FullScreenMenuRowView handles mouseDown so AppKit reliably delivers mouseUp on non-activating panels")
        check(nativeMenuSrc.contains("NSGlassEffectView("), "Suite21B: FullScreenSafeContextMenuPanel uses native macOS 26+ NSGlassEffectView Liquid Glass surface")
        check(nativeMenuSrc.contains("public struct NativeMenuButton"), "Suite21B: NativeMenuButton provides Full-Screen-safe dropdowns with macOS 27 icon visibility")
    }

    // Real runtime verification: `.nonactivatingPanel` must always route through FullScreenSafeContextMenuPanel
    let sampleNonActivatingPanel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
    )
    check(
        NativeMenuPresenter.shouldUseFloatingMenuPanel(for: sampleNonActivatingPanel) == true,
        "Suite21B: NativeMenuPresenter routes .nonactivatingPanel overlays directly to FullScreenSafeContextMenuPanel"
    )
    let sampleRegularWindow = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
        styleMask: [.titled],
        backing: .buffered,
        defer: true
    )
    check(
        NativeMenuPresenter.shouldUseFloatingMenuPanel(for: sampleRegularWindow) == false,
        "Suite21B: Standard titled NSWindow keeps native NSMenu.popUp on Desktop Spaces"
    )

    // Verify all Main Stage & Menu Bar primary dropdown menus use Full-Screen-safe NativeMenuButton
    if let cmdBarSrc = readSrc("PasteArcApp/Features/Spotlight/SpotlightCommandBarView.swift"),
       let rootBarsSrc = readSrc("PasteArcApp/Features/MainStage/PasteArcRootBars.swift"),
       let pinBarSrc = readSrc("PasteArcApp/Features/MainStage/PinboardBarView.swift"),
       let menuBarPopoverSrc = readSrc("PasteArcApp/Features/MenuBar/MenuBarPopoverView.swift") {
        check(cmdBarSrc.contains("NativeMenuButton {"), "Suite21B: SpotlightCommandBarView 3-dot workspaceOptionsMenu uses NativeMenuButton")
        check(rootBarsSrc.contains("NativeMenuButton {"), "Suite21B: PasteArcRootBars filter & grouping menus use NativeMenuButton")
        check(pinBarSrc.contains("NativeMenuButton {"), "Suite21B: PinboardBarView Smart Pinboards menu uses NativeMenuButton")
        check(menuBarPopoverSrc.contains("NativeMenuButton(entries:"), "Suite21B: MenuBarPopoverView footer Pause & Forms dropdowns use Full-Screen-safe NativeMenuButton")
    }

    // Verify every remaining SwiftUI Menu file across PasteArcApp opts into .labelStyle(.titleAndIcon) for macOS 27
    let swiftUIMenuFiles = [
        "PasteArcApp/Features/MainStage/MultiSelectActionBar.swift",
        "PasteArcApp/Features/MainStage/ContentLensInspectorView.swift",
        "PasteArcApp/Features/MainStage/PasteArcRootOverlays.swift",
        "PasteArcApp/Features/Spotlight/SpotlightLivePreviewPane.swift",
        "PasteArcApp/Features/Spotlight/SpotlightLivePreviewPane+Stages.swift",
        "PasteArcApp/Features/ShakeWheel/ShakeWheelStudioChrome.swift",
        "PasteArcApp/Features/Sequence/PasteSequenceDrawerView.swift",
        "PasteArcApp/Features/Sequence/PasteSequenceOptionsAndEditor.swift",
        "PasteArcApp/Features/Settings/SettingsLicenseCard.swift"
    ]
    for rel in swiftUIMenuFiles {
        if let src = readSrc(rel) {
            check(src.contains(".labelStyle(.titleAndIcon)"), "Suite21B: \(rel) applies .labelStyle(.titleAndIcon) for macOS 27 menu icons")
        } else {
            check(false, "Suite21B: \(rel) must be readable")
        }
    }

    if let floatSrc = readSrc("PasteArcApp/Features/MainStage/FloatingPanelController.swift") {
        check(floatSrc.contains("panel.level = .statusBar"), "Suite21B: SpotlightPanel uses .statusBar level to float above Full-Screen apps")
        check(floatSrc.contains("targetPanel.orderFrontRegardless()"), "Suite21B: SpotlightPanel uses orderFrontRegardless before makeKeyAndOrderFront")
        if let searchRange = floatSrc.range(of: "public func activatePanelForSearch()") {
            let tail = String(floatSrc[searchRange.lowerBound...].prefix(260))
            check(!tail.contains("activate(ignoringOtherApps: true)"), "Suite21B: activatePanelForSearch never calls NSApp.activate (prevents Full-Screen Space switch)")
        }
    }

    if let floatMonSrc = readSrc("PasteArcApp/Features/MainStage/FloatingPanelController+QueuePillAndMonitors.swift") {
        check(floatMonSrc.contains("NativeContextMenuState.shared.isMenuOpen"), "Suite21B: FloatingPanelController guards dismiss monitors while native context menu is open")
    }

    if let menuBarCtrlSrc = readSrc("PasteArcApp/Features/MenuBar/MenuBarController.swift") {
        if let showRange = menuBarCtrlSrc.range(of: "func showPopover()"),
           let hideRange = menuBarCtrlSrc.range(of: "func hidePopover(") {
            let showBody = String(menuBarCtrlSrc[showRange.lowerBound..<hideRange.lowerBound])
            check(!showBody.contains("NSApp.activate(ignoringOtherApps: true)"), "Suite21B: MenuBarController.showPopover never calls NSApp.activate (prevents Full-Screen Space switch)")
        }
        check(menuBarCtrlSrc.contains("NativeContextMenuState.shared.isMenuOpen"), "Suite21B: MenuBarController guards globalMouseMonitor & resignObserver during open context menu")
    }

    if let revMonSrc = readSrc("PasteArcApp/Features/Revolver/InlineGhostPanelController+InputAndMonitors.swift") {
        check(revMonSrc.contains("NativeContextMenuState.shared.isMenuOpen"), "Suite21B: Revolver guards outsideClickMonitor & key tap during open context menu")
    }

    if let airSrc = readSrc("PasteArcApp/Features/AirClips/AirClipPanelController.swift") {
        check(airSrc.contains("level = .floating") && airSrc.contains("PasteArcWindowRegistry.shared.register(self, role: .ambientFloating)"), "Suite21B: AirClipPanel uses .floating level and registers as .ambientFloating in PasteArcWindowRegistry")
        check(airSrc.contains("override func acceptsFirstMouse(for event: NSEvent?) -> Bool"), "Suite21B: AirClipInteractiveHostView overrides acceptsFirstMouse for Full-Screen clicks")
        check(airSrc.contains("NativeMenuPresenter.present(menu: ctxMenu, at: localPoint, in: self)"), "Suite21B: AirClip right-click menu routes through NativeMenuPresenter for Full-Screen visibility")
    }

    // MARK: - 21C: App-Wide Accessibility Reset Detection Contracts
    if let storeSrc = readSrc("PasteArcApp/App/SettingsStore.swift"),
       let prefsSrc = readSrc("PasteArcApp/Coordinator/UserPreferencesStore.swift"),
       let bannerSrc = readSrc("PasteArcApp/Features/MainStage/PasteArcRootView+Banners.swift"),
       let menuBarViewSrc = readSrc("PasteArcApp/Features/MenuBar/MenuBarPopoverView.swift"),
       let settingsPrimSrc = readSrc("PasteArcApp/Features/Settings/SettingsDesignPrimitives.swift") {
        check(storeSrc.contains("hadAccessibilityPermissionBefore"), "Suite21C: SettingsStore persists hadAccessibilityPermissionBefore")
        check(prefsSrc.contains("hadAccessibilityPermissionBefore"), "Suite21C: UserPreferencesStore exposes hadAccessibilityPermissionBefore")
        check(bannerSrc.contains("isAccessibilityPermissionReset"), "Suite21C: Main Stage banner surfaces Accessibility Reset guidance")
        check(menuBarViewSrc.contains("needsAccessibilityAttention"), "Suite21C: Menu Bar popover surfaces Accessibility attention banner")
        check(settingsPrimSrc.contains("SettingsAccessibilityRequirementCard"), "Suite21C: Settings exposes unified SettingsAccessibilityRequirementCard")
    } else {
        check(false, "Suite21C: Accessibility reset detection source files must be readable")
    }

    // MARK: - 21D: Feature-Toggle & Secret-Clip Isolation Contracts
    if let cardMenuSrc = readSrc("PasteArcApp/Features/MainStage/ClipCardContextMenu.swift"),
       let cardViewSrc = readSrc("PasteArcApp/Features/MainStage/ClipCardView.swift"),
       let menuBarViewSrc = readSrc("PasteArcApp/Features/MenuBar/MenuBarPopoverView.swift"),
       let revViewSrc = readSrc("PasteArcApp/Features/Revolver/InlineGhostPasteView.swift"),
       let sysIntSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+SystemIntegration.swift"),
       let selSeqSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+SelectionAndSequence.swift") {
        check(cardMenuSrc.contains("if pasteSequenceEnabled && item.sensitivity != .sensitiveSecret"), "Suite21D: ClipCardContextMenu gates Paste Sequence by toggle & Secret isolation")
        check(cardMenuSrc.contains("if airClipEnabled && item.sensitivity != .sensitiveSecret"), "Suite21D: ClipCardContextMenu gates Pin to Air by toggle & Secret isolation")
        check(cardViewSrc.contains("flags.contains(.option), !isInTrash, pasteSequenceEnabled"), "Suite21D: ClipCardView ⌥+Click gates Paste Sequence by toggle")
        check(menuBarViewSrc.contains("coordinator.airClipConfig.isEnabled && !isSecret"), "Suite21D: MenuBarPopoverView gates Pin to Air by toggle & Secret isolation")
        check(revViewSrc.contains("item.sensitivity != .sensitiveSecret"), "Suite21D: InlineGhostPasteView guards Secret clips from Pin to Air / Pin Clip")
        check(sysIntSrc.contains("guard item.sensitivity != .sensitiveSecret else"), "Suite21D: AppCoordinator.pinToAir enforces Secret-clip block at coordinator boundary")
        check(selSeqSrc.contains("guard pasteSequenceEnabled else"), "Suite21D: AppCoordinator.runPinboardAsSequence enforces pasteSequenceEnabled at coordinator boundary")
    } else {
        check(false, "Suite21D: Feature-toggle & Secret-clip source files must be readable")
    }

    // MARK: - 21E: 4-State Surface Consistency (Liquid Glass & Solid × Light & Dark)
    check(NativeMenuPresenter.isSolidSurface == false, "Suite21E: NativeMenuPresenter.isSolidSurface defaults to false")
    NativeMenuPresenter.isSolidSurface = true
    check(NativeMenuPresenter.isSolidSurface == true, "Suite21E: NativeMenuPresenter.isSolidSurface toggles cleanly for Solid mode")
    NativeMenuPresenter.isSolidSurface = false

    if let glassEngineSrc = readSrc("DesignSystem/LiquidGlassEngine.swift"),
       let visualEffectsSrc = readSrc("DesignSystem/VisualEffects.swift"),
       let nativeMenuSrc = readSrc("DesignSystem/NativeContextMenu.swift"),
       let rootViewSrc = readSrc("PasteArcApp/Features/MainStage/PasteArcRootView.swift"),
       let settingsWinSrc = readSrc("PasteArcApp/Features/Settings/SettingsWindowView.swift"),
       let menuBarSrc = readSrc("PasteArcApp/Features/MenuBar/MenuBarPopoverView.swift"),
       let appSrc = readSrc("PasteArcApp/App/PasteArcApp.swift") {
        check(glassEngineSrc.contains("var pasteArcIsSolidSurface: Bool"), "Suite21E: LiquidGlassEngine exposes pasteArcIsSolidSurface environment key")
        check(visualEffectsSrc.contains("@Environment(\\.pasteArcIsSolidSurface)"), "Suite21E: VisualEffects honors pasteArcIsSolidSurface in Bento cards & FloatingGlassToast")
        check(nativeMenuSrc.contains("SolidMenuContainerView"), "Suite21E: NativeContextMenu renders SolidMenuContainerView when Solid mode is active")
        check(rootViewSrc.contains(".environment(\\.pasteArcIsSolidSurface, isSolid)"), "Suite21E: PasteArcRootView injects pasteArcIsSolidSurface environment")
        check(settingsWinSrc.contains(".environment(\\.pasteArcIsSolidSurface, isSolid)"), "Suite21E: SettingsWindowView injects pasteArcIsSolidSurface environment")
        check(menuBarSrc.contains(".environment(\\.pasteArcIsSolidSurface, isSolid)"), "Suite21E: MenuBarPopoverView injects pasteArcIsSolidSurface environment")
        check(appSrc.contains("NativeMenuPresenter.isSolidSurface = (coord.surfaceAppearance == .solid)"), "Suite21E: PasteArcApp syncs NativeMenuPresenter.isSolidSurface live with surfaceAppearance")
        check(appSrc.contains("coord.applyColorThemeMode()"), "Suite21E: PasteArcApp applies ColorThemeMode to NSApp.appearance at launch & on change")
    } else {
        check(false, "Suite21E: Surface consistency source files must be readable")
    }

    if let appearanceSectionSrc = readSrc("PasteArcApp/Features/Settings/SettingsAppearanceSection.swift"),
       let coordSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator.swift"),
       let updaterSrc = readSrc("PasteArcApp/App/SparkleUpdaterController.swift"),
       let generalSrc = readSrc("PasteArcApp/Features/Settings/SettingsGeneralSection.swift") {
        check(appearanceSectionSrc.contains("ColorThemeModePicker("), "Suite21E: SettingsAppearanceSection exposes System/Light/Dark ColorThemeModePicker")
        check(coordSrc.contains("public func applyColorThemeMode()"), "Suite21E: AppCoordinator exposes applyColorThemeMode() backed by NSApp.appearance")
        check(updaterSrc.contains("public func checkGitHubReleases("), "Suite21E: SparkleUpdaterController provides on-demand GitHub Releases update checking")
        check(updaterSrc.contains("public static func isVersion(_ remote: String, newerThan local: String) -> Bool"), "Suite21E: SparkleUpdaterController implements numeric SemVer comparison")
        check(generalSrc.contains("openSourceCard"), "Suite21E: SettingsGeneralSection displays GPLv3 Open Source & Community card")
    } else {
        check(false, "Suite21E: ColorThemeMode & GitHub updater source files must be readable")
    }

    print("✅ Suite 22 (Modern Features — Runtime NativeMenuBuilder, Full-Screen Space Safety, 4-State Surface Consistency & Feature-Toggle Isolation): PASS")
}
