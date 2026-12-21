// swift-tools-version:5.6
import PackageDescription

let package = Package(
  name: "swift-markdown-ui",
  platforms: [.macOS(.v12), .iOS(.v15)],
  products: [
    .library(name: "MarkdownUI", targets: ["MarkdownUI"]),
  ],
  dependencies: [
    .package(path: "../swift-cmark"),
  ],
  targets: [
    .target(
      name: "MarkdownUI",
      dependencies: [
        .product(name: "cmark-gfm", package: "swift-cmark"),
        .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
      ]
    ),
  ]
)
