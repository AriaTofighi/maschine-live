// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MaschineLive",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MK3LiveHost", targets: ["MK3LiveHost"])],
    dependencies: [.package(path: "vendor/MK3Kit")],
    targets: [
        .target(name: "MK3Paths", path: "mac/MK3Paths"),
        .target(name: "ControlLink", dependencies: ["PadKit", "PanelKit"], path: "mac/ControlLink"),
        .target(name: "PerformanceMIDI", path: "mac/PerformanceMIDI"),
        .target(name: "PadKit", path: "mac/PadKit"),
        .target(name: "PanelKit", dependencies: ["MK3Kit", "PadKit"], path: "mac/PanelKit", resources: [.copy("Resources/WaitingForLive.gif")]),
        .target(name: "PigmentsKit", dependencies: ["MK3Paths"], path: "mac/PigmentsKit", exclude: ["Resources"]),
        .target(name: "NativeSynthKit", dependencies: ["MK3Paths"], path: "mac/NativeSynthKit", resources: [.copy("Resources/layouts.json")]),
        .executableTarget(name: "MK3LiveHost", dependencies: ["MK3Paths", "MK3Kit", "PanelKit", "PadKit", "PerformanceMIDI", "ControlLink", "PigmentsKit", "NativeSynthKit"], path: "mac/MK3LiveHost"),
        .testTarget(name: "HostTests", dependencies: ["MK3LiveHost", "MK3Kit", "PanelKit", "PadKit", "PerformanceMIDI", "ControlLink", "PigmentsKit", "NativeSynthKit"], path: "Tests/HostTests"),
        .testTarget(name: "NativeSynthKitTests", dependencies: ["NativeSynthKit"], path: "Tests/NativeSynthKitTests", resources: [.copy("live-params.json")]),
        .testTarget(name: "PigmentsKitTests", dependencies: ["PigmentsKit"], path: "Tests/PigmentsKitTests", exclude: ["Fixtures"])
    ]
)
