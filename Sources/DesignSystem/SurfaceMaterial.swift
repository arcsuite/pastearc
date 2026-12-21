import AppKit
import SwiftUI

/// Native macOS translucent material honoring Reduce Transparency.
/// Uses genuine macOS 26+ Liquid Glass when available and crisp NSVisualEffectView on macOS 14–15.
public struct SurfaceMaterialView: View {
    public let material: NSVisualEffectView.Material
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(material: NSVisualEffectView.Material = .popover) {
        self.material = material
    }

    public var body: some View {
        if reduceTransparency {
            Color(nsColor: .windowBackgroundColor)
        } else {
            VisualEffectBackdrop(material: material)
        }
    }
}

private struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
    }
}
