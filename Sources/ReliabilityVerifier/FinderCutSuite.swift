import Foundation
import CoreModels

@MainActor
func runFinderCutSuite(check: (Bool, String) -> Void) {
    // 1. Strict Finder-only bundle scoping
    check(FinderCutPolicy.isFinderBundleID("com.apple.finder"), "FinderCut: recognizes com.apple.finder")
    check(!FinderCutPolicy.isFinderBundleID("com.apple.Safari"), "FinderCut: ignores Safari")
    check(!FinderCutPolicy.isFinderBundleID("com.apple.dt.Xcode"), "FinderCut: ignores Xcode")
    check(!FinderCutPolicy.isFinderBundleID(nil), "FinderCut: ignores nil bundle ID")

    // 2. Text-editing AX role guard (renaming files & Finder Search bar)
    check(FinderCutPolicy.isTextEditingRole("AXTextField", subrole: nil), "FinderCut: bypasses AXTextField (file rename)")
    check(FinderCutPolicy.isTextEditingRole("AXTextArea", subrole: nil), "FinderCut: bypasses AXTextArea")
    check(FinderCutPolicy.isTextEditingRole("AXSearchField", subrole: nil), "FinderCut: bypasses AXSearchField")
    check(FinderCutPolicy.isTextEditingRole("AXComboBox", subrole: nil), "FinderCut: bypasses AXComboBox")
    check(FinderCutPolicy.isTextEditingRole("AXGroup", subrole: "AXSecureTextField"), "FinderCut: bypasses AXSecureTextField subrole")
    check(!FinderCutPolicy.isTextEditingRole("AXOutline", subrole: nil), "FinderCut: allows Finder AXOutline file list")
    check(!FinderCutPolicy.isTextEditingRole("AXBrowser", subrole: nil), "FinderCut: allows Finder AXBrowser column view")

    // 3. Auxiliary Finder window guard (Get Info, Go to Folder, Connect to Server, Quick Look)
    check(FinderCutPolicy.isBypassedFinderWindow(role: "AXWindow", subrole: "AXDialog"), "FinderCut: bypasses AXDialog (Connect to Server / Go to Folder)")
    check(FinderCutPolicy.isBypassedFinderWindow(role: "AXWindow", subrole: "AXFloatingWindow"), "FinderCut: bypasses AXFloatingWindow (Get Info / Inspector)")
    check(FinderCutPolicy.isBypassedFinderWindow(role: "AXSheet", subrole: nil), "FinderCut: bypasses AXSheet")
    check(!FinderCutPolicy.isBypassedFinderWindow(role: "AXWindow", subrole: "AXStandardWindow"), "FinderCut: allows standard Finder browser window")
    check(
        !FinderCutPolicy.shouldInterceptCut(isEnabled: true, isFinderFrontmost: true, isEditingText: false, isBypassedWindow: true, isSyntheticEvent: false, isAnyPasteArcSurfaceVisible: false),
        "FinderCut: blocks Cmd+X inside Get Info / Quick Look / dialogs"
    )

    // 4. Same-folder paste guard
    let downloads = URL(fileURLWithPath: "/tmp/Downloads", isDirectory: true)
    let docs = URL(fileURLWithPath: "/tmp/Documents", isDirectory: true)
    let fileInDownloads = URL(fileURLWithPath: "/tmp/Downloads/Report.pdf")
    check(FinderCutPolicy.isSameDestinationFolder(sourceURLs: [fileInDownloads], destinationFolderURL: downloads), "FinderCut: detects same-folder paste")
    check(!FinderCutPolicy.isSameDestinationFolder(sourceURLs: [fileInDownloads], destinationFolderURL: docs), "FinderCut: allows different-folder paste")
    check(!FinderCutPolicy.isSameDestinationFolder(sourceURLs: [fileInDownloads], destinationFolderURL: nil), "FinderCut: nil destination fails open")

    // 5. Multi-layout key intent resolution (QWERTY, Persian physical keycode, Dvorak/Colemak Latin)
    check(FinderCutPolicy.resolveKeyIntent(keyCode: FinderCutPolicy.keyCodeX, lowercaseLatinChar: "x") == .cut, "FinderCut KeyIntent: QWERTY X -> cut")
    check(FinderCutPolicy.resolveKeyIntent(keyCode: FinderCutPolicy.keyCodeX, lowercaseLatinChar: "ط") == .cut, "FinderCut KeyIntent: Persian physical X -> cut")
    check(FinderCutPolicy.resolveKeyIntent(keyCode: FinderCutPolicy.keyCodeV, lowercaseLatinChar: "ر") == .paste, "FinderCut KeyIntent: Persian physical V -> paste")
    check(FinderCutPolicy.resolveKeyIntent(keyCode: 11, lowercaseLatinChar: "x") == .cut, "FinderCut KeyIntent: Dvorak remapped X -> cut")
    check(FinderCutPolicy.resolveKeyIntent(keyCode: FinderCutPolicy.keyCodeC, lowercaseLatinChar: "c") == .copy, "FinderCut KeyIntent: Cmd+C -> copy")
    check(FinderCutPolicy.resolveKeyIntent(keyCode: FinderCutPolicy.keyCodeEscape, lowercaseLatinChar: nil) == .escape, "FinderCut KeyIntent: Esc -> escape")

    // 6. Interception guards (synthetic events, PasteArc surfaces, Paste Sequence hijack, 0ms Cmd+C disarm)
    check(
        FinderCutPolicy.shouldInterceptCut(isEnabled: true, isFinderFrontmost: true, isEditingText: false, isSyntheticEvent: false, isAnyPasteArcSurfaceVisible: false),
        "FinderCut: intercepts Cmd+X in Finder file view"
    )
    check(
        !FinderCutPolicy.shouldInterceptCut(isEnabled: true, isFinderFrontmost: true, isEditingText: true, isSyntheticEvent: false, isAnyPasteArcSurfaceVisible: false),
        "FinderCut: does NOT intercept Cmd+X while renaming file"
    )
    check(
        !FinderCutPolicy.shouldInterceptCut(isEnabled: true, isFinderFrontmost: true, isEditingText: false, isSyntheticEvent: true, isAnyPasteArcSurfaceVisible: false),
        "FinderCut: does NOT re-intercept own synthetic event"
    )
    check(
        !FinderCutPolicy.shouldInterceptCut(isEnabled: true, isFinderFrontmost: true, isEditingText: false, isSyntheticEvent: false, isAnyPasteArcSurfaceVisible: true),
        "FinderCut: yields when PasteArc surface is visible"
    )
    check(
        !FinderCutPolicy.shouldInterceptPaste(
            isEnabled: true, isFinderFrontmost: true, isEditingText: false, isSyntheticEvent: false,
            isAnyPasteArcSurfaceVisible: false, isPasteSequenceHijacking: true,
            hasActiveCut: true, currentChangeCount: 42, cutChangeCount: 42
        ),
        "FinderCut: yields Cmd+V when Paste Sequence hijack is active"
    )
    check(
        FinderCutPolicy.shouldCancelOnCopy(isEnabled: true, isFinderFrontmost: true, isEditingText: false, hasActiveCut: true),
        "FinderCut: 0ms Cmd+C disarm triggers when Cut is active in Finder"
    )
    check(
        !FinderCutPolicy.shouldCancelOnCopy(isEnabled: true, isFinderFrontmost: true, isEditingText: true, hasActiveCut: true),
        "FinderCut: Cmd+C in text field does not trigger disarm policy"
    )

    // 7. Full Cmd+X -> Cmd+C capture -> Cmd+V -> Opt+Cmd+V lifecycle + double-cut history suppression ring
    var sm = FinderCutSessionStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    check(!sm.hasActiveCut, "FinderCut SM: starts idle")

    sm.beginCut(baselineChangeCount: 100, skipHistory: true, now: t0)
    check(sm.isAwaitingCapture && sm.awaitingBaselineChangeCount == 100, "FinderCut SM: exposes awaiting state for rapid synchronous promotion")
    check(sm.shouldSuppressHistoryCapture(changeCount: 101, skipHistoryEnabled: true), "FinderCut SM: suppresses imminent baseline+1 cut copy when skipHistory=true")
    check(!sm.shouldSuppressHistoryCapture(changeCount: 101, skipHistoryEnabled: false), "FinderCut SM: does not suppress when skipHistory=false")

    let confirmed = sm.confirmCutCaptured(changeCount: 101, itemCount: 1, firstItemName: "Protocol_2026.pdf", skipHistory: true, now: t0)
    check(confirmed && sm.hasActiveCut && sm.activeCutLabel == "Protocol_2026.pdf", "FinderCut SM: confirms single-file cut with filename")

    // Rapid second Cmd+X on another file must NOT leak changeCount 101 into history!
    sm.beginCut(baselineChangeCount: 101, skipHistory: true, now: t0.addingTimeInterval(1))
    _ = sm.confirmCutCaptured(changeCount: 102, itemCount: 1, firstItemName: "Second.pdf", skipHistory: true, now: t0.addingTimeInterval(1))
    check(sm.shouldSuppressHistoryCapture(changeCount: 101, skipHistoryEnabled: true), "FinderCut SM: retains prior cut changeCount 101 in suppression ring")
    check(sm.shouldSuppressHistoryCapture(changeCount: 102, skipHistoryEnabled: true), "FinderCut SM: suppresses latest cut changeCount 102")

    // Valid Cmd+V consumes cut once
    let moved = sm.consumeForMove(currentChangeCount: 102, now: t0.addingTimeInterval(15))
    check(moved && !sm.hasActiveCut, "FinderCut SM: consumes active cut on matching Cmd+V")
    check(!sm.consumeForMove(currentChangeCount: 102, now: t0.addingTimeInterval(16)), "FinderCut SM: second Cmd+V does not re-trigger move")

    // 8. Stale-cut auto-expiration (10-minute TTL guard)
    sm.beginCut(baselineChangeCount: 150, skipHistory: true, now: t0)
    _ = sm.confirmCutCaptured(changeCount: 151, itemCount: 1, firstItemName: "Stale.txt", skipHistory: true, now: t0)
    check(!sm.invalidateIfExpired(now: t0.addingTimeInterval(300)), "FinderCut SM: still valid at 5 minutes")
    check(sm.invalidateIfExpired(now: t0.addingTimeInterval(605)), "FinderCut SM: auto-expires after 10 minutes")
    check(!sm.hasActiveCut, "FinderCut SM: expired cut transitions to idle")

    // 9. External Cmd+C invalidates pending cut
    sm.beginCut(baselineChangeCount: 200, skipHistory: true, now: t0)
    _ = sm.confirmCutCaptured(changeCount: 201, itemCount: 3, firstItemName: "A.png", skipHistory: true, now: t0)
    check(sm.activeCutLabel == "3 items", "FinderCut SM: formats multi-item label cleanly")
    let invalidated = sm.invalidateIfPasteboardChanged(currentChangeCount: 202)
    check(invalidated && !sm.hasActiveCut, "FinderCut SM: external clipboard copy invalidates pending cut")

    // 10. Escape & Cmd+C cancellation (including non-activating surface leak guard)
    sm.beginCut(baselineChangeCount: 300, skipHistory: false, now: t0)
    _ = sm.confirmCutCaptured(changeCount: 301, itemCount: 2, firstItemName: "X.txt", skipHistory: false, now: t0)
    check(
        FinderCutPolicy.shouldCancelOnEscape(isEnabled: true, cancelOnEscapeEnabled: true, isFinderFrontmost: true, isEditingText: false, isAnyPasteArcSurfaceVisible: false, hasActiveCut: sm.hasActiveCut),
        "FinderCut Policy: Escape cancels active cut in Finder"
    )
    check(
        !FinderCutPolicy.shouldCancelOnEscape(isEnabled: true, cancelOnEscapeEnabled: true, isFinderFrontmost: true, isEditingText: false, isAnyPasteArcSurfaceVisible: true, hasActiveCut: sm.hasActiveCut),
        "FinderCut Policy: Escape does NOT cancel active cut while Revolver/ShakeWheel/MenuBar is visible"
    )
    check(
        !FinderCutPolicy.shouldCancelOnCopy(isEnabled: true, isFinderFrontmost: true, isEditingText: false, isAnyPasteArcSurfaceVisible: true, hasActiveCut: sm.hasActiveCut),
        "FinderCut Policy: Cmd+C does NOT cancel active cut while a PasteArc surface is visible"
    )
    check(
        !FinderCutPolicy.selectableContainerRoles.contains("AXBrowser"),
        "FinderCut Policy: AXBrowser (Column View) excluded from empty-selection pre-check"
    )
    check(
        KeyCombo.defaultCombo(for: .inlineGhostPaste) != KeyCombo(keyCode: 9, modifiers: KeyCombo.optionFlag | KeyCombo.cmdFlag, keyLabel: "V"),
        "FinderCut Policy: Revolver default hotkey does not collide with Finder Move (⌥⌘V)"
    )
    sm.cancel()
    check(!sm.hasActiveCut, "FinderCut SM: cancel resets to idle")

    // 11. 6-position HUD layout geometry & 3 size presets
    let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let panelSize = CGSize(width: 260, height: 48)
    let tl = FinderCutHUDLayout.origin(in: frame, panelSize: panelSize, position: .topLeft)
    let tc = FinderCutHUDLayout.origin(in: frame, panelSize: panelSize, position: .topCenter)
    let tr = FinderCutHUDLayout.origin(in: frame, panelSize: panelSize, position: .topRight)
    let bl = FinderCutHUDLayout.origin(in: frame, panelSize: panelSize, position: .bottomLeft)
    let bc = FinderCutHUDLayout.origin(in: frame, panelSize: panelSize, position: .bottomCenter)
    let br = FinderCutHUDLayout.origin(in: frame, panelSize: panelSize, position: .bottomRight)
    check(tl.x < tc.x && tc.x < tr.x, "FinderCut HUDLayout: top row left < center < right")
    check(bl.x < bc.x && bc.x < br.x, "FinderCut HUDLayout: bottom row left < center < right")
    check(tl.y == tc.y && tc.y == tr.y && tl.y > bl.y, "FinderCut HUDLayout: top row sits above bottom row")
    check(FinderCutHUDPosition.allCases.count == 6 && FinderCutHUDSize.allCases.count == 3, "FinderCut HUD: 6 positions and 3 sizes registered")

    print("✅ Suite 13 (FinderCut Native Cmd+X -> Cmd+V Move State Machine, 6-Anchor HUD & 11 Edge-Case Guards): PASS")
}
