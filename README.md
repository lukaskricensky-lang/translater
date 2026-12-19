<p align="center">
  <img src="assets/icon.svg" width="72" height="72" alt="Translater">
</p>

<h1 align="center">Translater</h1>

<p align="center">
  Hover over any word on your Mac, press a shortcut, and get a word-for-word translation with a short explanation of what it means in that sentence.
</p>

---

## Contents

- [What Translater does](#what-translater-does)
- [Before you install](#before-you-install)
- [Installation and quick start](#installation-and-quick-start)
- [Features and shortcuts](#features-and-shortcuts)
- [iPhone and iPad companion](#iphone-and-ipad-companion)
- [Verification and troubleshooting](#verification-and-troubleshooting)
- [Project layout](#project-layout)

## What Translater does

Translater is a menu bar app for macOS. Point at a word anywhere: a native app, a web page, a PDF, or the subtitles of a fullscreen video. Press the global shortcut (default **Option+Space**). A floating side board opens with:

- the **word-for-word translation** of the word under the pointer, and
- a **contextual explanation**, streamed live, of what the word means in the sentence around it.

The board is a non-activating panel. It doesn't take focus from the app you're using and doesn't leave fullscreen, so a paused video stays where it is.

Two companions share the same backend, history, and Wordbook:

- **Mobile PWA** (no install). Open the Mac's backend address in Safari on your iPhone and add it to the Home Screen.
- **Native iOS app with a Share Extension**. Select text in any app, tap *Share → Translater*, and the card translates right away. You can also pick a screenshot of a paused video and tap any subtitle word.

## Before you install

Read this section first. It covers what Translater needs from your Mac and why.

### System requirements

| | Requirement |
| :--- | :--- |
| **macOS app** | macOS 15 or later on an Apple Silicon Mac |
| **Build tools** | Command Line Tools (`xcode-select --install`). You don't need Xcode to build the Mac app. |
| **Runtime** | [Bun](https://bun.sh), used for the backend and for compiling it into the app bundle |
| **Native iOS app** (optional) | Xcode 16+ (iOS 18 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) |
| **iPhone without Xcode** | Safari only: use the PWA companion |

### Unsigned build and local signing

Translater isn't notarized with a paid Apple Developer certificate. Two things follow from that:

1. **Gatekeeper.** If you open Translater from a `.dmg`, macOS may say it can't verify the developer. Go to *System Settings → Privacy & Security*, scroll to *Security*, and click **Open Anyway**.
2. **Permissions and rebuilds.** By default the build script signs the app ad hoc. macOS ties Accessibility and Screen Recording approvals to the code signature, and an ad-hoc signature changes on every build. Without a stable certificate, macOS asks for both permissions again after each rebuild.

Run this once:

```bash
bash scripts/setup-local-signing.sh
```

It creates a self-signed **"Translater Local Signing"** certificate in your login keychain and trusts it for code signing. macOS asks you to approve this once. The script then re-signs `/Applications/Translater.app` and `dist/Translater.app`, clears stale permission entries, and relaunches the app. Later builds from `scripts/build-mac-app.sh` find the certificate and use it, so your approvals carry over.

### Required permissions: Accessibility and Screen Recording

Translater needs **both** permissions. It reads the word under the pointer with a three-tier capture pipeline and uses the first tier that returns a word:

| Tier | Source | Used for |
| :--- | :--- | :--- |
| **1. Accessibility** | The macOS accessibility tree. Translater also asks Chromium and Electron apps to expose theirs, since they hide it by default. | Native apps, browsers, editors, Electron apps |
| **2. Screen Recording + OCR** | A small ScreenCaptureKit capture around the pointer, read by Apple Vision OCR in several passes | Video subtitles, images, System Settings, and any UI with no readable text |
| **3. Selected text** | The text you've selected | Anything the first two tiers can't read |

Things to know:

- **Relaunch after you enable Screen Recording.** macOS applies a new Screen Recording approval only to processes started after it. Quit Translater and open it again after you toggle the switch.
- **Nearby-word chips.** If the pointer is slightly off a word, the board shows the closest words as chips. Click one to translate it.
- **DRM-protected video.** Some streaming services block screen capture. There, OCR sees a black frame and can't read the subtitles.

### Free AI providers only

Translater uses only free providers. It needs no paid API and doesn't use the Anthropic API.

| Provider | Setup | Notes |
| :--- | :--- | :--- |
| **Google AI Studio (Gemini free tier)** | Get a free API key at <https://aistudio.google.com/apikey> and paste it during onboarding or in Settings | The default model setting `auto-flash` picks a fast Flash model |
| **Ollama (local)** | Install [Ollama](https://ollama.com), then `ollama pull qwen3.5:9b` | Runs fully offline and costs nothing |

In **Auto** mode Translater uses Gemini when a key is saved and Ollama otherwise. If Gemini is rate-limited or unreachable before it has streamed anything, Translater falls back to Ollama automatically, as long as Ollama is running and the fallback is on in Settings.

### Target language

- The **source language is always detected automatically.**
- You choose the **target language once**, during onboarding. You can change it later in Settings.
- The translation board has **no language picker** on purpose. A lookup is one keystroke, with no menus in the way.

### Privacy and local data

| What | Where |
| :--- | :--- |
| Settings, history, and Wordbook | `~/.translater/translater.db` (SQLite) |
| Gemini API key | `~/.translater/secrets.json`, file mode `0600`. API responses return only a masked hint, never the raw key. |
| Backend | `127.0.0.1:8787`, reachable from this Mac only. Set `HOST=0.0.0.0` yourself if you want an iPhone on your LAN to reach it. |

What leaves your Mac:

- **With Gemini:** the word you looked up, its surrounding sentence, and your target language are sent to Google's Gemini API. Screenshots never leave the Mac. OCR runs locally with Apple Vision.
- **With Ollama:** nothing leaves your Mac. Capture, OCR, translation, and storage all stay local.

## Installation and quick start

```bash
# 1. Clone
git clone https://github.com/lukaskricensky-lang/translater.git
cd translater

# 2. Install backend dependencies
cd backend && bun install && cd ..

# 3. Build the app (release Swift build + compiled backend + icon)
bash scripts/build-mac-app.sh

# 4. Install it
cp -R dist/Translater.app /Applications/

# 5. Create the local signing certificate (once). This re-signs and launches the app.
bash scripts/setup-local-signing.sh
```

When Translater launches, onboarding walks you through four steps:

1. Grant **Accessibility** and **Screen Recording**, then relaunch if macOS asks.
2. Choose your **target language**.
3. Paste a free **Gemini** key or use **Ollama**.
4. Check your **shortcut**.

Then hover over a word and press **Option+Space**.

Other scripts:

| Script | Purpose |
| :--- | :--- |
| `scripts/dev.sh` | Development loop. Starts the backend on `127.0.0.1:8787` if it isn't running, then runs the debug `TranslaterMac` build against it. `PORT=8797 scripts/dev.sh` picks another port, and `REBUILD=1` forces a `swift build`. |
| `scripts/build-dmg.sh` | Builds `dist/Translater.dmg` with the app, an `/Applications` shortcut, and first-launch notes for sharing. Add `--skip-build` to package an existing `dist/Translater.app`. |

## Features and shortcuts

| Feature | Details |
| :--- | :--- |
| **Global shortcut** | Defaults to **Option+Space**. Change it in Settings, either to a preset (`Shift+Command+T`, `Option+T`, `Control+Space`) or to any combination you record. |
| **Fullscreen-safe board** | The side board floats above fullscreen apps and video without taking focus. |
| **Cancel mid-stream** | Press **Esc** or click **Cancel** to stop a translation while it's streaming. |
| **Tap any word** | Click any word in the context sentence on the board to translate that word in the same context. |
| **Nearby-words picker** | When the pointer misses slightly, choose the intended word from the nearby-word chips. |
| **History** | Search past lookups, edit an entry inline, and re-translate it in place. |
| **Wordbook** | Save words to your personal Wordbook and add notes to them. |
| **Calm monochrome UI** | A quiet dark and light theme in neutral grays that follows the system appearance. |

## iPhone and iPad companion

**Safari PWA (no Xcode needed).** Start the backend on all interfaces:

```bash
cd backend
HOST=0.0.0.0 bun start
```

On your iPhone or iPad, open `http://<your-mac-ip>:8787` in Safari and tap *Share → Add to Home Screen*. Find your Mac's address in *System Settings → Wi‑Fi → Details*, or use `<your-mac-name>.local`.

**Native app and Share Extension.** See [`apple/TranslaterIOS/README.md`](apple/TranslaterIOS/README.md) for the XcodeGen setup, signing, App Group configuration, and how to connect the app to your Mac.

## Verification and troubleshooting

### Verification harness

From the repository root:

```bash
bun run verification/verify.ts
```

The harness runs six gates against real processes and exits `0` only when every required gate passes:

1. Backend typecheck and unit/integration tests (`bunx tsc --noEmit`, `bun test`)
2. Swift build and unit/OCR tests (`swift build`, `swift test`)
3. Live backend HTTP, SSE, and SQLite contract
4. Real Apple Vision OCR on rendered subtitle fixtures, end to end through the backend
5. Optional live Ollama probe (skipped when Ollama isn't running)
6. Three full passes of the real `TranslaterMac` app: onboarding, shortcuts, lookup, Wordbook, and Settings

To run one part on its own:

```bash
cd backend && bunx tsc --noEmit && bun test
cd apple && swift test
```

### Common issues

| Symptom | Fix |
| :--- | :--- |
| **macOS asks for permissions again after every rebuild** | Run `bash scripts/setup-local-signing.sh` once. To start clean, run `tccutil reset Accessibility com.translater.mac` and `tccutil reset ScreenCapture com.translater.mac`, then grant both again. |
| **Subtitles or images aren't recognized** | Check that Screen Recording is on in *System Settings → Privacy & Security → Screen Recording*, then **quit and relaunch Translater**. DRM-protected streams may still block capture. |
| **`dev.sh` says port 8787 is in use** | Another program is listening on the port. Free it, or run on another port with `PORT=8797 scripts/dev.sh`. |
| **"No translation provider is ready"** | Add a free Gemini key in Settings, or start Ollama and run `ollama pull qwen3.5:9b`. |
| **A Dock or Finder alias still shows the old icon** | Refresh the icon cache: `touch /Applications/Translater.app && killall Dock Finder`. If that isn't enough, re-register the app with `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Translater.app`. |

## Project layout

```
translater/
├── assets/
│   └── icon.svg                 Full-bleed app icon (source for all PNG and icns icons)
├── backend/                     Bun + Hono backend (SQLite, SSE streaming, providers)
│   ├── public/                  Mobile PWA (index.html, app.js, styles.css, manifest, icons)
│   ├── src/
│   │   ├── app.ts               HTTP and SSE routes
│   │   ├── index.ts             Server entry (HOST, PORT)
│   │   ├── openapi.ts           OpenAPI 3.1 document
│   │   ├── db/                  SQLite database, repositories, secrets file
│   │   ├── domain/              Zod schemas
│   │   ├── providers/           Gemini, Ollama, mock, and the provider registry
│   │   └── services/            Translation service, prompts, stream parser
│   └── tests/                   bun test suites
├── apple/                       Swift package (macOS 15 / iOS 18)
│   ├── Sources/
│   │   ├── TranslaterCore/      Shared client, models, text geometry, Mac capture pipeline
│   │   ├── TranslaterMac/       Menu bar app: side board, onboarding, settings, library
│   │   └── TranslaterCLI/       translater-cli (OCR fixtures, health checks, translation)
│   ├── Tests/                   TranslaterCoreTests
│   └── TranslaterIOS/           Native iOS app and Share Extension (XcodeGen)
├── scripts/
│   ├── build-mac-app.sh         Builds dist/Translater.app
│   ├── build-dmg.sh             Packages dist/Translater.dmg
│   ├── dev.sh                   Backend + debug app development loop
│   └── setup-local-signing.sh   One-time local code-signing certificate
└── verification/
    └── verify.ts                Six-gate end-to-end verification harness
```
