// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NightKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NightKit", targets: ["NightKit"])],
    targets: [
        .target(name: "NightKit"),
        .testTarget(name: "NightKitTests", dependencies: ["NightKit"]),
    ]
)
