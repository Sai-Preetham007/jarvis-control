// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JarvisControl",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Jarvis", targets: ["Jarvis"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Sai-Preetham007/jarvis-dictate.git", from: "1.3.0"),
    ],
    targets: [
        // Control's own pure logic (command-mode rule, follow-up window, settings keys).
        .target(name: "ControlLogic",
                dependencies: [.product(name: "JarvisCore", package: "jarvis-dictate")]),
        // sherpa-onnx C API (on-device speaker verification). Run `make voiceid` first.
        .systemLibrary(name: "CSherpaOnnx", path: "Sources/CSherpaOnnx"),
        // The menu-bar app: audio, speech, hotkey, typing, UI.
        .executableTarget(
            name: "Jarvis",
            dependencies: [.product(name: "JarvisCore", package: "jarvis-dictate"), "CSherpaOnnx"],
            linkerSettings: [
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .unsafeFlags([
                    "-L\(Context.packageDirectory)/vendor/sherpa/lib",
                    // Bundled app: dylibs live in Jarvis.app/Contents/Frameworks.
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
