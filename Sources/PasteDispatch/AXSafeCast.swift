import Foundation
#if DIRECT_DISTRIBUTION
import ApplicationServices
import CoreGraphics

/// Type-safe CoreFoundation/Accessibility casting helpers that verify `CFGetTypeID` before bridging,
/// eliminating all `as! AXUIElement` and `as! AXValue` force casts across `PasteDispatch`.
enum AXSafeCast {
    static func element(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    static func value(_ ref: CFTypeRef?) -> AXValue? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXValue.self)
    }

    static func point(_ ref: CFTypeRef?) -> CGPoint? {
        guard let axVal = value(ref) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(axVal, .cgPoint, &point) ? point : nil
    }

    static func size(_ ref: CFTypeRef?) -> CGSize? {
        guard let axVal = value(ref) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axVal, .cgSize, &size) ? size : nil
    }

    static func rect(_ ref: CFTypeRef?) -> CGRect? {
        guard let axVal = value(ref) else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(axVal, .cgRect, &rect) ? rect : nil
    }

    static func range(_ ref: CFTypeRef?) -> CFRange? {
        guard let axVal = value(ref) else { return nil }
        var range = CFRange(location: 0, length: 0)
        return AXValueGetValue(axVal, .cfRange, &range) ? range : nil
    }
}
#endif
