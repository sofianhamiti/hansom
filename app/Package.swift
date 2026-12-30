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
        .executableTarget(name: "Hansom", dependencies: ["FluidAudio"], path: "Sources/Hansom", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "HansomTests", dependencies: ["Hansom"], path: "Tests",
            swiftSettings: [.swiftLanguageMode(.v5)] + (noXcode ? [.unsafeFlags(["-F", frameworks, "-Xfrontend", "-disable-cross-import-overlays"])] : []),
            linkerSettings: noXcode ? [.unsafeFlags(["-F", frameworks, "-Xlinker", "-rpath", "-Xlinker", frameworks,
                                                     "-Xlinker", "-rpath", "-Xlinker", developer + "/usr/lib"])] : []),
    ]
)
