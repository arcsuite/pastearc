// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "HighlightSwift",
  platforms: [.macOS(.v12), .iOS(.v15)],
  products: [
    .library(name: "HighlightSwift", targets: ["HighlightSwift"]),
  ],
  targets: [
    .target(
      name: "HighlightSwift",
      resources: [.copy("Resources")]
    ),
  ]
)
