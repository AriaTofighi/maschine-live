// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MaschineLive",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MK3LiveHost", targets: ["MK3LiveHost"])],
    dependencies: [.package(path: "vendor/MK3Kit")],
    targets: [
        .target(name: "ControlLink", path: "mac/ControlLink"),
        .target(name: "PerformanceMIDI", path: "mac/PerformanceMIDI"),
        .target(name: "PadKit", path: "mac/PadKit"),
        .executableTarget(name: "MK3LiveHost", dependencies: ["MK3Kit", "PadKit", "PerformanceMIDI", "ControlLink"], path: "mac/MK3LiveHost"),
        .testTarget(name: "HostTests", dependencies: ["MK3Kit", "PadKit", "PerformanceMIDI", "ControlLink"], path: "Tests/HostTests")
    ]
)
