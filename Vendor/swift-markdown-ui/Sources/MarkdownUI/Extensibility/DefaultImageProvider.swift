import SwiftUI

/// Offline-safe default image provider (zero network image fetching).
public struct DefaultImageProvider: ImageProvider {
  public func makeImage(url: URL?) -> some View {
    Color.clear
      .frame(width: 0, height: 0)
  }
}

extension ImageProvider where Self == DefaultImageProvider {
  /// The default offline-safe image provider.
  ///
  /// Use the `markdownImageProvider(_:)` modifier to configure this image provider for a view hierarchy.
  public static var `default`: Self {
    .init()
  }
}
