// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MitmTroll",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MitmTroll"),
        // Swift Testing, which unlike XCTest also comes with the Command Line Tools.
        .testTarget(name: "MitmTrollTests", dependencies: ["MitmTroll"]),
    ]
)
