// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "PaperangKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "PaperangKit", targets: ["PaperangKit"]),
    ],
    targets: [
        .target(name: "PaperangKit"),
        .testTarget(name: "PaperangKitTests", dependencies: ["PaperangKit"]),
    ],
    swiftLanguageModes: [.v6]
)
