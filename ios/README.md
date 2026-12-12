# Zibi iOS (formerly VocalFlow) — keyboard dictation + meeting notes

Users see **Zibi** (home-screen and keyboard display names, in-app text). Targets, bundle ids
(`ai.vocallabs.vocalflow*`), the `vocalflow://` URL scheme and folder names stay VocalFlow.

**The Xcode project is checked in: open `ios/VocalFlow.xcodeproj` and hit ▶.**
(Sign both targets with your team on first open; free personal teams work —
installs just expire after ~7 days.)

Like the Mac app, users enter **no API keys**: speech-to-text and AI go through Zibi's server
(superduperfast) signed with the user's Subspace login token, so the app needs **sign-in**
(phone + one-time code).

## Architecture (and why)

The original spike asked: *can a custom keyboard extension record the mic?*
**No — iOS blocks audio capture inside keyboard extensions at the system
level.** Verified on device (iOS 26): with Full Access + mic permission +
usage strings all in place, the audio session activates but audio I/O is
refused at start by both `AVAudioEngine` ('what' / 2003329396) and the
C-level `AudioQueue`. Same restriction Wispr Flow works around.

So Zibi uses the **background-dictation** architecture (Wispr-parity):

```
Any app: user taps 🎤 on the Zibi keyboard
  ├─ hot mic (≤3 min since last dictation)?
  │    └─ keyboard sends "start" → the backgrounded app begins streaming
  │       instantly — NO app switch at all
  └─ cold start?
       └─ keyboard opens vocalflow://dictate → app starts recording →
          auto-returns via the suspend selector (~0.5 s flicker)
While recording: app streams mic → Zibi's server (/zibi/listen → Deepgram) in the
  BACKGROUND (UIBackgroundModes: audio; mic indicator on), heartbeating live
  state (partial transcript + mic level) to the keyboard every 0.15 s
Keyboard = remote control: waveform + live words; ✓ = stop, ✕ = cancel
On ✓: app closes the stream → AI Polish on the server if any step is on (raw words
  if it fails) → Dictionary expansions → posts the text → keyboard inserts it
```

The keyboard↔app bridge (`SharedTranscript.swift`) is an App Group file
mailbox + Darwin notifications, with a marked-pasteboard fallback and a
keyboard-side watchdog (recording state silent >6 s ⇒ "lost connection"; the
app re-sends the "finishing" state every 2 s while it polishes). The app answers
"start" with a failure the keyboard shows when it can't dictate: **"Open Zibi and
sign in."** (signed out) or **"Zibi is recording a meeting."** The keyboard also
marks itself seen in the App Group (only possible with Full Access), which the app
shows as keyboard status.

## Layout

- `VocalFlow.xcodeproj` — checked in, shared scheme included. Xcode 16
  synchronized-folders project; target membership lives in
  `PBXFileSystemSynchronizedBuildFileExceptionSet` blocks.
