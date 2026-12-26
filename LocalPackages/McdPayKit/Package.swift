// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "McdPayKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "McdPayKit", targets: ["McdPayKit"]),
    ],
    targets: [
        .target(name: "McdPayKit"),
        .testTarget(name: "McdPayKitTests", dependencies: ["McdPayKit"]),
    ]
)
