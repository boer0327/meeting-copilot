// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeetingCopilot",
    platforms: [.macOS("26.0")],
    targets: [
        .target(
            name: "MeetingCopilotCore",
            path: "Sources/MeetingCopilot",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MeetingCopilot",
            dependencies: ["MeetingCopilotCore"],
            path: "Sources/MeetingCopilotApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MeetingCopilotTests",
            dependencies: ["MeetingCopilotCore"],
            path: "Tests/MeetingCopilotTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
