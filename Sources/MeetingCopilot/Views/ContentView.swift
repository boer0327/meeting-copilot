import AppKit
import Speech
import SwiftUI

extension EnvironmentValues {
    /// Point size for the transcript and copilot text (Settings › Text size, ⌘+ / ⌘−).
    @Entry var textSize: CGFloat = 18
}

public struct ContentView: View {
    @Bindable var session: MeetingSession
    @Bindable var settings: AppSettings
    @State private var spokenLocales: [Locale] = []

    public init(session: MeetingSession, settings: AppSettings) {
        self.session = session
        self.settings = settings
    }

    public var body: some View {
        VStack(spacing: 0) {
            controls
            if let error = session.errorMessage {
                ErrorBanner(message: error) { session.errorMessage = nil }
            }
            Divider()
            HSplitView {
                TranscriptView(session: session)
                    .frame(minWidth: 360, idealWidth: 560)
                CopilotView(session: session)
                    .frame(minWidth: 300, idealWidth: 380)
            }
            .environment(\.textSize, settings.textSize)
        }
        .frame(minWidth: 760, minHeight: 480)
        .task { await loadLocales() }
        .syncScreenShareHiding(settings.hideDuringScreenShare)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button {
                Task { session.isRunning ? await session.stop() : await session.start() }
            } label: {
                Label(session.isRunning ? "Stop" : "Start", systemImage: session.isRunning ? "stop.fill" : "record.circle")
                    .frame(minWidth: 64)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(session.isRunning ? .red : .accentColor)
            .disabled(session.isStarting)
            .keyboardShortcut("r", modifiers: [.command])

            Picker("Listen to", selection: $settings.meetingAppBundleID) {
                Text("All system audio").tag("")
                Divider()
                ForEach(MeetingApp.installed) { app in Text(app.name).tag(app.bundleID) }
            }
            .frame(maxWidth: 220)
            .disabled(session.isRunning)

            Picker("Spoken", selection: $settings.spokenLocaleID) {
                if spokenLocales.isEmpty { Text(Locale(identifier: settings.spokenLocaleID).displayName).tag(settings.spokenLocaleID) }
                ForEach(spokenLocales, id: \.self) { locale in
                    Text(locale.displayName).tag(locale.identifier(.bcp47))
                }
            }
            .frame(maxWidth: 240)
            .disabled(session.isRunning)

            if settings.micEnabled {
                Picker("You speak", selection: $settings.mySpokenLocaleID) {
                    Text("Same as Spoken").tag("")
                    ForEach(spokenLocales, id: \.self) { locale in
                        Text(locale.displayName).tag(locale.identifier(.bcp47))
                    }
                }
                .frame(maxWidth: 200)
                .disabled(session.isRunning)
                .help("The language you speak into the microphone, if it differs from the meeting")
            }

            Picker("My language", selection: $settings.readerLanguageCode) {
                ForEach(ReaderLanguage.all) { language in Text(language.name).tag(language.code) }
            }
            .frame(maxWidth: 230)

            Toggle("Translate", isOn: $settings.translateEnabled)
            Toggle("Mic", isOn: $settings.micEnabled).disabled(session.isRunning)

            ControlGroup {
                Button { settings.adjustTextSize(by: -2) } label: { Image(systemName: "textformat.size.smaller") }
                    .help("Smaller text (⌘−)")
                    .disabled(settings.textSize <= AppSettings.textSizes.lowerBound)
                Button { settings.adjustTextSize(by: 2) } label: { Image(systemName: "textformat.size.larger") }
                    .help("Bigger text (⌘+)")
                    .disabled(settings.textSize >= AppSettings.textSizes.upperBound)
            }
            .fixedSize()

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 10) {
                    LevelBar(label: "Them", level: session.themLevel)
                    LevelBar(label: "Me", level: session.meLevel)
                }
                Text(session.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func loadLocales() async {
        let locales = await SpeechTranscriber.supportedLocales
        spokenLocales = locales.sorted { $0.displayName < $1.displayName }
        // Snap the saved choice to an identifier the picker actually lists.
        let current = Locale(identifier: settings.spokenLocaleID)
        if !locales.contains(where: { $0.identifier(.bcp47) == settings.spokenLocaleID }),
           let match = await SpeechTranscriber.supportedLocale(equivalentTo: current) {
            settings.spokenLocaleID = match.identifier(.bcp47)
        }
        // Same for the user's own spoken language, when it is set explicitly.
        if !settings.mySpokenLocaleID.isEmpty,
           !locales.contains(where: { $0.identifier(.bcp47) == settings.mySpokenLocaleID }),
           let match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: settings.mySpokenLocaleID)) {
            settings.mySpokenLocaleID = match.identifier(.bcp47)
        }
    }
}

