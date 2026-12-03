import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Popover launched from the Copilot header to manage company background, meeting topics, and PDF/text docs.
struct ContextPopover: View {
    var session: MeetingSession
    @Bindable var context: ContextStore

    @State private var newPackName = ""
    @State private var addingPack = false
    @State private var importError: String?
    @State private var isDropTargeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                Divider()
                packPicker
                companySection
                topicSection
                documentsSection
                distillSection
                footer
            }
            .padding(16)
        }
        .frame(width: 460, height: 580)
    }

    private var header: some View {
        HStack {
            Label("Meeting Context", systemImage: "doc.text.magnifyingglass")
                .font(.headline)
            Spacer()
            if context.estimatedPromptTokens > 0 {
                Text("~\(context.estimatedPromptTokens) tokens")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var packPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Topic pack", selection: $context.selectedPackID) {
                    ForEach(context.packs) { pack in
                        Text(pack.name).tag(pack.id)
                    }
                }
                Button {
                    addingPack.toggle()
                    newPackName = ""
                } label: {
                    Image(systemName: "plus")
                }
                .help("New meeting topic pack")

                Button(role: .destructive) {
                    context.deleteSelectedPack()
                } label: {
                    Image(systemName: "trash")
                }
                .help(context.packs.count > 1 ? "Delete this topic pack" : "Clear this topic pack")
            }

            if addingPack {
                HStack {
                    TextField("New topic name (e.g. Q1 Enterprise Pitch)", text: $newPackName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(createPack)
                    Button("Add", action: createPack)
                    Button("Cancel") { addingPack = false }
                }
            }
        }
    }

    private var companySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Company background (shared across all meetings)")
                .font(.subheadline.weight(.medium))
            TextEditor(text: $context.companyBackground)
                .font(.body)
                .frame(height: 68)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text("Company overview, core products, pricing rules, or differentiators.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var topicSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Current meeting topic & agenda")
                .font(.subheadline.weight(.medium))
            TextEditor(text: packBinding(\.topic))
                .font(.body)
                .frame(height: 68)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text("Topic, attendees, goals, or decisions you want out of this call.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var documentsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Reference documents (PDF, Markdown, TXT)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("Add Files…", action: pickFiles)
            }

            if let importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 6) {
                if context.activePack.documents.isEmpty {
                    Text("Drop PDF, .md, or .txt files here, or click Add Files…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 54)
                } else {
                    ForEach(context.activePack.documents) { doc in
                        documentRow(doc)
                    }
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.1) : Color.secondary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: context.activePack.documents.isEmpty ? [4] : []))
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
        }
    }

    private func documentRow(_ doc: ContextDocument) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { doc.isEnabled },
                set: { _ in context.toggleDocument(doc.id) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            Image(systemName: doc.pageCount != nil ? "doc.richtext" : "doc.text")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(doc.fileName)
                    .font(.callout)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let pages = doc.pageCount {
                        Text("\(pages) pages")
                    }
                    Text("~\(doc.estimatedTokens) tok")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                context.removeDocument(doc.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove document")
        }
    }

    private var distillSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    session.distillContext()
                } label: {
                    if session.distillBusy {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Distilling…")
                        }
                    } else {
                        Label("Distill Brief & Glossary", systemImage: "wand.and.stars")
                    }
                }
                .disabled(session.distillBusy || !context.hasContext)
                .help("Summarize enabled docs into a compact brief and add key terms to the translation glossary")

                Spacer()

                if !context.activePack.distilledBrief.isEmpty {
                    Toggle("Use brief", isOn: packBinding(\.useDistilledBrief))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            if !context.activePack.distilledBrief.isEmpty {
                TextEditor(text: packBinding(\.distilledBrief))
                    .font(.callout)
                    .frame(height: 96)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                Text("Distilled brief (editable). Toggle “Use brief” to send this instead of raw documents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        Text("Extracted text stays on this Mac and is prompt-cached across copilot refreshes. Long raw docs are capped at ~\(ContextStore.maxDocumentCharacters / 1000)k characters unless distilled.")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    // MARK: Actions

    private func packBinding<T>(_ keyPath: WritableKeyPath<ContextPack, T>) -> Binding<T> {
        Binding(
            get: { context.activePack[keyPath: keyPath] },
            set: { context.activePack[keyPath: keyPath] = $0 }
        )
    }

    private func createPack() {
        context.addPack(named: newPackName)
        newPackName = ""
        addingPack = false
    }

    private func pickFiles() {
        importError = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ContextStore.supportedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose PDF, Markdown, or text files for meeting context"
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        importError = nil
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL? = if let data = item as? Data {
                    URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    item as? URL
                }
                guard let url else { return }
                Task { @MainActor in
                    importURLs([url])
                }
            }
        }
        return handled
    }

    private func importURLs(_ urls: [URL]) {
        do {
            try context.importFiles(from: urls)
        } catch {
            importError = error.localizedDescription
        }
    }
}
