// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "keyboard",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "keyboard", targets: ["keyboard"]),
        .executable(name: "keyboard-tool", targets: ["KeyboardTool"])
    ],
    targets: [
        .target(name: "KeyboardCore"),
        .target(name: "KeyboardEnglish", dependencies: ["KeyboardCore"]),
        .target(name: "KeyboardPinyin", dependencies: ["KeyboardCore"]),
        .target(name: "KeyboardPreferences"),
        .executableTarget(name: "keyboard", dependencies: ["KeyboardCore", "KeyboardEnglish", "KeyboardPinyin", "KeyboardPreferences"]),
        .executableTarget(name: "KeyboardTool", dependencies: ["KeyboardCore", "KeyboardPinyin"]),
        .testTarget(name: "KeyboardAppTests", dependencies: ["keyboard", "KeyboardCore", "KeyboardEnglish", "KeyboardPinyin"]),
        .testTarget(name: "KeyboardCoreTests", dependencies: ["KeyboardCore", "KeyboardPinyin"]),
        .testTarget(name: "KeyboardPreferencesTests", dependencies: ["KeyboardPreferences"])
    ]
)
