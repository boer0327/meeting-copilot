import SwiftUI

public struct SettingsView: View {
    @Bindable var settings: AppSettings

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public var body: some View {
        Form {
            Section("AI provider") {
                Picker("Provider", selection: $settings.provider) {
                    ForEach(AIProvider.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)

                switch settings.provider {
                case .anthropic: AnthropicSettings(settings: settings)
                case .openAICompatible: OpenAICompatibleSettings(settings: settings)
                }
            }

            Section("Translation") {
                Picker("Translate", selection: $settings.translateScope) {
                    ForEach(TranslateScope.allCases) { Text($0.name).tag($0) }
                }
                VStack(alignment: .leading) {
                    Text("Glossary (one term per line, format: source = target)")
                    TextEditor(text: $settings.glossary)
                        .font(.body)
                        .frame(minHeight: 60)
                    Text("e.g. “Q1 launch = Q1 发布”. Keeps terminology consistent across translations.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Copilot") {
                Toggle("Refresh suggestions automatically", isOn: $settings.assistantAuto)
                Stepper(value: $settings.assistantInterval, in: 10...120, step: 5) {
                    Text("At most every \(Int(settings.assistantInterval)) seconds")
                }
                .disabled(!settings.assistantAuto)
                VStack(alignment: .leading) {
                    Text("About this meeting and my role")
                    TextEditor(text: $settings.meetingNotes)
                        .font(.body)
                        .frame(minHeight: 70)
                    Text("e.g. “Weekly sync with the London sales team. I'm the product manager; I want agreement on the Q1 launch date.”")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Window") {
                LabeledContent("Text size") {
                    HStack {
                        Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary)
                        Slider(value: $settings.textSize, in: AppSettings.textSizes, step: 1)
                            .frame(width: 200)
                        Image(systemName: "textformat.size.larger").foregroundStyle(.secondary)
                        Text("\(Int(settings.textSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Text("Transcript, translations and copilot. Also View › Bigger Text (⌘+) and Smaller Text (⌘−).")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Keep window above other apps", isOn: $settings.alwaysOnTop)
                Toggle("Hide window during screen sharing", isOn: $settings.hideDuringScreenShare)
            }

            Section("Session") {
                Toggle("Save transcript to disk after meetings", isOn: $settings.persistSession)
                Text("Keeps the last meeting's transcript, Q&A and copilot notes in a local file so they can be restored after restarting the app. Nothing is uploaded; Clear Transcript deletes the saved copy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .syncScreenShareHiding(settings.hideDuringScreenShare)
    }
}

/// A key field that saves on Return or with the button, so half-typed keys aren't stored.
private struct KeyField: View {
    var title: String
    var placeholder: String
    @Binding var key: String
    var note: String
    @State private var draft = ""

    var body: some View {
        SecureField(title, text: $draft, prompt: Text(placeholder))
            .onSubmit(save)
            .onAppear { draft = key }
            .onChange(of: key) { draft = key }
        HStack {
            Button("Save key", action: save).disabled(draft == key)
            Text(key.isEmpty ? "No key saved" : "Key saved in your Keychain")
                .font(.caption).foregroundStyle(.secondary)
        }
        Text(note).font(.caption).foregroundStyle(.secondary)
    }

    private func save() {
        key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = key
    }
}

private struct AnthropicSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        KeyField(
            title: "API key", placeholder: "sk-ant-…", key: $settings.anthropicKey,
            note: "Get a key at console.anthropic.com. It's stored only in your login Keychain.")
        Picker("Translation model", selection: $settings.translationModel) {
            ForEach(ClaudeModel.all) { Text($0.name).tag($0.id) }
        }
        Picker("Copilot model", selection: $settings.assistantModel) {
            ForEach(ClaudeModel.all) { Text($0.name).tag($0.id) }
        }
        Text("Translation is the latency-sensitive part: Haiku shows translations soonest, Opus is the most accurate.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

private struct OpenAICompatibleSettings: View {
    @Bindable var settings: AppSettings
    @State private var models: [String] = []
    @State private var loading = false
    @State private var loadError: String?

    var body: some View {
        Picker("Preset", selection: presetBinding) {
            ForEach(OpenAIPreset.all) { Text($0.name).tag($0.baseURL) }
            Divider()
            Text("Custom").tag("")
        }
        TextField("Base URL", text: $settings.openAIBaseURL, prompt: Text("https://…/v1"))
            .autocorrectionDisabled()
        KeyField(
            title: "API key", placeholder: "sk-…", key: $settings.openAIKey,
            note: "Any server that speaks the OpenAI Chat Completions format. Each server's key is kept separately "
                + "in your login Keychain. Local servers like Ollama need no key.")

        HStack {
            Button(loading ? "Loading…" : "Load models from server") { Task { await loadModels() } }
                .disabled(loading)
            if !models.isEmpty {
                Text("\(models.count) models").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let loadError {
            Text(loadError).font(.caption).foregroundStyle(.red)
        }
        ModelField(title: "Translation model", model: $settings.openAITranslationModel, models: models,
                   placeholder: "e.g. gpt-4o-mini, deepseek-chat, qwen-plus")
        ModelField(title: "Copilot model", model: $settings.openAIAssistantModel, models: models,
                   placeholder: "empty = same as translation")
        Text("Pick a fast model for translation. The copilot can use a stronger, slower one.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private var presetBinding: Binding<String> {
        Binding(
            get: { OpenAIPreset.all.contains { $0.baseURL == settings.openAIBaseURL } ? settings.openAIBaseURL : "" },
            set: { url in
                guard !url.isEmpty else { return }
                settings.openAIBaseURL = url
                models = []
                loadError = nil
            })
    }

    private func loadModels() async {
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            models = try await OpenAICompatibleClient.listModels(
                baseURL: settings.openAIBaseURL, apiKey: settings.openAIKey)
            if models.isEmpty { loadError = "The server listed no models. Type the model name instead." }
        } catch {
            models = []
            loadError = error.localizedDescription
        }
    }
}

/// A free-text model name with a menu of the models the server listed.
private struct ModelField: View {
    var title: String
    @Binding var model: String
    var models: [String]
    var placeholder: String

    var body: some View {
        HStack {
            TextField(title, text: $model, prompt: Text(placeholder))
                .autocorrectionDisabled()
            if !models.isEmpty {
                Menu {
                    ForEach(models, id: \.self) { id in Button(id) { model = id } }
                } label: {
                    Image(systemName: "list.bullet")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Choose from the server's models")
            }
        }
    }
}
