// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DriveAPI",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DriveAPI", targets: ["DriveAPI"]),
        .library(name: "DriveFileProvider", targets: ["DriveFileProvider"]),
    ],
    targets: [
        .target(name: "DriveAPI"),
        .target(name: "DriveFileProvider", dependencies: ["DriveAPI"]),
        .testTarget(name: "DriveFileProviderTests", dependencies: ["DriveFileProvider"]),
        .testTarget(name: "DriveAPITests", dependencies: ["DriveAPI"], resources: [.copy("Fixtures")]),
    ]
)
