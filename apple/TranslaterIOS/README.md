# Translater for iPhone

A native SwiftUI companion for the Translater backend running on your Mac:

- **Translate**: look up a word (with an optional context sentence). Or paste subtitles into the **Tap-a-word Reader**. Or pick a **screenshot** of a paused video and tap any subtitle word. Apple Vision reads the text, and `TextGeometry` finds the word and its sentence.
- **Library**: History and Wordbook, synced with the Mac. Both are searchable, and Wordbook entries can have notes.
- **Settings**: target language, AI provider, Gemini free key, Gemini and Ollama models, explanation style, and the backend address.
- **Share Extension**: select text in Safari or any app, then tap *Share → Translater*. The card translates right away.

The translate screen and the Share card have **no language picker**. The app detects the source language and translates into the target language you chose once, during onboarding or in Settings.

> No Xcode yet? On the iPhone, open `http://<your-mac-ip>:8787` in Safari and tap *Share → Add to Home Screen*. You get the PWA companion with the same features, except screenshot OCR and the Share Extension.

## Setup (2 steps)

Requirements: Xcode 16+ (iOS 18 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

**1. Generate and open the project**

```sh
cd apple/TranslaterIOS
xcodegen generate && open TranslaterIOS.xcodeproj
```

In Xcode, select the **TranslaterIOS** target, open *Signing & Capabilities*, and pick your team. Do the same for **TranslaterShareExtension**. Then run on your iPhone.

If your team can't use the App Group `group.app.translater.ios`, change it in `TranslaterIOS.entitlements`, `ShareExtension/ShareExtension.entitlements`, and `Shared/SharedConfig.swift`. Without a working App Group the app still runs, but the Share Extension can't see the backend address.

**2. Point the iPhone at your Mac**

The backend listens only on `127.0.0.1` by default. Start it on all interfaces:

```sh
cd backend
HOST=0.0.0.0 bun start
```

Find your Mac's LAN address in *System Settings → Wi‑Fi → Details* (for example `192.168.1.20`), or use `<your-mac-name>.local`. On first launch the app asks for this address. Enter `192.168.1.20` and the app adds `http://` and port `8787` for you. Allow the *Local Network* prompt. You can change the address later in *Settings → Backend on your Mac*.

Plain-HTTP LAN access works because both `Info.plist` files set `NSAppTransportSecurity → NSAllowsLocalNetworking = true` and include an `NSLocalNetworkUsageDescription`.

## Layout

```
project.yml                     XcodeGen spec (iOS 18; app + share extension; links ../ TranslaterCore)
Info.plist                      App Info.plist (ATS local networking, local-network usage string)
TranslaterIOS.entitlements      App Group shared with the extension
Assets.xcassets                 App icon + accent color (light/dark)
Sources/
  TranslaterIOSApp.swift        @main, onboarding gate, tab view
  AppState.swift                @Observable @MainActor store: TranslaterClient, settings, history, wordbook
  OnboardingView.swift          Mac address → target language → free Gemini / Ollama setup
  LanguagePicker.swift          Searchable target-language list + any custom language
  TranslateReaderView.swift     Word lookup, Tap-a-word Reader, screenshot OCR (Vision + TextGeometry)
  ResultCardView.swift          Streaming card (also compiled into the share extension)
  HistoryAndSavedView.swift     History + Wordbook with search, swipe actions, notes
  SettingsView.swift            All settings, including the only in-app language change
Shared/                         Compiled into both targets
  SharedConfig.swift            App Group defaults: backend URL, last known target language
  TranslationSession.swift      Runs TranslaterClient.translateStream and folds SSE events into a result
  ReaderTokensView.swift        Tap-any-word token renderer + flow layout
ShareExtension/
  ShareViewController.swift     NSExtensionContext text → UIHostingController card, streams immediately
  Info.plist                    com.apple.share-services, text activation rule
```
