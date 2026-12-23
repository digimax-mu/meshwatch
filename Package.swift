// swift-tools-version: 6.0
import PackageDescription

// MeshWatch: a menu bar app that watches a home router and its mesh nodes, and reports dropouts, speed and traffic.
let package = Package(
    name: "MeshWatch",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/UWC-Innovation-Hub/update-kit.git", from: "0.5.0"),
    ],
    targets: [
        // Reading tool output, finding dropouts, history and the report's sums. No windows, no network.
        .target(name: "MeshCore"),
        .executableTarget(name: "MeshWatch", dependencies: ["MeshCore", .product(name: "UpdateKit", package: "update-kit")]),
        // The Command Line Tools ship no XCTest, so the checks are a program that exits non-zero on a failure.
        .executableTarget(name: "meshcheck", dependencies: ["MeshCore"], path: "Checks"),
    ],
    swiftLanguageModes: [.v5]
)
