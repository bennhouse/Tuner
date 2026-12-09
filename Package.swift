// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Tuner",
    platforms: [.macOS(.v15)],
    targets: [
        // Real-time part (IOProc, filters, decimation, ring buffer) and the McLeod pitch method, in C:
        // no allocation, locks or ARC on the audio thread.
        .target(
            name: "TunerDSP",
            path: "Sources/TunerDSP",
            linkerSettings: [.linkedFramework("Accelerate"), .linkedFramework("CoreAudio")]
        ),
        .executableTarget(
            name: "Tuner",
            dependencies: ["TunerDSP"],
            path: "Sources/Tuner",
            linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AVFoundation")]
        )
    ],
    swiftLanguageModes: [.v5]
)
