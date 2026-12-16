// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VocabularyExportTests",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ExportCore"),
        .testTarget(name: "VocabularyExportTests", dependencies: ["ExportCore"]),
    ]
)
