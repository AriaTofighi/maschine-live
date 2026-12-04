// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MK3Kit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MK3Kit", targets: ["MK3Kit"]),
        .executable(name: "MK3KitDemo", targets: ["MK3KitDemo"]),
    ],
    targets: [
        .target(
            name: "MK3Kit",
            path: "Sources/MK3Kit"
        ),
        .executableTarget(
            name: "MK3KitDemo",
            dependencies: ["MK3Kit"],
            path: "Sources/MK3KitDemo"
        ),
        .testTarget(
            name: "MK3KitTests",
            dependencies: ["MK3Kit"],
            path: "Tests/MK3KitTests"
        ),
    ]
)
