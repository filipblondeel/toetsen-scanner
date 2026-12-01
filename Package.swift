// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Toetsen scanner",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ToetsenScanner",
            path: "Sources/ToetsenScanner",
            swiftSettings: [.unsafeFlags(["-Ounchecked"])]
        )
    ]
)
