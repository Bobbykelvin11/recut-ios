// swift-tools-version:5.9
// Lets CI run the edit-model / timing / export unit tests with `swift test` on macOS.
// The iOS app itself is built by XcodeGen + xcodebuild (Shared/Core is compiled straight into it).
import PackageDescription

let package = Package(
    name: "ReCutCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    targets: [
        .target(name: "ReCutCore", path: "Shared/Core"),
        .testTarget(name: "ReCutCoreTests", dependencies: ["ReCutCore"], path: "Tests/ReCutCoreTests"),
    ]
)
