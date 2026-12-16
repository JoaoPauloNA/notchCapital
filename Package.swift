// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "notchCapital",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "notchCapital", path: "Sources/notchCapital"),
        .testTarget(name: "notchCapitalTests", dependencies: ["notchCapital"], path: "Tests/notchCapitalTests")
    ]
)
