// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Taskbar",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "Taskbar", path: "Sources/Taskbar")]
)
