// swift-tools-version: 6.0
// Falaí: ditado local para macOS. `scripts/build-app.sh` monta o Falai.app.
import PackageDescription

let package = Package(
    name: "Falai",
    platforms: [.macOS(.v14)],
    targets: [
        .binaryTarget(
            name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5454/whisper-b5454-xcframework.zip",
            checksum: "e57f8c48933000acabc13bb913fbe82805d483a2deff692cc6738836bd92393b"
        ),
        .target(
            name: "FalaiCore",
            dependencies: ["whisper"],
            path: "Sources/FalaiCore"
        ),
        .executableTarget(
            name: "Falai",
            dependencies: ["FalaiCore"],
            path: "Sources/Falai"
        ),
        .executableTarget(
            name: "falai-ouvir",
            dependencies: ["FalaiCore"],
            path: "Sources/falai-ouvir"
        ),
        .testTarget(
            name: "FalaiCoreTests",
            dependencies: ["FalaiCore"],
            path: "Tests/FalaiCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
