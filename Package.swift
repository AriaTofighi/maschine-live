// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MaschineLive",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MK3LiveHost", targets: ["MK3LiveHost"])],
    dependencies: [.package(path: "vendor/MK3Kit")],
    targets: [
        .target(name: "ControlLink", dependencies: ["PadKit", "PanelKit"], path: "mac/ControlLink"),
        .target(name: "PerformanceMIDI", path: "mac/PerformanceMIDI"),
        .target(name: "PadKit", path: "mac/PadKit"),
        .target(name: "PanelKit", dependencies: ["MK3Kit", "PadKit"], path: "mac/PanelKit", resources: [.copy("Resources/WaitingForLive.gif")]),
        .target(name: "PigmentsKit", path: "mac/PigmentsKit", exclude: ["Resources"]),
        .executableTarget(name: "MK3LiveHost", dependencies: ["MK3Kit", "PanelKit", "PadKit", "PerformanceMIDI", "ControlLink", "PigmentsKit"], path: "mac/MK3LiveHost"),
        .testTarget(name: "HostTests", dependencies: ["MK3LiveHost", "MK3Kit", "PanelKit", "PadKit", "PerformanceMIDI", "ControlLink", "PigmentsKit"], path: "Tests/HostTests"),
        .testTarget(name: "PigmentsKitTests", dependencies: ["PigmentsKit"], path: "Tests/PigmentsKitTests", exclude: ["Fixtures"])
    ]
)
