// swift-tools-version: 6.2
import Foundation
import PackageDescription

// With Apple's Command Line Tools and no Xcode, Testing.framework is outside the default search path.
let developer = "/Library/Developer/CommandLineTools/Library/Developer"
let frameworks = developer + "/Frameworks"
let noXcode = !FileManager.default.fileExists(atPath: "/Applications/Xcode.app") && FileManager.default.fileExists(atPath: frameworks + "/Testing.framework")

let package = Package(
    name: "Hansom",
    platforms: [.macOS(.v14)],
    // Only its speech-to-text part. A small copy that install.sh fetches: its whole history is large.
    dependencies: [.package(path: ".build/FluidAudio", traits: [])],
    targets: [
        .executableTarget(name: "Hansom", dependencies: ["FluidAudio", "Sparkle"], path: "Sources/Hansom", swiftSettings: [.swiftLanguageMode(.v5)],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // It brings new versions.
        .binaryTarget(name: "Sparkle", url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-for-Swift-Package-Manager.zip",
                      checksum: "a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628"),
        .testTarget(
            name: "HansomTests", dependencies: ["Hansom"], path: "Tests",
            swiftSettings: [.swiftLanguageMode(.v5)] + (noXcode ? [.unsafeFlags(["-F", frameworks, "-Xfrontend", "-disable-cross-import-overlays"])] : []),
            linkerSettings: noXcode ? [.unsafeFlags(["-F", frameworks, "-Xlinker", "-rpath", "-Xlinker", frameworks,
                                                     "-Xlinker", "-rpath", "-Xlinker", developer + "/usr/lib"])] : []),
    ]
)