- `VocalFlow/` — **app target only**: `VocalFlowApp.swift` (composition root +
  routing), `DictationController.swift` / `DictationView.swift`, `MicCapture.swift`,
  `AppSettings.swift` (settings in App Group defaults, the Mac's key names),
  `KeychainService.swift`, the screens (`OnboardingView`, `HomeView`,
  `PolishSettingsView`, `DictionaryView`, `MeetingViews`), assets, `Info.plist`
  (URL scheme, `UIBackgroundModes: audio`, `ZibiBackendURL`), entitlements.
- `VocalFlow/Shared/` — copies of Mac files (below).
- `VocalFlowKeyboard/` — the keyboard: `KeyboardViewController.swift` and
  `SharedTranscript.swift` (the only file both targets compile, via one membership
  exception), `Info.plist` (`RequestsOpenAccess`), entitlements. No app code is
  compiled into the extension (memory limit, extension-unsafe APIs).
- The app target's `SWIFT_DEFAULT_ACTOR_ISOLATION` is `nonisolated`, like the
  keyboard target and the Mac's SwiftPM target, so the copied Mac services keep the
  isolation they were written for; UI classes are explicitly `@MainActor`.

### Copies of Mac files (`VocalFlow/Shared/`, from `Sources/VocalFlow/`) — keep in sync

Unchanged: `APIError`, `DeepgramService` (per-dictation `DictationStream`),
`LLMService`, `FocusWordsDictionary`, `PhoneCountries`, `SubspaceAuthService`,
`NoteModels`, `LocalNotesDatabase`, `MarkdownView`.

Adapted (each file's header says how):
`ZibiBackend` (falls back to production, not localhost) · `AccountManager`
(Keychain, foreground instead of wake, cleared on a fresh install) · `CapCaptcha`
(`UIViewRepresentable` host) · `SignInView` (model unchanged, iPhone layout) ·
`Theme` (same palette, touch sizes) · `BeeMark` (no AppKit menu-bar icon) ·
`MeetingTranscriber` (401/403 retried twice) · `MeetingRecorder` (mic only, see below) ·
`NoteEnhancer` (takes `LLMService` instead of `AppState`) · `NotesStore` ("iPhone"
wording) · `ZibiNotesSync` (foreground instead of wake).

The app icon is `Resources/AppIcon.iconset/icon_512x512@2x.png` cropped to its tile
and flattened to an opaque full-bleed square (iOS masks it itself and rejects alpha).

### Type-check without the iOS platform

`xcodebuild build` needs the iOS platform component from Xcode → Settings → Components.
Without it, type-check each target's files against the iOS SDK (from `ios/`):

```bash
# App target
xcrun --sdk iphonesimulator swiftc -typecheck -target arm64-apple-ios26.2-simulator -swift-version 5 \
  VocalFlow/*.swift VocalFlow/Shared/*.swift VocalFlowKeyboard/SharedTranscript.swift
# Keyboard target
xcrun --sdk iphonesimulator swiftc -typecheck -target arm64-apple-ios26.2-simulator -swift-version 5 \
  -application-extension VocalFlowKeyboard/KeyboardViewController.swift VocalFlowKeyboard/SharedTranscript.swift
```

## Sign-in

Phone + 6-digit code through Subspace's goFlash actions on `db.subspace.money`
(`authSendOtp` with a Cap captcha token → `authVerifyOtp` → `authRefreshToken`;
`X-Source-App: Zibi`), the same calls as the Mac and JetMail. The Cap widget
(pinned version, SRI-checked) runs in a 1×1 `WKWebView` that stays in the view
hierarchy. The session is a Keychain item (`kSecAttrAccessibleAfterFirstUnlock`, so a
dictation started while the phone is locked can still renew the token); the ~15 min
token is renewed on demand, at launch and when the app comes to the foreground.
Sign out (Home → Account) revokes the refresh token. The name comes from `wGetInfoV3`.

## Server for local testing

`ZibiBackendURL` in `VocalFlow/Info.plist` is `https://superapi.subspace.money`.
To test against superduperfast on your Mac (see the root `CLAUDE.md`: its `.env`
keys and Redis), make it accept connections from your network (not only
127.0.0.1), set `ZibiBackendURL` to `http://<your-mac>.local:3000` or
`http://<Mac's LAN IP>:3000`, and run on an iPhone on the same Wi‑Fi.
`NSAllowsLocalNetworking` allows plain http there; iOS asks for Local Network
access the first time.

## AI Polish, Dictionary

Home → **AI Polish**: spelling, grammar, mixed languages (Hinglish…), translation and
your own instructions — the Mac's options and prompt. Home → **Dictionary**: plain
words are sent as Deepgram keyterms; `trigger : replacement` lines are expanded after
each dictation. Both are stored in App Group defaults.

## Meeting notes

Home → **Start a meeting** records with the iPhone's microphone (it keeps going in
the background; a phone call pauses it and Zibi tries to resume when the call ends). iOS can't record other
apps' audio, so it hears the room, not the other side of a call on the phone. One
stream with Deepgram `diarize=true` labels lines "Speaker 1", "Speaker 2"…. On Stop,
AI notes are written through `/zibi/polish` (`NoteEnhancer`). Notes are stored on the
iPhone (SQLite, `Application Support/VocalFlow/notes.sqlite` in the app sandbox): list,
detail (AI notes, transcript, regenerate, share/copy, delete). Like the Mac, each
note's title, times and AI notes (never the transcript or audio) are upserted into the
account's `karlo_zibi_notes` (`ZibiNotesSync`); failed uploads stay queued and retry at
launch, on foreground, on sign-in and after the next change. Turn it off in Home →
Account → "Send AI notes to your account". Starting a meeting ends the dictation hot mic.

Not on iOS: system audio ("Them"), calendar and meeting notifications, notes chat,
the Mac's scrolling landing page (a simple welcome screen instead), type-over learning.

## Run / test (physical iPhone; the simulator can't test the keyboard flow)

1. Open `ios/VocalFlow.xcodeproj`, select the **VocalFlow** scheme + your
   iPhone, ▶. (Both targets: Signing & Capabilities → your team.)
2. In the app: Get started → sign in with your phone → allow the microphone.
3. Settings → Zibi → Keyboards → turn on **Zibi** → **Allow Full Access**
   (or Settings → General → Keyboard → Keyboards → Add New Keyboard → Zibi).
4. Any app: 🌐 → Zibi → **🎤** → speak (watch live words on the
   keyboard) → **✓** → text inserts. Repeat taps within 3 min start
   instantly with no app switch.

## Known constraints / next steps

- The mic indicator stays on during the 3-min hot window (the mic is genuinely
  held open for instant restarts); Home has "Turn off the mic now". Tune
  `keepAliveSeconds` in `DictationController.swift`.
- Private APIs used (fine for dev; revisit for App Store review): the
  `suspend` selector for auto-return (fallback: URL-scheme map) and the
  host-bundle-ID KVC read. Review will also scrutinize a Full Access
  keyboard whose app streams mic audio off-device — needs clear disclosure.
