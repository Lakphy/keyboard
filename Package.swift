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
        .target(name: "KeyboardDiagnostics"),
        .target(name: "KeyboardEnglish", dependencies: ["KeyboardCore"]),
        .target(name: "KeyboardPinyin", dependencies: ["KeyboardCore"], resources: [.copy("Resources/emoji.kbi")]),
        .target(name: "KeyboardPreferences"),
        .executableTarget(name: "keyboard", dependencies: ["KeyboardCore", "KeyboardEnglish", "KeyboardPinyin", "KeyboardPreferences", "KeyboardDiagnostics"]),
        .executableTarget(name: "KeyboardTool", dependencies: ["KeyboardCore", "KeyboardPinyin", "KeyboardDiagnostics"]),
        .testTarget(name: "KeyboardDiagnosticsTests", dependencies: ["KeyboardDiagnostics"]),
        .testTarget(name: "KeyboardAppTests", dependencies: ["keyboard", "KeyboardCore", "KeyboardEnglish", "KeyboardPinyin", "KeyboardDiagnostics"]),
        .testTarget(name: "KeyboardCoreTests", dependencies: ["KeyboardCore", "KeyboardPinyin"]),
        .testTarget(name: "KeyboardPreferencesTests", dependencies: ["KeyboardPreferences"])
    ]
)
