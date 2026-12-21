import AppKit
import Foundation

/// RAII wrapper around `NSEvent` global and local monitors.
/// Automatically removes the underlying AppKit monitor on `invalidate()` or `deinit`,
/// preventing monitor leaks across async task cancellations and panel dismissals.
@MainActor
public final class ScopedEventMonitor {
    private final class TokenBox: @unchecked Sendable {
        var token: Any?
        init(_ token: Any?) {
            self.token = token
        }
    }

    private let box: TokenBox

    private init(token: Any?) {
        self.box = TokenBox(token)
    }

    deinit {
        let box = self.box
        if box.token != nil {
            if Thread.isMainThread {
                if let token = box.token {
                    box.token = nil
                    NSEvent.removeMonitor(token)
                }
            } else {
                DispatchQueue.main.async {
                    if let token = box.token {
                        box.token = nil
                        NSEvent.removeMonitor(token)
                    }
                }
            }
        }
    }

    public func invalidate() {
        if let token = box.token {
            box.token = nil
            NSEvent.removeMonitor(token)
        }
    }

    public static func global(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @MainActor (NSEvent) -> Void
    ) -> ScopedEventMonitor {
        let token = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated {
                handler(event)
            }
        }
        return ScopedEventMonitor(token: token)
    }

    public static func local(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> ScopedEventMonitor {
        let token = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            handler(event)
        }
        return ScopedEventMonitor(token: token)
    }
}

/// Unified dual (global + local) Escape-key (`keyCode == 53`) cancellation scope.
/// Ensures Escape cancels reliably whether PasteArc or an external app is frontmost,
/// and automatically removes both AppKit monitors on `invalidate()` or `deinit`.
@MainActor
public final class EscapeCancellationScope {
    public static let escapeKeyCode: UInt16 = 53

    private var globalMonitor: ScopedEventMonitor?
    private var localMonitor: ScopedEventMonitor?

    private init(globalMonitor: ScopedEventMonitor, localMonitor: ScopedEventMonitor) {
        self.globalMonitor = globalMonitor
        self.localMonitor = localMonitor
    }

    public static func install(
        when shouldHandle: @escaping @MainActor () -> Bool = { true },
        onEscape: @escaping @MainActor () -> Void
    ) -> EscapeCancellationScope {
        let global = ScopedEventMonitor.global(matching: .keyDown) { event in
            guard event.keyCode == Self.escapeKeyCode, shouldHandle() else { return }
            onEscape()
        }
        let local = ScopedEventMonitor.local(matching: .keyDown) { event in
            guard event.keyCode == Self.escapeKeyCode, shouldHandle() else { return event }
            onEscape()
            return nil
        }
        return EscapeCancellationScope(globalMonitor: global, localMonitor: local)
    }

    public func invalidate() {
        globalMonitor?.invalidate()
        globalMonitor = nil
        localMonitor?.invalidate()
        localMonitor = nil
    }
}
