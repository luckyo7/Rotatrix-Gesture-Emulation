// swift-tools-version:5.9
import PackageDescription

// Swift 5 language mode (default for this tools-version) keeps strict-concurrency
// checking relaxed, which is what we want for a small event-loop daemon that shares
// mutable state across URLSession completion handlers serialized onto one queue.
let package = Package(
    name: "rotatrix-gestures",
    platforms: [.macOS(.v12)],
    targets: [
        .executableTarget(
            name: "rotatrix-gestures",
            path: "Sources/rotatrix-gestures"
        )
    ]
)
