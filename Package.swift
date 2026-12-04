// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JarvisControl",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "JarvisControl", targets: ["JarvisControlApp"]),
    ],
    dependencies: [
        // The dictation engine (listening, speech, wake word, voice ID, hotkey, typing, overlay).
        .package(url: "https://github.com/Sai-Preetham007/jarvis-dictate.git", from: "1.4.0"),
    ],
    targets: [
        // Control's own pure logic (command-mode rule, follow-up window, settings keys).
        .target(name: "ControlLogic",
                dependencies: [.product(name: "JarvisCore", package: "jarvis-dictate")]),
        // The Jarvis Control menu-bar app: the engine plus voice commands, screen clicks and videos.
        .executableTarget(
            name: "JarvisControlApp",
            dependencies: [.product(name: "JarvisDictation", package: "jarvis-dictate"), "ControlLogic"],
            linkerSettings: [
                // SwiftPM has no rpath setting, so this one flag stays (allowed in a root package).
                .unsafeFlags([
                    // Bundled app: the voice-ID dylibs live in Jarvis Control.app/Contents/Frameworks.
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ]),
            ]
        ),
        // Unit checks for ControlLogic as a plain executable, so they run with just
        // the Command Line Tools: no Xcode or test-framework macros needed.
        .executableTarget(name: "JarvisControlChecks",
                          dependencies: ["ControlLogic", .product(name: "JarvisCore", package: "jarvis-dictate")]),
    ],
    swiftLanguageModes: [.v5]
)
