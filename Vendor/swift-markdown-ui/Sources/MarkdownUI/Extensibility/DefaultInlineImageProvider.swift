import SwiftUI

/// Offline-safe default inline image provider (zero network image fetching).
public struct DefaultInlineImageProvider: InlineImageProvider {
  public func image(with url: URL, label: String) async throws -> Image {
    throw CancellationError()
  }
}

extension InlineImageProvider where Self == DefaultInlineImageProvider {
  /// The default offline-safe inline image provider.
  ///
  /// Use the `markdownInlineImageProvider(_:)` modifier to configure
  /// this image provider for a view hierarchy.
  public static var `default`: Self {
    .init()
  }
}
