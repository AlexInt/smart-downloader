// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SwiftDownloadCore",
    platforms: [
        .macOS(.v12),
        .iOS(.v15),
    ],
    products: [
        .library(name: "SwiftDownloadCore", targets: ["SwiftDownloadCore"]),
    ],
    targets: [
        .target(name: "SwiftDownloadCore"),
        .testTarget(name: "SwiftDownloadCoreTests", dependencies: ["SwiftDownloadCore"]),
    ]
)