private struct LevelBar: View {
    var label: String
    var level: Float

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(level > 0.85 ? .orange : .green)
                        .frame(width: geo.size.width * CGFloat(level))
                }
            }
            .frame(width: 54, height: 6)
        }
    }
}

private struct ErrorBanner: View {
    var message: String
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout).textSelection(.enabled)
            Spacer()
            Button("Dismiss", action: dismiss).buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.12))
    }
}

// MARK: - Transcript

struct TranscriptView: View {
    var session: MeetingSession
    @Environment(\.textSize) private var textSize
    @State private var userScrolledUp = false

    private struct ScrollMetrics: Equatable {
        var topY: CGFloat
        var contentHeight: CGFloat
        var distanceFromBottom: CGFloat
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: textSize * 0.8) {
                            if session.segments.isEmpty && session.volatileThem.isEmpty && session.volatileMe.isEmpty {
                                EmptyTranscript(isRunning: session.isRunning)
                            }
                            if let restoredAt = session.restoredAt, !session.isRunning {
                                Text("Restored from your last meeting (\(restoredAt, format: .dateTime.month().day().hour().minute())) — press Start for a new meeting.")
                                    .font(.system(size: max(11, textSize * 0.65)))
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(session.segments) { segment in
                                SegmentRow(segment: segment) { session.retryTranslation(segment.id) }
                            }
                            if !session.volatileThem.isEmpty {
                                VolatileRow(speaker: .them, text: session.volatileThem, translation: session.interimThemTranslation)
                            }
                            if !session.volatileMe.isEmpty {
                                VolatileRow(speaker: .me, text: session.volatileMe)
                            }
                        }
                        .font(.system(size: textSize))
                        .padding(16)
                        Color.clear.frame(height: 1).id("bottom")
                    }
                }
                .onChange(of: session.segments.count) { scrollToBottomIfPinned(proxy) }
                .onChange(of: session.volatileThem) { scrollToBottomIfPinned(proxy) }
                .onChange(of: session.interimThemTranslation) { scrollToBottomIfPinned(proxy) }
                .onChange(of: session.volatileMe) { scrollToBottomIfPinned(proxy) }
                .onChange(of: session.segments.last?.translation) { scrollToBottomIfPinned(proxy) }
                .onChange(of: textSize) { scrollToBottomIfPinned(proxy) }
                .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
                    ScrollMetrics(
                        topY: geo.visibleRect.minY,
                        contentHeight: geo.contentSize.height,
                        distanceFromBottom: max(0, geo.contentSize.height - geo.visibleRect.maxY)
                    )
                } action: { old, new in
                    if new.distanceFromBottom <= 24 {
                        userScrolledUp = false
                    } else {
                        // Only treat this as a manual scroll-up if the viewport moved upward or
                        // drifted away from the bottom without new content pushing height down.
                        let userMovedUp = new.topY < old.topY - 2
                        let scrolledWithoutGrowth = abs(new.contentHeight - old.contentHeight) < 0.5
                            && new.distanceFromBottom > old.distanceFromBottom + 2
                        if userMovedUp || scrolledWithoutGrowth {
                            userScrolledUp = true
                        }
                    }
                    if !userScrolledUp && new.distanceFromBottom > 1 {
                        scrollToBottomIfPinned(proxy)
                    }
                }

                if userScrolledUp {
                    Button {
                        userScrolledUp = false
                        proxy.scrollTo("bottom", anchor: .bottom)
                    } label: {
                        Label("Jump to latest", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(12)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func scrollToBottomIfPinned(_ proxy: ScrollViewProxy) {
        guard !userScrolledUp else { return }
        Task { @MainActor in
            guard !userScrolledUp else { return }
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }
}

private struct EmptyTranscript: View {
    var isRunning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(isRunning ? "Listening…" : "Join your call, then press Start (⌘R).")
                .fontWeight(.semibold)
            Text("Everything the meeting app plays is transcribed as “Them”; your microphone as “Me”. "
                 + "Speech recognition runs on this Mac. Each finished sentence is translated by your AI provider, "
                 + "and the copilot on the right suggests what to say.")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 40)
    }
}

/// Width of the speaker/time column, scaled with the text.
private func speakerColumnWidth(_ textSize: CGFloat) -> CGFloat { max(58, textSize * 3.6) }

private struct SpeakerTag: View {
    var speaker: Speaker
    @Environment(\.textSize) private var textSize

    var body: some View {
        Text(speaker.label)
            .font(.system(size: max(10, textSize * 0.7), weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(speaker == .me ? Color.blue.opacity(0.18) : Color.purple.opacity(0.18), in: Capsule())
            .foregroundStyle(speaker == .me ? .blue : .purple)
    }
}

private struct SegmentRow: View {
    var segment: Segment
    var onRetry: () -> Void
    @Environment(\.textSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                SpeakerTag(speaker: segment.speaker)
                Text(segment.time, format: .dateTime.hour().minute().second())
                    .font(.system(size: max(9, textSize * 0.6))).foregroundStyle(.tertiary)
            }
            .frame(width: speakerColumnWidth(textSize), alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(segment.text).textSelection(.enabled)
                switch segment.translationState {
                case .none:
                    EmptyView()
                case .pending where segment.translation.isEmpty:
                    ProgressView().controlSize(.mini)
                case .failed:
                    HStack(spacing: 6) {
                        Text("Translation failed").foregroundStyle(.red)
                        Button("Retry", action: onRetry)
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                default:
                    Text(segment.translation)
                        .foregroundStyle(Color.accentColor)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private struct VolatileRow: View {
    var speaker: Speaker
    var text: String
    /// Best-effort live translation of an in-progress "Them" utterance, shown under the original.
    var translation: String = ""
    @Environment(\.textSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            SpeakerTag(speaker: speaker).frame(width: speakerColumnWidth(textSize), alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).foregroundStyle(.secondary).italic()
                if !translation.isEmpty {
                    Text(translation).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Copilot

struct CopilotView: View {
    var session: MeetingSession
    @Environment(\.textSize) private var textSize
    @State private var draft = ""
    @State private var showingContext = false
    @State private var copied = false
    @State private var copiedSummary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("AI copilot", systemImage: "sparkles").font(.headline)
                Text(session.settings.providerSummary)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button {
                    showingContext.toggle()
                } label: {
                    Label(contextButtonTitle, systemImage: session.context.hasContext ? "doc.text.fill" : "doc.text")
                        .labelStyle(.titleAndIcon)
                }
                .controlSize(.small)
                .tint(session.context.hasContext ? .accentColor : nil)
                .help("Company background, meeting topic, and PDF/text documents")
                .popover(isPresented: $showingContext, arrowEdge: .bottom) {
                    ContextPopover(session: session, context: session.context)
                }
                if session.assistantBusy { ProgressView().controlSize(.small) }
                Button {
                    session.refreshAssistant()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh now (⌘⇧R)")
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(session.assistantBusy || session.segments.isEmpty)
                if session.summaryBusy { ProgressView().controlSize(.small) }
                Button {
                    session.summarizeMeeting()
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                .help("Summarize the meeting with decisions and action items")
                .disabled(session.summaryBusy || session.segments.isEmpty)
            }
            .padding(12)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: textSize * 0.8) {
                    if !session.postMeetingSummary.isEmpty {
                        HStack {
                            Label("Meeting summary", systemImage: "doc.text.magnifyingglass")
                                .font(.subheadline).fontWeight(.semibold)
                            Spacer()
                            Button(action: copySummary) {
                                Image(systemName: copiedSummary ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("Copy the summary")
                        }
                        RichText(session.postMeetingSummary)
                        Divider()
                    }
                    if session.assistantText.isEmpty {
                        Text("Suggestions appear here a few seconds after people start talking, and refresh as the conversation moves on.")
                            .foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Label("Live suggestions", systemImage: "bubble.left.and.bubble.right")
                                .font(.subheadline).fontWeight(.semibold)
                            Spacer()
                            if !session.assistantSections.suggestedReply.isEmpty {
                                Button(action: copySuggestedReply) {
                                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .help("Copy the suggested reply")
                            }
                        }
                        if !liveText.isEmpty {
                            RichText(liveText)
                        }
                        if !session.assistantSections.suggestedReply.isEmpty {
                            RichText("**Suggested reply:** \(session.assistantSections.suggestedReply)")
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                        HStack(spacing: 6) {
                            ForEach(ReplyIntent.allCases) { intent in
                                Button(intent.title) {
                                    session.ask(intent.instruction, title: intent.title)
                                }
                                .controlSize(.small)
                                .disabled(session.answerBusy)
                                .help("Draft a reply with this stance")
                            }
                            Spacer()
                        }
                        if !session.assistantSections.notes.isEmpty {
                            Divider()
                            Label("Meeting notes", systemImage: "note.text")
                                .font(.subheadline).fontWeight(.semibold)
                            RichText(session.assistantSections.notes)
                        }
                        if let updated = session.assistantUpdated {
                            Text("Updated \(updated, format: .dateTime.hour().minute().second())")
                                .font(.system(size: max(9, textSize * 0.6))).foregroundStyle(.tertiary)
                        }
                    }
                    ForEach(session.qaHistory) { exchange in
                        Divider()
                        Text("You asked: \(exchange.question)").fontWeight(.semibold)
                        if exchange.answer.isEmpty && session.answerBusy && exchange.id == session.qaHistory.last?.id {
                            ProgressView().controlSize(.small)
                        } else {
                            RichText(exchange.answer)
                        }
                    }
                }
                .font(.system(size: textSize))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }

            Divider()
            HStack {
                TextField("Ask the copilot privately…", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                Button("Ask", action: send).disabled(draft.isEmpty || session.answerBusy)
            }
            .padding(12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var contextButtonTitle: String {
        let count = session.context.activeDocumentCount
        if count > 0 { return "Context (\(count))" }
        return session.context.hasContext ? "Context •" : "Context"
    }

    private func send() {
        session.ask(draft)
        draft = ""
    }

    /// The live part of the copilot output (Now / Ask); falls back to the full text only when
    /// none of the structured labels matched (e.g. plain prose or refusal).
    private var liveText: String {
        let sections = session.assistantSections
        if sections.live.isEmpty && sections.suggestedReply.isEmpty && sections.notes.isEmpty {
            return session.assistantText
        }
        return sections.live
    }

    private func copySuggestedReply() {
        let reply = session.assistantSections.suggestedReply
        guard !reply.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reply, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func copySummary() {
        guard !session.postMeetingSummary.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.postMeetingSummary, forType: .string)
        copiedSummary = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiedSummary = false
        }
    }
}

/// Renders Claude's **bold** labels and line breaks.
private struct RichText: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        let attributed = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        Text(attributed).textSelection(.enabled).lineSpacing(3)
    }
}

extension View {
    /// Keeps this view's window (and other app windows) hidden during screen sharing.
    func syncScreenShareHiding(_ hidden: Bool) -> some View {
        background(WindowSharingAccessor(hidden: hidden))
            .onChange(of: hidden) {
                for window in NSApp.windows {
                    window.sharingType = hidden ? .none : .readOnly
                }
            }
    }
}

private struct WindowSharingAccessor: NSViewRepresentable {
    var hidden: Bool

    func makeNSView(context: Context) -> SharingNSView {
        let view = SharingNSView()
        view.hiddenFromSharing = hidden
        return view
    }

    func updateNSView(_ view: SharingNSView, context: Context) {
        view.hiddenFromSharing = hidden
        view.apply()
    }

    final class SharingNSView: NSView {
        var hiddenFromSharing = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            window?.sharingType = hiddenFromSharing ? .none : .readOnly
        }
    }
}
