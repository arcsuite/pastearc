import Foundation
import CoreModels
import PrivacyShield

/// Suite 21: Burn Copy (One-Time Copy & Paste) State Machine, Zero-Leakage Suppression,
/// Layout-Independent Paste Policy, Timeout/Sleep Wipe & Shortcut Non-Collision.
@MainActor
func runBurnCopySuite(check: (Bool, String) -> Void) {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // 1. State Machine Lifecycle & Empty-Selection Abort
    var sm = BurnCopySessionStateMachine()
    check(sm.phase == .idle && !sm.isArmed && !sm.isBurning, "BurnCopy SM: starts idle")

    sm.beginCapture(baselineChangeCount: 100, now: t0)
    check(sm.isAwaitingCapture, "BurnCopy SM: enters awaitingCapture")
    check(sm.shouldSuppressHistoryCapture(changeCount: 101), "BurnCopy SM: suppresses imminent raw capture baseline+1")
    check(sm.shouldSuppressHistoryCapture(changeCount: 102), "BurnCopy SM: suppresses imminent marker addTypes baseline+2")
    sm.finishAwaitingWithoutCapture()
    check(sm.phase == .idle, "BurnCopy SM: empty selection aborts cleanly to idle")

    // 2. Armed Capture, Dual-Count Zero-Leakage Suppression Ring & Single-Paste Burn
    sm.beginCapture(baselineChangeCount: 200, now: t0)
    let armed = sm.confirmCaptured(rawCapturedChangeCount: 201, finalTaggedChangeCount: 202, timeoutSeconds: 45, now: t0)
    check(armed && sm.isArmed && sm.activeChangeCount == 202, "BurnCopy SM: confirms capture and tracks post-marker changeCount 202")
    check(sm.shouldSuppressHistoryCapture(changeCount: 201), "BurnCopy SM: suppresses raw captured changeCount 201")
    check(sm.shouldSuppressHistoryCapture(changeCount: 202), "BurnCopy SM: suppresses post-addTypes changeCount 202")
    check(!sm.shouldSuppressHistoryCapture(changeCount: 203), "BurnCopy SM: does not suppress unrelated future changeCount 203")

    // Rapid back-to-back Burn Copy keeps prior changeCounts in suppression ring
    sm.beginCapture(baselineChangeCount: 202, now: t0.addingTimeInterval(2))
    _ = sm.confirmCaptured(rawCapturedChangeCount: 203, finalTaggedChangeCount: 204, timeoutSeconds: 30, now: t0.addingTimeInterval(2))
    check(sm.shouldSuppressHistoryCapture(changeCount: 201) && sm.shouldSuppressHistoryCapture(changeCount: 202), "BurnCopy SM: suppression ring retains prior Burn Copy counts")
    check(sm.shouldSuppressHistoryCapture(changeCount: 203) && sm.shouldSuppressHistoryCapture(changeCount: 204), "BurnCopy SM: suppression ring tracks newest Burn Copy counts")

    // Paste consumes once; second ⌘V cannot double-trigger
    check(sm.beginBurnOnPaste(currentChangeCount: 204), "BurnCopy SM: first ⌘V transitions armed -> burning")
    check(sm.isBurning && !sm.isArmed, "BurnCopy SM: burning state prevents re-entry")
    check(!sm.beginBurnOnPaste(currentChangeCount: 204), "BurnCopy SM: second ⌘V does not re-trigger")
    check(sm.finishBurn(currentChangeCount: 204), "BurnCopy SM: finishBurn authorizes clearContents when changeCount still matches")
    check(sm.phase == .idle, "BurnCopy SM: returns to idle after finishBurn")

    // 3. Newer Clipboard Copy Protection (Never Wipe Newer User Content!)
    sm.beginCapture(baselineChangeCount: 300, now: t0)
    _ = sm.confirmCaptured(rawCapturedChangeCount: 301, finalTaggedChangeCount: 302, timeoutSeconds: 45, now: t0)
    check(sm.invalidateIfPasteboardChanged(currentChangeCount: 303), "BurnCopy SM: external ⌘C invalidates armed session without wiping")
    check(sm.phase == .idle, "BurnCopy SM: invalidated session transitions to idle")

    // Even if user copies something new during the ~200ms post-⌘V settle window, finishBurn MUST NOT wipe it
    sm.beginCapture(baselineChangeCount: 310, now: t0)
    _ = sm.confirmCaptured(rawCapturedChangeCount: 311, finalTaggedChangeCount: 312, timeoutSeconds: 45, now: t0)
    check(sm.beginBurnOnPaste(currentChangeCount: 312), "BurnCopy SM: enters burning on ⌘V")
    check(!sm.finishBurn(currentChangeCount: 313), "BurnCopy SM: refuses to wipe clipboard if changeCount advanced during settle window")
    check(sm.phase == .idle, "BurnCopy SM: resets cleanly to idle after aborted wipe")

    // 4. Backup Timeout (30/45/60s) & Sleep/Lock/Quit Immediate Wipe
    check(BurnCopyPolicy.clampTimeoutSeconds(30) == 30 && BurnCopyPolicy.clampTimeoutSeconds(45) == 45 && BurnCopyPolicy.clampTimeoutSeconds(60) == 60, "BurnCopy Policy: preserves valid 30/45/60s timeouts")
    check(BurnCopyPolicy.clampTimeoutSeconds(10) == 30 && BurnCopyPolicy.clampTimeoutSeconds(120) == 60, "BurnCopy Policy: clamps out-of-range timeouts to nearest supported preset")

    sm.beginCapture(baselineChangeCount: 400, now: t0)
    _ = sm.confirmCaptured(rawCapturedChangeCount: 401, finalTaggedChangeCount: 402, timeoutSeconds: 30, now: t0)
    check(!sm.invalidateIfExpired(now: t0.addingTimeInterval(29)), "BurnCopy SM: still armed at 29s of 30s timeout")
    check(abs(sm.remainingSeconds(now: t0.addingTimeInterval(15)) - 15.0) < 0.01, "BurnCopy SM: reports accurate remaining seconds")
    check(sm.invalidateIfExpired(now: t0.addingTimeInterval(31)), "BurnCopy SM: expires cleanly after 30s timeout")
    check(sm.phase == .idle, "BurnCopy SM: expired session transitions to idle")

    sm.beginCapture(baselineChangeCount: 410, now: t0)
    _ = sm.confirmCaptured(rawCapturedChangeCount: 411, finalTaggedChangeCount: 412, timeoutSeconds: 45, now: t0)
    check(sm.burnImmediately(currentChangeCount: 412), "BurnCopy SM: Sleep/Lock/Quit immediate burn clears matching clipboard")
    check(sm.phase == .idle, "BurnCopy SM: immediate burn resets to idle")

    // 5. PrivacyShield Zero-Leak Verification for Burn Copy Markers
    let shield = DefaultPrivacyShield()
    let burnMarkerSet = Set(BurnCopyPolicy.transientPasteboardTypes)
    check(
        shield.shouldIgnoreBeforeReading(pasteboardTypes: burnMarkerSet, sourceBundleID: "com.apple.Notes") != nil,
        "BurnCopy PrivacyShield: TransientType/ConcealedType markers are rejected at Stage 1 Zero-Read"
    )

    // 6. Layout-Independent Paste Key Policy, Surface Guard & Shortcut Non-Collision
    check(
        BurnCopyPolicy.isPasteKeyEvent(keyCode: BurnCopyPolicy.keyCodeV, hasCommand: true, hasControl: false, hasOption: false, hasShift: false),
        "BurnCopy Policy: recognizes physical keyCode 9 + ⌘V (English & Persian keyboards)"
    )
    check(
        BurnCopyPolicy.isPasteKeyEvent(keyCode: BurnCopyPolicy.keyCodeV, hasCommand: true, hasControl: false, hasOption: true, hasShift: true),
        "BurnCopy Policy: recognizes ⌥⇧⌘V (Paste and Match Style)"
    )
    check(
        !BurnCopyPolicy.isPasteKeyEvent(keyCode: BurnCopyPolicy.keyCodeV, hasCommand: true, hasControl: true, hasOption: true, hasShift: false),
        "BurnCopy Policy: ignores ⌃⌥⌘V (Copy Latest Plain Text)"
    )
    check(
        !BurnCopyPolicy.isPasteKeyEvent(keyCode: BurnCopyPolicy.keyCodeV, hasCommand: true, hasControl: true, hasOption: false, hasShift: true),
        "BurnCopy Policy: ignores ⌃⇧⌘V (Paste Sequence)"
    )
    check(
        !BurnCopyPolicy.isPasteKeyEvent(keyCode: BurnCopyPolicy.keyCodeV, hasCommand: true, hasControl: false, hasOption: true, hasShift: false),
        "BurnCopy Policy: ignores ⌥⌘V (Finder Move)"
    )
    check(
        !BurnCopyPolicy.shouldCancelOnEscape(isArmed: true, isAnyPasteArcSurfaceVisible: true),
        "BurnCopy Policy: Escape does not burn while another PasteArc surface is open"
    )
    check(
        BurnCopyPolicy.pasteSettleDelayMs(forBundleID: "com.apple.Notes") < BurnCopyPolicy.pasteSettleDelayMs(forBundleID: "com.microsoft.VSCode"),
        "BurnCopy Policy: Electron/VS Code gets longer paste settle window than native Notes"
    )

    let defaultShortcuts = ShortcutConfiguration()
    let burnCombo = defaultShortcuts.bindings[.burnCopy]
    check(burnCombo == KeyCombo(keyCode: 8, modifiers: KeyCombo.controlFlag | KeyCombo.optionFlag | KeyCombo.cmdFlag, keyLabel: "C"), "BurnCopy Shortcut: default binding is ⌃⌥⌘C")
    check(ShortcutAction.burnCopy.carbonSignatureID == 10, "BurnCopy Shortcut: carbonSignatureID is unique (10)")
    if let burnCombo {
        check(defaultShortcuts.conflictingAction(for: burnCombo, excluding: .burnCopy) == nil, "BurnCopy Shortcut: zero conflict with all existing global hotkeys")
    }

    print("✅ Suite 21 (Burn Copy — One-Time Paste State Machine, Zero-Leakage Suppression, Layout-Independent Policy & Shortcut Non-Collision): PASS")
}
