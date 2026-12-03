// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeetingCopilot",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "MeetingCopilot",
            path: "Sources/MeetingCopilot",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
