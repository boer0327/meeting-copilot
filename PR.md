# PR: Translation quality, screen-share hiding, and reliability fixes

## Summary

This PR addresses the high-impact quick-win gaps identified in the project review:

- Faster, more consistent translations (default model, glossary, prior-translation context)
- Screen-share hiding for the window
- Meeting context documents & topic packs (PDF/Markdown/TXT) in the Copilot header, with one-click brief & glossary distillation and system prompt caching
- Reliability fixes: task cancellation, flush ordering, auto-scroll pause, retry on failed translations
- OpenAI-compatible client fixes (`max_tokens`, API-key validation)

## Changes

### Translation quality & speed

- **Default translation model** changed from `claude-opus-5-5` to `claude-haiku-5-5` (sentence-by-sentence live translation is latency-sensitive).
- **Translation prompts** now include:
  - Meeting background (`meetingNotes`) — previously only passed to the copilot, not the translator.
  - A new **glossary** field (one term per line, `source = target`), passed to `translationSystem`.
  - The last 6 earlier segments' **original text + translation** (previously only original text), so terminology stays consistent across sentences.
- **Translate scope** option (`Them only` / `Them and Me`), in Settings › Translation. When `Them only` is selected, "Me" segments are not translated.
- **Retry button** on failed translation segments (`retryTranslation`).

### Meeting context from documents

- Added `ContextStore`, `ContextPack`, and `ContextDocument` in `Model/MeetingContext.swift` (persisted to `~/Library/Application Support/MeetingCopilot/context.json`).
- Supports shared **Company background**, switchable **Meeting topic packs**, and attaching **PDF** (via `PDFKit`), **Markdown**, and **TXT** files via file picker or drag-and-drop.
- Added a **Context** popover button in the Copilot panel header (`Views/ContextPopover.swift`), with token estimate and per-document enable/disable toggles.
- Added one-click **Distill Brief & Glossary**, which summarizes enabled documents into an editable brief and merges extracted `source = target` terminology into the translation glossary.
- Added `cacheSystem` in `LLMRequest` / `ClaudeClient` so static context documents and system instructions are prompt-cached alongside the transcript prefix.

### Screen-share hiding

- New `hideDuringScreenShare` setting (default on). Both the main window and Settings window set `sharingType = .none` via `syncScreenShareHiding` so transcripts, translations, notes, and keys stay invisible during Zoom/Teams/Meet screen sharing.

### Reliability

- `stop()` flushes the final transcription buffers before stopping the event/meter loops (with a 2s timeout) and triggers a final copilot update if new speech arrived.
- `clear()` cancels all in-flight tasks (translations, copilot refresh, private Q&A); `stop()` cancels active copilot/Q&A tasks while letting flushed translations complete.
- Task cancellations (`CancellationError` / `URLError.cancelled`) no longer surface as error banners or mark segments as failed.
- `LiveTranscriber` no longer swallows errors silently: it emits a new `.error` event, surfaced as an error banner in the UI.
- `OpenAICompatibleClient` now sends `max_tokens` (or `max_completion_tokens` for reasoning models such as `o1`, `o3`, `o4`, and `gpt-5`).
- `setupProblem` validates the OpenAI-compatible base URL first, then checks for a missing API key on **cloud** endpoints (localhost and private LAN IPs are exempt).
- Refusal text is provider-neutral ("The provider declined…") instead of hardcoded "Claude declined…".

### UI

- Transcript auto-scroll now **pauses when the user scrolls up** and resumes when they reach the bottom (`contentSize.height - visibleRect.maxY <= 40` via `onScrollGeometryChange`).
- Settings gains a dedicated **Translation** section (Translate scope picker and Glossary text field) and a **Hide window during screen sharing** toggle in Window.

## Files changed

| File | Change |
|---|---|
| `Model/AppSettings.swift` | New settings (`glossary`, `translateScope`, `hideDuringScreenShare`), Haiku default, cloud-endpoint key check |
| `Model/MeetingContext.swift` | New `ContextStore`, `ContextPack`, `ContextDocument` with `PDFKit` + text extraction and persistence |
| `Model/Models.swift` | New `TranslateScope` enum |
| `Model/MeetingSession.swift` | Task tracking/cancellation, retry, flush order, scope filter, context wiring, `distillContext()`, provider-neutral refusal text |
| `AI/LLMClient.swift` | `cacheSystem` flag on `LLMRequest` |
| `AI/ClaudeClient.swift` | Ephemeral `cache_control` on `system` block when caching context/transcript |
| `AI/Prompts.swift` | Glossary + notes + prior translations in translation prompts; context-grounded copilot & distillation prompts |
| `AI/OpenAICompatibleClient.swift` | `max_tokens` / `max_completion_tokens` in request body |
| `Speech/LiveTranscriber.swift` | `.error` event instead of silent catch |
| `Views/ContextPopover.swift` | New Copilot header popover for company background, topic packs, PDF/text drop & picker, and distillation |
| `Views/ContentView.swift` | `syncScreenShareHiding`, auto-scroll pause, retry button, Copilot header Context button |
| `Views/SettingsView.swift` | Translation section (glossary, scope picker), hide-during-share toggle |

## Testing

- `swift build -c release --arch arm64` — passes
- `scripts/build_app.sh` — builds and signs `build/Meeting Copilot.app`

## Notes for reviewers

- `sharingType` is bound directly to each SwiftUI window's `NSWindow` via `WindowSharingAccessor` (`viewDidMoveToWindow`) and synced across `NSApp.windows` on toggle changes.
- The glossary is free-text (one term per line); no structured parsing.
- `TranslateScope` is persisted in UserDefaults; existing installs default to `.both`.
