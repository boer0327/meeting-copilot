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

---

# Follow-up: translation depth, copilot UX, long meetings, and persistence

The second batch works through the remaining review backlog, one commit per task.

## Summary

- **zh-Hans default** reader language (`3a6e8a6`), **translation throttling** (`7ed0fde`), and **separate spoken languages for Me/Them** (`486448b`).
- **Interim translation** of in-progress speech (`ae327e7`).
- **Turn-based copilot refresh** instead of only 20s polling (`03de650`).
- **Copilot panel split** into live suggestions vs. cumulative notes, one-click copy of the suggested reply, and reply-intent buttons (`ed309e1`).
- **Multi-turn private Q&A** history with refusal handling and export (`730cc28`).
- **Rolling summary** bounds long-meeting transcript blocks (`2b013db`).
- **Post-meeting summary** with decisions and action items, in the reader language (`1421146`).
- **Session persistence**: the last meeting is saved locally and restored on launch (`55207d9`).

## Changes

### Interim translation (`ae327e7`)

- Long in-progress "Them" speech (≥ 15 chars, grown ≥ 20 chars since last run, ≥ 3s apart) gets a best-effort live translation shown under the volatile line; it is silent on errors and cleared when the phrase finalizes.

### Turn-based copilot (`03de650`)

- The copilot refreshes ~1.8s after "Them" finishes a phrase (`checkTurnBasedRefresh`, gated on `lastThemFinish > lastAssistantRun`), so suggestions arrive at the end of each turn. The 20s periodic poll remains as a fallback.

### Copilot panel (`ed309e1`)

- `Prompts.parseAssistantLayout` splits the fixed-layout output into **live suggestions** (Now / Suggested reply / Ask) and **cumulative notes**, shown as separate sections.
- **Copy button** copies just the suggested reply to the pasteboard.
- **Reply intent buttons** — Agree, Push back, Ask to clarify, Buy time — each sends a canned private instruction (`ReplyIntent`) with a short display title (`ask(_:title:)`).

### Multi-turn Q&A (`730cc28`)

- `qaHistory: [QAExchange]` replaces the single overwritten question/answer; earlier Q&A is included in subsequent requests so follow-ups work. Streams are keyed by exchange id (safe against `clear()` mid-stream), refusals set a friendly message, and the export gains a `## Private Q&A` section.

### Rolling summary (`2b013db`)

- Past 50 transcript blocks, the older ones are folded by the assistant model (effort `low`) into `rollingSummary`; the 20 most recent blocks stay verbatim. Blocks appended while summarizing are preserved; on failure nothing is lost and the next commit retries.

### Post-meeting summary (`1421146`)

- `summarizeMeeting()` generates a **Summary / Decisions / Action items / Open questions** briefing in the reader language (default Simplified Chinese) from the full transcript plus private Q&A, with a copy button. On-demand via the Copilot header button.

### Session persistence (`55207d9`)

- New `SessionStore` saves the last meeting (segments + translations, Q&A, copilot notes, rolling summary) as one local JSON file in `~/Library/Application Support/MeetingCopilot/last-meeting.json` — on stop and every minute while running.
- On launch the meeting is restored (with a "Restored from your last meeting" hint); pressing **Start** begins a clean meeting, and **Clear Transcript** deletes the saved copy. New `persistSession` setting (default on) in Settings › Session.

## Files changed (follow-up batch)

| File | Change |
|---|---|
| `Model/MeetingSession.swift` | Interim translation, turn-based refresh, `assistantSections`, `qaHistory`, rolling summary, `summarizeMeeting()`, session persistence & restore |
| `Model/SessionStore.swift` | New: `SessionSnapshot`/`SessionStore` JSON persistence |
| `Model/Models.swift` | New `QAExchange`, `ReplyIntent` |
| `Model/AppSettings.swift` | `persistSession` setting |
| `AI/Prompts.swift` | `parseAssistantLayout`, rollup prompts, post-meeting summary prompts |
| `Views/ContentView.swift` | Copilot split/copy/intents, Q&A history list, summary section, restore hint |
| `Views/SettingsView.swift` | Session section with persist toggle |

## Testing (follow-up batch)

- 43 tests via `swift test` (up from 32), including: interim translation, turn-based refresh, layout parsing, Q&A history + refusal, rolling summary fold, post-meeting summary prompt/content, persistence round-trip, `clear()` deletion, and corrupt-file resilience.
- `swift build -c release --arch arm64` — passes.
