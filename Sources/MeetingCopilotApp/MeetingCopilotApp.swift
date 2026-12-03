import MeetingCopilotCore
import SwiftUI

@main
struct MeetingCopilotApp: App {
    @State private var settings: AppSettings
    @State private var session: MeetingSession

    init() {
        let settings = AppSettings()
        _settings = State(initialValue: settings)
        _session = State(initialValue: MeetingSession(settings: settings))
    }

    var body: some Scene {
        Window("Meeting Copilot", id: "main") {
            ContentView(session: session, settings: settings)
        }
        .windowLevel(settings.alwaysOnTop ? .floating : .normal)
        .commands {
            CommandGroup(after: .pasteboard) {
                Button("Copy Transcript") { session.copyTranscript() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(session.segments.isEmpty)
                Button("Clear Transcript") { session.clear() }
                    .disabled(session.isRunning || session.segments.isEmpty)
            }
            CommandGroup(before: .sidebar) {
                Button("Bigger Text") { settings.adjustTextSize(by: 2) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(settings.textSize >= AppSettings.textSizes.upperBound)
                Button("Smaller Text") { settings.adjustTextSize(by: -2) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(settings.textSize <= AppSettings.textSizes.lowerBound)
                Button("Default Text Size") { settings.textSize = AppSettings.defaultTextSize }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
        }

        Settings {
            SettingsView(settings: settings)
        }
    }
}
