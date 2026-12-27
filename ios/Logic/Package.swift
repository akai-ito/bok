// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "ParallaxLogic",
  platforms: [.iOS(.v18), .macOS(.v14)],
  products: [.library(name: "ParallaxLogic", targets: ["ParallaxLogic"])],
  targets: [
    .target(name: "ParallaxLogic"),
    .testTarget(name: "ParallaxLogicTests", dependencies: ["ParallaxLogic"]),
  ]
)
