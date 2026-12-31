import AppKit
@preconcurrency import CoreSpotlight
import ServiceManagement
import PlatformServices

@MainActor
final class PasteArcAppDelegate: NSObject, NSApplicationDelegate {
    var onPresentMainStage: (() -> Void)?
    var onApplyDockPolicy: (() -> Void)?
    var isMainStageVisible: (() -> Bool)?
    var isAuxiliaryWindowVisible: (() -> Bool)?
    var onRevealClipFromSpotlight: ((UUID) -> Void)?
    var onOpenDeepLink: ((PasteArcDeepLink) -> Void)?
    var onWillTerminate: (() -> Void)?

    private func isLaunchedAsLoginItem() -> Bool {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == AEEventID(kAEOpenApplication),
           let propData = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)),
           propData.enumCodeValue == DescType(keyAELaunchedAsLogInItem) {
            return true
        }
        // Belt-and-suspenders for macOS 15+ SMAppService login launches where kAEOpenApplication
        // may omit keyAELaunchedAsLogInItem immediately after reboot while launching in background.
        if SMAppService.mainApp.status == .enabled,
           ProcessInfo.processInfo.systemUptime < 120,
           !NSApplication.shared.isActive {
            return true
        }
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        for win in NSApp.windows where win.identifier?.rawValue.contains("SwiftUI_Settings") == true
            || win.className.contains("SettingsWindow") {
            win.orderOut(nil)
            win.close()
        }
        onApplyDockPolicy?()
        PasteArcShortcutsProvider.updateAppShortcutParameters()
        SparkleUpdaterController.shared.scheduleAutomaticCheckIfNeeded()
        if isLaunchedAsLoginItem() {
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.onPresentMainStage?()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isAuxiliaryWindowVisible?() == true {
            return false
        }
        onPresentMainStage?()
        return true
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        if userActivity.activityType == CSSearchableItemActionType,
           let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
           let clipID = SpotlightIndexManager.clipID(fromActivityIdentifier: identifier) {
            onRevealClipFromSpotlight?(clipID)
            return true
        }
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let link = PasteArcDeepLink.parse(url) {
                onOpenDeepLink?(link)
                break
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Deliberately do NOT auto-open Main Stage on incidental app activation
        // (e.g., closing Settings, Quick Look, or Share sheets). Main Stage opens
        // strictly on explicit user triggers (hotkey, Dock reopen, or Shortcuts/deep links).
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}
