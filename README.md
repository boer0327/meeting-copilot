# Meeting Copilot

A native macOS app that listens to your Zoom / Teams / Slack / Meet call, transcribes it live **on your Mac**, translates every sentence with Claude, and keeps an AI copilot panel up to date with what's being discussed, what you could say next, questions to ask, and notes.

No bot joins the call, and audio never leaves the Mac. Only the transcribed text is sent to the Claude API.

## How it works

| Piece | Native API |
|---|---|
| **Them** (the call's audio) | Core Audio process tap (`CATapDescription` + private aggregate device) on the meeting app's processes, or on all system audio |
| **Me** (your voice) | `AVAudioEngine` microphone input |
| Speech to text | `SpeechAnalyzer` + `SpeechTranscriber` (on-device, macOS 26+), with live in-progress text |
| Translation | Claude Messages API, streamed, one call per finished sentence with the previous sentences as context |
| Copilot | Claude Messages API, refreshed every ~20 s when something new was said (prompt-cached transcript), or ask it privately |

The audio-capture code is adapted from [Carbon](https://github.com/AlexDemzz/carbon) (MIT).

## Requirements

- macOS 26 or later, Apple silicon
- Xcode 26+ command-line tools
- An Anthropic API key ([console.anthropic.com](https://console.anthropic.com))

## Build and run

```bash
scripts/build_app.sh --run
```

This builds `build/Meeting Copilot.app`, signs it with your Apple Development identity if you have one (so macOS remembers the permissions between rebuilds), and opens it.

## First run

1. Open **Settings (⌘,)** and paste your Anthropic API key. It's saved in your login Keychain.
2. In the toolbar, pick:
   - **Listen to:** your meeting app, or *All system audio*
   - **Spoken:** the language people speak in the meeting
   - **You speak:** the language you speak into the mic, if it differs from the meeting (e.g. you speak Chinese in an English call). Copilot reply suggestions are then written in your language.
   - **My language:** the language you read (defaults to Chinese (Simplified))
3. Press **Start (⌘R)**. macOS asks for:
   - **Microphone** access, for your own voice
   - **System Audio Recording** access, for the call's audio. If no prompt appears and the *Them* meter stays flat, enable it in System Settings › Privacy & Security › Screen & System Audio Recording › *System Audio Recording Only*.
4. The first time you use a language, its on-device speech model downloads (status shows the progress).

Tips:
- **Use headphones.** Without them the mic also hears the call. The app drops "Me" lines that repeat what "Them" just said, but headphones are cleaner.
- **Make the text bigger.** Use the A/A buttons in the toolbar, View › Bigger Text (⌘+) / Smaller Text (⌘−) / Default Text Size (⌘0), or Settings › Text size (12–40 pt).
- **Keep it visible.** Settings › *Keep window above other apps* keeps the window on top of the meeting.
- **Give the copilot context.** Settings › *About this meeting and my role* makes its suggestions much better.
- **Copy the transcript.** Edit › Copy Transcript (⇧⌘C) copies the transcript, translations, and notes as Markdown.

## AI providers

Pick one in **Settings › AI provider**:

- **Claude (Anthropic)**: the native Messages API.
  - Defaults to Claude Opus 5.5 for both translation and the copilot.
  - If translations feel slow, switch Translation to Claude Haiku 5.5, the fastest and cheapest.
  - The transcript is prompt-cached between copilot refreshes.
  - Opus and Sonnet requests opt into server-side refusal fallbacks (`fallbacks: "default"`).
- **OpenAI-compatible**: any server that speaks the OpenAI Chat Completions format.
  - Presets: OpenAI, DeepSeek, Google Gemini, Alibaba Qwen, OpenRouter, Groq, Mistral, Together AI, and Ollama or LM Studio running on your Mac. You can also type any custom base URL.
  - Enter the server's key. Each server's key is stored separately in the Keychain, so switching back and forth keeps them.
  - Press **Load models from server** and pick a translation model and a copilot model, or type their names.
  - Use a fast model for translation; the copilot can use a stronger, slower one.
