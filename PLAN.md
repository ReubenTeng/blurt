# Blurt — build plan

> **Blurt** — *Say it. It's typed. Nothing leaves your Mac.*
> A local-first macOS take on Wispr Flow: hold a key, talk, release, and polished text lands in whatever app you're in.

## 1. Product goals

| Area | Target (parity with Wispr Flow) |
|---|---|
| Trigger | Hold **Fn** (push-to-talk), double-tap Fn or Fn+Space for hands-free, **Esc** cancels, Fn+Ctrl for **Command mode** (voice-edit selected text) |
| Accuracy | Raw ASR WER ≤ 6% on LibriSpeech test-clean-style speech, ≤ 10% on conversational; final text needs no manual edits for ≥ 90% of everyday dictations |
| Cleanup | Removes fillers (um, uh, like), handles self-corrections ("Friday, no wait, Thursday" → "Thursday"), punctuation and capitalisation, spoken lists → bullet/numbered lists, "new line"/"new paragraph", dictionary spellings, snippet expansion, per-app tone |
| Context | Knows the frontmost app/site → message vs email vs code vs doc formatting; continues casing/spacing from text before the cursor |
| Latency | Key release → text inserted: **p50 ≤ 700 ms, p95 ≤ 1.2 s** for a 10 s utterance on an M-series Pro |
| Privacy | Zero network after one-time model download. No telemetry. History stored locally and can be turned off |
| UX | Menu-bar app, small floating "pill" HUD with live waveform, sounds, onboarding for permissions + model download, settings, history, dictionary, snippets |

Non-goals for v1: iOS/Windows, cloud sync, team features, whispered-speech mode.

## 2. Key technical decisions

**Build environment constraint:** this machine has Command Line Tools only (no Xcode). Everything must build with `swift build`. That means:
- No XCTest/swift-testing → `swift run blurt-tests` (custom runner in `Sources/blurt-tests`).
- No Metal shader compilation → **no MLX-Swift**. Use prebuilt binaries (llama.cpp xcframework has Metal embedded) or CoreML/ANE.
- `.app` bundle assembled by `scripts/bundle.sh` (Info.plist, entitlements, icon, ad-hoc codesign).

