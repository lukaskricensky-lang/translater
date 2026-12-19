---
name: verify-translater
description: Verification-first workflow for the Translater project. Runs the 6-gate E2E verification harness against real TypeScript/Bun SQLite + SSE backend processes, the Swift Apple Vision OCR CLI, and the TranslaterMac desktop app.
---

# Verify Translater (`pstack`)

## Philosophy: Verification First

Every change to the Translater backend, SQLite persistence layer, SSE streaming engine, or macOS Vision OCR pipeline must be proven against **real running processes and real OS frameworks**, never mocked away in the verification harness itself:

- **Real Bun HTTP/SSE Server & SQLite DB**: Spawns `backend/src/index.ts` on an ephemeral port backed by a temporary SQLite database and isolated secrets file.
- **Real SSE Frame Streaming**: Connects via `fetch` to `/api/v1/translate/stream` and asserts raw `text/event-stream` frame boundaries and event ordering on both cache misses and cache hits.
- **Real Apple Vision OCR**: Executes the compiled Swift `translater-cli` binary to render subtitle PNG fixtures and run `VNRecognizeTextRequest` on them, then posts the recognized word and multi-line context sentence to the live backend.
- **Optional Live Ollama Probe**: Exercises a real local Ollama daemon when one is running with a chat model installed.

## Verification Command

Run the self-contained verification harness from the repository root:

```bash
bun run verification/verify.ts
```

The harness provisions a unique temporary directory under `os.tmpdir()`, cleans up all spawned child processes and temporary files in `finally`, prints per-gate timing and assertion summaries, and exits `0` **only** if all required gates pass.

## Verification Gates & Invariants

| Gate | Name | Key Invariants Verified |
| :--- | :--- | :--- |
| **Gate 1** | Backend Typecheck & Unit/Integration Suite | `bunx tsc --noEmit` and `bun test` exit `0` in `backend/`. |
| **Gate 2** | Swift Core Build & Unit/OCR Suite | `swift build` and `swift test` exit `0` in `apple/`, producing `apple/.build/debug/translater-cli`. |
| **Gate 3** | Live Backend HTTP/SSE/SQLite Contract E2E | `/health` (`{ status: "ok", db: "ok" }`); `/api/v1/openapi.json` (OpenAPI 3.1 + core paths); `/api/v1/providers/status`; **Secret Hygiene** (raw `geminiApiKey` is never returned in `GET /api/v1/settings` text, only `hasGeminiApiKey` + masked `geminiApiKeyHint`, and clearing with `null` resets both); **Silent Target Language Inheritance** (`targetLang: null` resolves to `settings.targetLanguage = "Czech"`); cache miss -> hit -> `forceRefresh`; **Strict SSE Ordering** (`meta` -> `translation` -> `>=1 explanation_delta` -> `done`, with concatenated deltas matching `done.contextualExplanation`, for both cache miss and cache hit); history search/pagination/delete; saved words CRUD; `400` validation errors on empty `word`, malformed JSON, and invalid `ollamaBaseUrl`. |
| **Gate 4** | Real Apple Vision OCR -> Live Backend Full-Stack E2E | `translater-cli health`; 3 rendered PNG fixtures (single-line phrasal verb `"pulled"`, two-line wrapped subtitle `"grim"`, technical term `"preempts"`) recognized via Vision OCR (`tier === "visionOCR"`) with tokens from all lines preserved; `--translate` without `--target-lang` inherits `"Czech"` from Settings; all 3 OCR translations persist in `GET /api/v1/history`. |
| **Gate 5** | Optional Live Ollama Smoke Probe | Probes `http://127.0.0.1:11434/api/tags` (1500ms timeout). `[SKIP]` if unreachable or only embedding models exist. Otherwise spawns a temp backend with `TRANSLATER_PROVIDER=ollama`, calls `POST /api/v1/translate` (35s timeout), and fails if `provider !== "ollama"` or output fields are empty. |
| **Gate 6** | Real `TranslaterMac` App 3-Pass E2E | Spawns an isolated mock backend and runs `apple/.build/debug/TranslaterMac -e2eTest 1 -backendURL <url>`, asserting 3 full passes across fresh onboarding, preset normalization (`Shift+Command+T`), `Shift+Option+<letter>` keycode capture, `Escape`/hotkey focus transitions, SSE lookup, Wordbook save, Settings updates, and library cleanup. |

## Failure Triage Guide

- **Gate 1 fails (`tsc` or `bun test`)**:
  Run `cd backend && bunx tsc --noEmit && bun test` to inspect TypeScript diagnostics or failing unit/integration specs.
- **Gate 2 fails (`swift build` or `swift test`)**:
  Run `cd apple && swift test` to inspect Swift compiler errors, Vision OCR coordinate extraction regressions, or `TranslaterClient` failures.
- **Gate 3 fails (Live Backend Contract)**:
  - *Startup/Health failure*: Check `backend/src/index.ts`, `backend/src/db/database.ts`, or port binding.
  - *Secret Hygiene failure*: Check `backend/src/db/secrets.ts` (`maskApiKey`) and `SettingsRepository.get()` in `backend/src/db/repositories.ts`.
  - *SSE Ordering / Delta mismatch*: Check `backend/src/app.ts` (`streamSSE` write chain), `backend/src/services/translationService.ts`, and `backend/src/services/streamParser.ts`.
  - *Validation / CRUD failure*: Check Zod schemas in `backend/src/domain/schemas.ts` and route handlers in `backend/src/app.ts`.
- **Gate 4 fails (Vision OCR -> Live Backend E2E)**:
  - *Word mismatch, empty Vision observations, or missing line tokens*: Inspect `apple/Sources/TranslaterCore/MacCapture/VisionOCRCapture.swift` (`VNRecognizeTextRequest` configuration and fallback behavior when `.accurate` returns 0 observations), `apple/Sources/TranslaterCore/TextGeometry.swift` (line-grouping/hit-testing), and `apple/Sources/TranslaterCore/MacCapture/SubtitleFixtureRenderer.swift`. Re-run `translater-cli render-fixture` and `translater-cli ocr-fixture` directly on a PNG in `/tmp` to inspect raw Vision bounds.
  - *Target language mismatch*: Ensure `TranslaterCLI` sends `targetLang: nil` (omitted/null) when `--target-lang` is not passed, and `TranslationService` falls back to `settings.targetLanguage`.
- **Gate 5 fails (Live Ollama Probe)**:
  Ollama was detected running on `127.0.0.1:11434` with a non-embedding model, so this indicates a real regression in `backend/src/providers/ollama.ts` or prompt/tagged-stream parsing (`backend/src/services/prompt.ts`, `backend/src/services/streamParser.ts`) or a timed-out/broken local model. Test directly via `curl -s http://127.0.0.1:11434/api/tags` and inspect `backend/src/providers/ollama.ts`.
- **Gate 6 fails (`TranslaterMac` 3-Pass E2E)**:
  Inspect `apple/Sources/TranslaterMac/Debug/AppE2ERunner.swift`, `Views/ShortcutEditor.swift`, `Board/SideBoardController.swift`, and `Model/AppModel.swift`. Run `cd apple && swift test` to isolate `HotkeyDescriptor` failures vs AppKit panel/focus state transitions.
