// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MemoryMoni",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MemoryMoni",
            path: "Sources/MemoryMoni"
        )
    ]
)