**ASR (WS2)** — default **NVIDIA Parakeet TDT 0.6B v3** via [FluidAudio](https://github.com/FluidInference/FluidAudio) (CoreML on the Neural Engine, ~100× realtime, top-tier English WER, 25 European languages). Alternate engine **Whisper large-v3-turbo** via [WhisperKit](https://github.com/argmaxinc/WhisperKit) for wider multilingual coverage and prompt-based vocabulary biasing. Optional third engine: Apple `SpeechAnalyzer` (macOS 26, zero download) as a fallback. Streaming: feed chunks while the user is talking so finalising is near-instant.

**Cleanup LLM (WS3)** — default **Qwen3-4B-Instruct (Q4_K_M GGUF)** via **llama.cpp** prebuilt `llama.xcframework` (SwiftPM `binaryTarget`, Metal). Keep it warm in memory. Second backend: **Apple Foundation Models** (`FoundationModels`, macOS 26, on-device ~3B, zero download). Ship a deterministic rule-based pre/post-pass (fillers, dictionary/snippet replacement, "new line" commands) so short/simple utterances can skip the LLM entirely (latency win) and so LLM output is guarded (reject output that drifts too far from the transcript → fall back to the rule-based text). Prompt + few-shot examples are a first-class artifact under `Sources/BlurtCleanup/Prompts/`. The eval (WS6) picks the default model.

**System (WS4)** — `CGEventTap` for Fn/modifier hotkeys; Accessibility API (`AXUIElement`) for focused app, field value, selection, browser URL; insertion via pasteboard + synthetic ⌘V with clipboard restore (most reliable across Electron/web apps), with AX direct-set where safe.

**App (WS5)** — SwiftUI + AppKit, `MenuBarExtra`, non-activating `NSPanel` HUD, `DictationController` state machine wiring all protocols, history in SQLite (system `libsqlite3`, no deps), settings in `UserDefaults` (JSON-encoded `BlurtSettings`).

## 3. Architecture

```
 Fn down ─► HotkeyMonitor ─► DictationController (state machine, WS5)
                                 │ start
                                 ▼
                         AudioRecorder (WS1) ──chunks──► StreamingTranscriptionSession (WS2)
                                 │ levels ─► HUD                │
 Fn up ─────────────────────────►│ stop                          ▼ finish()
                                 │                       raw transcript
             ContextProvider (WS4) ─► DictationContext ─┐       │
                                                        ▼       ▼
                                              TextCleaner (WS3) ─► final text
                                                                      │
                                                    TextInserter (WS4) ◄┘  + HistoryStore (WS5)
```

All contracts live in `Sources/BlurtCore` (already written — read it first). Module layout:

| Target | Owner | Contents |
|---|---|---|
| `BlurtCore` | orchestrator | Protocols, value types, settings, paths, errors, mocks |
| `BlurtAudio` | WS1 | `MicrophoneRecorder: AudioRecorder`, device list, resampling to 16 kHz, Silero/energy VAD, trimming |
| `BlurtASR` | WS2 | `ParakeetTranscriber`, `WhisperKitTranscriber`, (`AppleSpeechTranscriber`), `ModelCatalog`, downloads |
| `BlurtCleanup` | WS3 | `LlamaCleaner`, `FoundationModelsCleaner`, `RuleBasedCleaner`, prompts, output guard |
| `BlurtSystem` | WS4 | `EventTapHotkeyMonitor`, `AXContextProvider`, `PasteboardTextInserter`, `SystemPermissionChecker`, app categoriser |
| `BlurtApp` | WS5 | Menu bar app, HUD, onboarding, settings, history, `DictationController`, `scripts/bundle.sh` |
| `blurt-eval` | WS6 | Benchmark CLI: WER/CER, cleanup quality, latency |
| `blurt-tests` | all | Test runner; each WS adds `<Module>Tests.swift` + one line in `TestRegistry.swift` |

## 4. Workstreams (run in parallel, each in its own git worktree/branch)

Every workstream: stays inside its own `Sources/<Target>/` folder (plus its own test file and one registry line, plus its own dependency lines in `Package.swift`), does **not** edit `BlurtCore` (propose contract changes in its final report instead; tiny additive extensions inside its own module are fine), keeps `swift build` and `swift run blurt-tests` green, commits on its branch.

- **WS1 Audio** — AVAudioEngine capture, input device selection by UID, convert to 16 kHz mono Float32, 30 Hz RMS levels, ~100 ms chunks, VAD (Silero via FluidAudio is acceptable *only* if WS2 also uses FluidAudio — otherwise energy-based + hangover), trim silence, prewarm for < 50 ms start, handle device changes (AirPods connect) and mic permission. Start/stop sounds are WS5's.
- **WS2 ASR** — Parakeet v3 via FluidAudio (default), WhisperKit large-v3-turbo (alt), model catalog/download with progress to `BlurtPaths.model(id)`, streaming sessions, vocabulary biasing (Whisper prompt; for Parakeet use FluidAudio's custom-vocabulary/context-biasing if present, else leave to WS3), warmup so first transcription is fast. CLI smoke test transcribing a WAV.
- **WS3 Cleanup** — llama.cpp xcframework binary target + Swift wrapper (load GGUF, keep context warm, greedy decoding, stop sequences, KV-cache reuse of the static system prompt prefix), Qwen3-4B-Instruct Q4_K_M default (download from Hugging Face into `BlurtPaths.model`), Foundation Models backend (`#if canImport(FoundationModels)` + `@available(macOS 26, *)`), rule-based cleaner, output guard, command mode, per-style/per-category prompting, a golden set of ≥ 40 input→expected cleanup cases (`Sources/BlurtCleanup/Resources/golden.json`, shared with WS6).
- **WS4 System** — event tap (Fn via `maskSecondaryFn` flagsChanged; double-tap detection; Esc; command chord), AX context (focused element value/selection/insertion point, window title, browser URL for Safari/Chrome/Arc), bundle-ID → `AppCategory` map (Slack, Messages, Mail, Gmail host, VS Code, Xcode, Terminal, Notion, Google Docs…), pasteboard insertion with full clipboard restore (all types), permission checker + deep links into System Settings.
- **WS5 App** — builds against `BlurtCore` mocks first, then real modules as they land. `DictationController` state machine (idle → recording → transcribing → cleaning → inserting; handsfree latch; cancel; command mode; errors surfaced in HUD), HUD pill (waveform, partial text, states), menu bar menu, onboarding (permissions, model download progress, "set Fn key to Do Nothing" tip), Settings (hotkey, mic, models, styles per category, dictionary, snippets, history toggle, launch at login via `SMAppService`), History window (search, copy, re-insert, latency stats), SQLite history store, `scripts/bundle.sh` producing `dist/Blurt.app` (LSUIElement, mic usage string, ad-hoc signing).
- **WS6 Eval** — `blurt-eval asr --engine parakeet --dataset <dir>`: downloads a small LibriSpeech test-clean subset + a few conversational samples (e.g. from Hugging Face datasets as WAV/FLAC) into `eval-data/`, Whisper-style text normaliser, WER/CER; `blurt-eval cleanup --cleaner llama --golden golden.json`: exact/normalised match rate + LLM-free heuristics (filler leftovers, dropped content ratio); `blurt-eval latency`: end-to-end timing over N utterances (audio → ASR → cleanup), p50/p95; writes JSON + Markdown to `eval-results/`. Until WS2/WS3 merge, develop against mocks and protocol types only.

## 5. Phases

1. **Phase 0 (done by orchestrator)** — this plan, `Package.swift`, `BlurtCore` contracts, test runner.
2. **Phase 1 (parallel)** — WS1–WS6 in separate worktrees.
3. **Phase 2 (integration)** — orchestrator merges branches in order WS1 → WS4 → WS2 → WS3 → WS6 → WS5, resolves `Package.swift`/registry conflicts, wires real implementations in the app, runs eval, picks default models.
4. **Phase 3 (polish)** — tune prompts on eval failures, latency work (streaming, prompt-prefix caching, skip-LLM heuristics), dogfood, stable signing identity so permissions persist across rebuilds.

## 6. Known risks

- **Permissions reset on rebuild** with ad-hoc signing (TCC keys on the signature). Mitigation: self-signed "Blurt Dev" certificate in the login keychain used by `bundle.sh` when present.
- **Fn key** — macOS may open the emoji picker / dictation; onboarding tells the user to set *Keyboard → Press 🌐 key to → Do Nothing*.
- **LLM latency** — 4B model output tokens dominate. Mitigations: skip LLM for short clean utterances, prefix-cache the system prompt, cap max tokens at ~1.5× input, try 1.7B/Foundation Models if eval shows parity.
- **LLM obeying dictated text** ("write me an email…" gets answered) — strict prompt framing + output guard + golden cases covering it.
- Swift 6 strict concurrency with C APIs (event tap callbacks, llama.cpp) — isolate in small `@unchecked Sendable` wrappers with locks.

## 7. Meeting notes (WS7) — added 2026-11-22

Granola-style, fully local. Start a meeting (manually or when Blurt notices a Zoom/Meet/Teams/Slack-huddle call),
see a live transcript with speakers, type rough notes alongside, and on stop get **enhanced notes**: your notes
expanded with transcript detail, plus overview, decisions, action items (with owners) and open questions.
Contracts: `Sources/BlurtCore/Meetings.swift`.

| Stream | Target | Scope |
|---|---|---|
| WS7a Capture | `BlurtMeetings` | Mic + **system audio** (Core Audio process taps, macOS 14.4+; per-app or global) as two separate streams, live chunked transcription with Parakeet, speaker diarization of system audio (FluidAudio), echo/bleed handling, `MeetingDetector`, system-audio permission |
| WS7b Summaries | `BlurtCleanup` | `LlamaMeetingSummarizer`: bigger model (Qwen3-8B-class Q4, 24 GB Mac), long-context + map-reduce for multi-hour meetings, user-notes-guided enhanced notes, templates, Q&A; summary golden set + eval |
| WS7c App | `BlurtApp` | Meetings window (live transcript + notes editor side by side, enhanced-notes view, speaker renaming, Q&A box, Markdown export/copy), `MeetingStore`, menu bar entry, "Meeting detected — take notes?" prompt, recording indicator + consent reminder |

Privacy: audio is transcribed on-device and discarded unless "save audio" is on; recording indicator always
visible while capturing; optional reminder to tell participants you're taking notes.
