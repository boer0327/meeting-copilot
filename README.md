# Meeting Copilot

A native macOS app for live meeting transcription, real-time translation, and an AI conversation copilot — built with SwiftUI, Core Audio process taps, and Apple's on-device `SpeechAnalyzer`.

No bot joins your call, and **audio never leaves your Mac**. Only transcribed text is sent to the LLM provider you configure (cloud API or a local model via Ollama / LM Studio).

---

## Features

### Live Capture & On-Device Transcription
- **Dual-stream audio:** Captures call audio (**Them**) via Core Audio process taps (Zoom, Microsoft Teams, Slack, Google Chrome, Safari, Microsoft Edge, FaceTime, Webex, Discord, or all system audio) and your microphone (**Me**) via `AVAudioEngine`.
- **100% local speech recognition:** Uses macOS 26+ `SpeechAnalyzer` and `SpeechTranscriber` with live volatile text and automatic echo suppression when using speakers instead of headphones.
- **Bilingual meetings:** Configure **Spoken** (the meeting's language) and **You speak** independently (e.g., others speak English while you speak Chinese); copilot reply suggestions adapt to the language you actually speak.

### Real-Time Translation
- **Chinese-first defaults:** Defaults to Simplified Chinese (`zh-Hans`) with 21 supported reader languages.
- **Live + finalized translation:** Streams translations for every finished phrase (throttled to 3 concurrent requests) and shows debounced interim translations during long in-progress utterances.
- **Domain consistency:** Uses your **Glossary** (`source = target`), meeting background notes, company/topic context, and the last 6 translated utterances for consistent terminology.
- **Flexible scope & recovery:** Translate **Them and Me** or **Them only**, with one-click **Retry** on failed segments.

### AI Conversation Copilot
- **Turn-based & periodic refresh:** Automatically refreshes ~1.8s after "Them" finishes speaking, with a configurable periodic fallback (10–120s) or manual refresh (`⇧⌘R`).
- **Split panel layout:** Separates **Live suggestions** (`Now`, a highlighted `Suggested reply` with one-click copy, and `Ask`) from cumulative **Meeting notes**.
- **One-tap reply intents:** Draft targeted responses immediately with **Agree**, **Push back**, **Ask to clarify**, or **Buy time**.
- **Multi-turn private Q&A:** Ask follow-up questions privately during the call with full conversation history.
- **Document context packs:** Open **Context** in the Copilot header to set shared **Company background**, switch between **Meeting topic packs**, drag-and-drop `.pdf` (`PDFKit`), `.md`, or `.txt` reference documents, and run one-click **Distill Brief & Glossary** (which also enriches your translation glossary).
- **Long-meeting & post-meeting support:** Automatically folds older transcript blocks past 50 into a rolling summary (keeping the 20 most recent blocks verbatim), and generates an on-demand **Meeting summary** (Summary, Decisions, Action items, Open questions).

### Privacy, Persistence & Export
- **Hidden from screen sharing:** Window sharing type defaults to `.none` (`Settings › Window › Hide window during screen sharing`) so your translations, notes, and API settings stay invisible on Zoom/Teams/Meet screen shares.
- **Local session persistence:** Automatically saves the active meeting to `~/Library/Application Support/MeetingCopilot/last-meeting.json` and restores it on launch (**Clear Transcript** deletes the saved file).
- **Markdown export:** Copy the full transcript, translations, copilot notes, meeting summary, and private Q&A (`⇧⌘C`).

---

## How It Works

| Component | Implementation |
|---|---|
| **Call audio ("Them")** | Core Audio process tap (`CATapDescription` + private aggregate device) |
| **Microphone ("Me")** | `AVAudioEngine` input tap |
| **Speech to text** | `SpeechAnalyzer` + `SpeechTranscriber` (on-device, macOS 26+) |
| **Translation** | Streaming LLM calls per utterance (throttled) + debounced interim translation |
| **Copilot & Q&A** | Turn-based + periodic streaming LLM calls with prompt-cached system context & transcript prefix |
| **Document parsing** | On-device text extraction via `PDFKit` (`.pdf`) and UTF-8 (`.md`, `.txt`) |

---

## Requirements

- **macOS 26.0+** on **Apple silicon**
- **Xcode 26+** / Swift 6 command-line tools
- An API key for **Anthropic** or an **OpenAI-compatible** provider — **or** a local server (**Ollama** / **LM Studio**) with no key required

---

## Build & Run

### Option 1: Download from Releases

Download the latest `Meeting-Copilot-<version>-arm64.dmg` from the [GitHub Releases](../../releases) page and drag **Meeting Copilot.app** to **Applications**.

*(If a release is ad-hoc signed and macOS flags it on first launch from the internet, run `xattr -cr "/Applications/Meeting Copilot.app"` once.)*

### Option 2: Build from Source

```bash
scripts/build_app.sh --run
```

To package a `.dmg` installer locally (`dist/Meeting-Copilot-<version>-arm64.dmg`):

```bash
scripts/build_dmg.sh
```

This builds a release `arm64` binary, packages `build/Meeting Copilot.app`, signs it with your local `Apple Development` / `Developer ID` identity if available and non-revoked (falling back to ad-hoc signing otherwise), and opens the app.

> **Note:** Ad-hoc signed builds may re-prompt for Microphone and System Audio Recording permissions after rebuilds. Sign with a valid `Apple Development` certificate (or pass `SIGN_IDENTITY="..." scripts/build_app.sh`) so macOS preserves permissions across builds.

---

## First Run

1. Open **Settings (`⌘,`)** and configure your **AI provider** (API keys are stored in your macOS login Keychain, isolated per host for OpenAI-compatible servers).
2. In the toolbar, choose:
   - **Listen to:** your meeting app or *All system audio*
   - **Spoken:** the language spoken in the meeting
   - **You speak:** your microphone language (leave *Same as Spoken* unless bilingual)
   - **My language:** your reading language (defaults to *Chinese (Simplified)*)
3. Press **Start (`⌘R`)** and grant **Microphone** and **System Audio Recording** permissions when prompted.
   - If the *Them* meter stays flat, verify **System Settings › Privacy & Security › Screen & System Audio Recording › System Audio Recording Only**.
4. *(Optional)* Click **Context** in the Copilot header to add company background, a meeting topic, or PDF/Markdown reference documents.

---

## AI Providers

Configure in **Settings (`⌘,`) › AI provider**:

- **Claude (Anthropic)**
  - Uses the native Messages API (`ClaudeClient`).
  - Defaults to `claude-haiku-5-5` for low-latency translation and `claude-opus-5-5` for the copilot.
  - Ephemerally prompt-caches the system context (documents + instructions) and append-only transcript prefix.
  - Opts Opus/Sonnet requests into server-side refusal fallbacks (`fallbacks: "default"`).
- **OpenAI-compatible**
  - Built-in presets: **OpenAI**, **DeepSeek**, **Google Gemini**, **Alibaba Qwen** (International & China), **OpenRouter**, **Groq**, **Mistral**, **Together AI**, **Ollama**, and **LM Studio**, plus any custom Base URL.
  - Click **Load models from server** to populate available model IDs, or enter model names manually.
  - Automatically adapts `max_tokens` vs `max_completion_tokens` for reasoning models (`o1`, `o3`, `o4`, `gpt-5`).
  - Tip: Pair a fast, non-thinking model for **Translation** with a stronger model for **Copilot**.

---

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘R` | Start / Stop meeting capture |
| `⇧⌘R` | Refresh Copilot suggestions now |
| `⇧⌘C` | Copy transcript, translations, summary & Q&A as Markdown |
| `⌘,` | Open Settings |
| `⌘+` / `⌘−` / `⌘0` | Increase / decrease / reset text size (12–40 pt) |

---

## Testing

Run the offline unit test suite (uses `URLProtocol` and mock LLM clients — no API key required):

```bash
swift test
```

### Opt-in Live LLM Integration Test

To run `LocalLLMIntegrationTests` against a live local or remote OpenAI-compatible server:

1. Copy `.env.test.example` to `.env.test` (gitignored):
   ```env
   MEETING_TEST_BASE_URL=http://localhost:11434/v1
   MEETING_TEST_MODEL=inkling-2-mini
   MEETING_TEST_API_KEY=
   ```
2. Run:
   ```bash
   swift test --filter LocalLLMIntegrationTests
   ```

---

## Project Structure

```text
├── Package.swift
├── Resources/Info.plist
├── .github/
│   ├── release.yml               # Release notes categories
│   └── workflows/release.yml     # Tag-triggered macOS DMG build & GitHub Release
├── scripts/
│   ├── build_app.sh              # Builds & signs Meeting Copilot.app
│   └── build_dmg.sh              # Packages drag-to-Applications .dmg + .sha256
├── Sources/
│   ├── MeetingCopilotApp/        # @main SwiftUI App entry point
│   └── MeetingCopilot/           # MeetingCopilotCore library
│       ├── AI/                   # LLMClient, ClaudeClient, OpenAICompatibleClient, Prompts
│       ├── Audio/                # Core Audio process tap, MicrophoneSource, AudioProcesses
│       ├── Model/                # AppSettings, MeetingSession, MeetingContext, SessionStore, Models
│       ├── Speech/               # On-device SpeechAnalyzer / SpeechTranscriber wrapper
│       └── Views/                # ContentView, ContextPopover, SettingsView
└── Tests/MeetingCopilotTests/    # Unit & opt-in integration tests
```

## Acknowledgments

- Core Audio process tap capture in `Sources/MeetingCopilot/Audio/` is adapted from [Carbon](https://github.com/AlexDemzz/carbon) (MIT).
