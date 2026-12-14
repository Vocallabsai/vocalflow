# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

VocalFlow — shown to users as **Zibi** — is a macOS menu-bar voice-dictation app: hold a
global hotkey → speak → the transcript is streamed from Deepgram, optionally polished by an
LLM (DeepSeek, through Zibi's server), and injected at the cursor via a simulated Cmd+V. It's a **Swift
Package Manager executable** (not an Xcode project), assembled by hand into a `.app` bundle.
Users enter **no API keys**. Speech-to-text and AI go through Zibi's server, the
**superduperfast** Rust service (`~/Documents/project/vocallabs/superduperfast`, feature
`src/features/zibi/`), which holds the Deepgram and OpenRouter keys and checks the user's
Subspace login token. `ZibiBackend` has the routes; the server address is `ZibiBackendURL` in
`Resources/Info.plist`: production is `https://superapi.subspace.money` (Hasura stays
`https://db.subspace.money/v1/graphql`). For a local server, build with
`ZIBI_BACKEND_URL=http://localhost:3000 ./build.sh` (`NSAllowsLocalNetworking` allows it).
Until superduperfast's `/zibi` routes are deployed, production answers 404, so test locally. Locally, run superduperfast (`~/.cargo/bin/cargo run`) with
`DEEPGRAM_API_KEY` and `ZIBI_OPENROUTER_API_KEY` in its `.env`. Without it, dictation, meetings
and AI fail with a connection error. Also run Redis on localhost:6379
(`redis-server --bind 127.0.0.1 --save ""`, before starting the server): without it the server
re-checks the login token with Hasura on every dictation (~4 s, sometimes a 401). The
`karlo_zibi_notes` table for notes sync is defined in `scripts/sql/karlo_zibi_notes.sql`
(+ `.hasura.json` for its `user` permissions) and exists on the Subspace Hasura since
2026-12-12 (source `default`; role `user` may insert/select/update its own rows, no delete).

**Zibi rename is display-only.** User-visible text, `CFBundleName` and
`Resources/en.lproj/InfoPlist.strings` say "Zibi". `Info.plist`'s own `CFBundleDisplayName` stays
**"VocalFlow"** on purpose: macOS shows the localized "Zibi" (Finder, Dock, Spotlight) only while
the bundle file name matches that base display name; with "Zibi" there it treats the app as
user-renamed and shows "VocalFlow". Everything that existing installs
depend on keeps the old name on purpose: bundle id `com.vocalflow.app`, the `VocalFlow`
executable / `VocalFlow.app` / SwiftPM target, the `~/Library/Application Support/VocalFlow`
notes folder, `UserDefaults` keys, the `VocalFlowMainWindow` frame name, the Sparkle feed
URL and the "VocalFlow Local Dev" signing identity. Changing any of those loses users'
settings, notes, permissions or updates. The ports follow the same rule: Windows shows Zibi
(UI text, `<Product>`/`<AssemblyTitle>`) but keeps `VocalFlow.exe`, namespaces,
`%APPDATA%\VocalFlow`, the DPAPI entropy string (changing it makes saved keys unreadable), the
single-instance mutex and update asset names; iOS shows Zibi (`INFOPLIST_KEY_CFBundleDisplayName`
for the app and the keyboard, UI text) but keeps targets, `ai.vocallabs.vocalflow*` bundle ids
and the `vocalflow://` scheme.

The repo root is the macOS app. Two ports live in subdirectories and **share no code** with
it at build time:
- `windows/` — a separate C#/.NET (WPF) codebase.
- `ios/` — a SwiftUI app + keyboard extension built from *copies* of the Mac's Swift files
  (see "iOS port" below).

## Commands

```bash
# One-time: stable local signing identity so permissions survive rebuilds
./scripts/setup-dev-cert.sh

# Dev loop (build .app bundle, sign, embed Sparkle)
./build.sh
./run.sh                      # kills any running instance and relaunches VocalFlow.app

# Raw compile / test
swift build -c release
swift test                                    # all tests
swift test --filter FocusWordsDictionaryTests # one test class (SwiftPM --filter takes a regex)

# Signed + notarized + stapled distributable .pkg + Sparkle appcast (release only)
./scripts/make-pkg.sh         # → dist/VocalFlow.pkg ; needs team signing certs on the Mac
SKIP_NOTARIZE=1 ./scripts/make-pkg.sh         # local signed-but-not-notarized build
```

**Permissions and signing:** macOS ties Accessibility / Microphone / System Audio grants
to the app's signature. `build.sh` signs with the self-signed "VocalFlow Local Dev"
identity when `scripts/setup-dev-cert.sh` has created it, so grants survive rebuilds.
Without it, `build.sh` falls back to ad-hoc signing (new signature every build), runs
`tccutil reset Accessibility com.vocalflow.app`, and **you must re-grant Accessibility
after every rebuild** — otherwise the hotkey and text injection silently do nothing.
Debug logs stream via
`/usr/bin/log stream --predicate 'subsystem == "com.vocalflow.app"' --level debug`
(use the full path in zsh — its builtin `log` shadows the system tool).

## Architecture

`main.swift` sets `.accessory` activation policy (no Dock icon) and hands off to
`AppDelegate`, which is the **composition root** — it wires up every manager and branches
on first-run vs. returning-user:
- Not signed in or not set up (`AppState.onboardingCompleted`) → the main window opens on
  `OnboardingFlow` (see "Account sign-in"), which asks for Microphone + Accessibility *in
  context* via `OnboardingViewModel`; `MainWindowController.onPermissionsReady` starts the
  hotkey once Accessibility is granted (`HotkeyManager.startListening` is idempotent).
- Returning user → quiet `PermissionsManager.requestPermissionsIfNeeded` then start listening.

**The dictation pipeline** (follow the data, not the file list):
`HotkeyManager` (global `NSEvent.flagsChanged` monitor; Esc aborts) → `AudioEngine`
(mic capture → 16 kHz mono Int16 PCM) → `DeepgramService` (URLSession WebSocket to
`/zibi/listen`, which the server pipes to Deepgram). Each key press is its own
`DictationStream` (`beginSession()`), so a press can start while the last one is still
finishing: audio is buffered until the socket opens (`connect(_:token:…)` runs once the login
token is in hand), a failed handshake is retried once, and on key-up `closeStream(_:)` sends
`Finalize` + `CloseStream` *after* the buffered audio and returns as soon as Deepgram's
`from_finalize` result arrives (~0.7 s on production; else when the socket closes, ~0.5 s later;
5 s safety timeout, 15 s if it never opened). Each dictation logs `Dictation timing:` (category
`hotkey`: words ready / AI Polish / pasted, in ms after key-up) and the socket logs
`WebSocket opened in N ms` (category `deepgram`); read them with `log stream --level info`.
Dictation needs sign-in. `DictationStreamTests`
drive it against a local fake server. → optional `LLMService` (`/zibi/polish`: the server's DeepSeek on OpenRouter; no
model or provider on the app side; dictation clean-up sends `"reasoning": false`, which the
server turns into OpenRouter's `reasoning: {enabled: false}` — thinking took ~2.5 s of a ~3.4 s
clean-up — while meeting notes and chat keep it; post-processing:
spelling/grammar/code-mix transliteration/translation) → `TextInjector` (writes to
pasteboard, posts synthetic Cmd+V, then restores the old clipboard).

**State & persistence:**
- `AppState` — the single `ObservableObject` shared everywhere; owns recording state,
  transcript history, and all settings (backed by `UserDefaults`, keys centralized in the
  private `DefaultsKey` enum). Note settings survive reinstalls — reset via
  `defaults delete com.vocalflow.app`.
- `KeychainService` — the sign-in session (old Deepgram/Groq keys may still sit there unused).
  Despite the name it stores them in `UserDefaults`, not the Keychain.
- `MenuBarController` — the `NSStatusItem` menu, recent-transcripts submenu, error surfacing,
  and hosts `SettingsView` (SwiftUI) + `RecordingOverlayController` (waveform overlay).

**Settings UI** — `SettingsView` is a sidebar + pages layout (Wispr-style): the private
`SettingsSection` enum defines the pages (Dictation, Transcription, AI Polish, Corrections,
Dictionary, Permissions, About) with per-section icon/chip-color/subtitle; shared visual
primitives (`VLCard`, `VLField`, button styles, brand colors) live in `Theme.swift` and are
also used by onboarding. The theme is bee colours (warm near-black, cream text, honey
accent; text on honey uses `vlOnAccent`, never white). `BeeMark.swift` draws the original
bee mascot (`BeeMark`, optionally animated), the app icon artwork (`ZibiAppIcon`) and the
template menu-bar icon; `scripts/make-app-icon.swift` renders `Resources/AppIcon.icns` from
that same file (build command in its header). `HiveBackground` is the animated pixel-art
hive (with a faint honeycomb lit under the mouse when given `pointer`) behind the landing
page / setup flow and inside the Home banner; the dashboard and settings pages are plain.
The landing page's mascot is a pixel-art version of the same bee (`PixelBee.swift`, on the
hive's 4-pt grid; `LandingBee` in `LandingView.swift` draws it): it sits on a flower in the
bottom-right corner next to a "Hold ⌥ and talk" bubble (click either to start) and, as the
page scrolls, flies a figure-of-eight down the right margin with a fading dotted trail
(`BeeFlightPath` / `BeeFlight`, pure and tested in `LandingBeeTests`). It replaced a peeking
bee with a tilted paper note, which the user felt looked copied from Kivi and "vibe coded".
Home (`NotesListPage` with no folder) = `HomeBanner` + `QuickAccessRow` (`HomeDashboard.swift`)
above the meetings timeline. The settings window uses a hidden titlebar
(`.fullSizeContentView`), so the sidebar owns the full window height. The **Dictionary**
page is entry-by-entry management (add/edit/favorite/delete) but is a pure UI layer over
the same newline `"key : value"` `focusWords` string — favorites live separately as a
lowercased-key set (`favorite_focus_words`), so `FocusWordsDictionary` parsing and
type-over auto-learn never see UI concerns.

**Focus Words + auto-learn** — `FocusWordsDictionary` holds user-pinned spellings (biased
into Deepgram as keyterms) and `trigger : replacement` expansions. `TypeOverWatcher` uses
the Accessibility API to detect when the user types over a just-dictated word and
auto-learns the corrected spelling. `TypeOverDetector` (in `TypeOverWatcher.swift`) is the
**pure, unit-tested** core: a count-based (not set-based) word diff that ignores a
hard-coded `commonWords` list.

**Meeting notes (Granola-style)** — a second feature next to dictation, in its own main
window (`MainWindowController` → `MainView` timeline / `NoteDetailView`; the app switches
to `.regular` activation while that window is open). `MeetingRecorder` runs two
`MeetingTranscriber` Deepgram streams: mic → "Me", system audio → "Them" via
`SystemAudioCapture` (Core Audio process tap, macOS 14.2+; mic-only below). Without
headphones the mic also hears the other side, so `EchoFilter` (pure, tested; ported to Windows)
drops a "Me" line whose words mostly (≥60%, or an exact match for lines under 3 words) repeat
"Them" lines within ±3 s. "Me" lines wait 6 s before being saved so a late "Them" line can still
catch them. A refused handshake (401/403, which the server also returns when its auth backend
hiccups) is retried 3 times with a fresh token before the stream gives up. On stop,
`NoteEnhancer` (pure, tested prompt/parse) asks the configured LLM for titled Markdown
notes. Storage is **on this Mac only**: `NotesStore` reads and writes
`LocalNotesDatabase` (SQLite at `~/Library/Application Support/VocalFlow/notes.sqlite`).
`ZibiNotesSync` also upserts each note's AI notes (title, times, Markdown; never the transcript,
typed notes or audio) into the signed-in user's `karlo_zibi_notes` on the Subspace Hasura with the
user's own token, so Oplo's MCP can read daily meeting notes. Deleting a note soft-deletes the row
(`deleted_at`). Preferences → "Send AI notes to your account" turns uploads off. Failed work is
queued in `UserDefaults` per account and retried. A note is queued only when it is saved
(new meeting, regenerated notes, edits), so notes made before sync existed go up only once they
are saved again. Zibi writes no other Oplo table. `NotesChat` answers questions over the notes; `CalendarService`
(EventKit), `MeetingNotifier` (calendar reminders + call detection) and
`MeetingIndicatorController` (floating recording pill) back the Granola-style
settings in `AppSettingsView`, which renders inside the main window.

**Account sign-in (gates the main window)** — a port of JetMail's phone sign-in
(zmail_dashboard `components/login-form.tsx` + `lib/auth/goflash.ts`). While signed out or
not set up (`AppState.onboardingCompleted`, which defaults to false), `MainView` shows `OnboardingFlow`: the scrolling `LandingView` → sign in →
Microphone → Accessibility → practice → ready (done steps are skipped); then the
dashboard (`router.route = .home`). Signing out or an ended session goes back to the landing
page. Landing sections animate off `TimelineView`s, not implicit repeat-forever animations
(those didn't start inside the ScrollView). Scroll-linked motion (showcase cards gathering and
drifting, cream panels opening out) reads a section's position with `trackTop` (a
GeometryReader in the named `landingScroll` space), since `scrollTransition`/`visualEffect`
need macOS 14. The Languages section is type (native-script names, a said→typed example), not
chips or marquees: the user found those "vibe coded". `MainWindowController.requireSignIn()` makes
new-note / start-meeting / open-meeting commands (menu bar, calendar notifications) show the
flow instead; stopping a recording never needs an account, but hotkey dictation does (it goes
through Zibi's server): pressing it signed out posts `ZibiBackend.signInNeeded`, which opens
the window. Settings → Profile shows the account and Log out (also at the foot of the
settings sidebar). `SubspaceAuthService` calls Subspace's goFlash actions on
`db.subspace.money` (`authSendOtp` → `authVerifyOtp` → `authRefreshToken` / `logout`, with
`X-Source-App: Zibi` on send/verify). `authSendOtp` needs a Cap captcha token:
`CapCaptcha` runs the official, version-pinned and SRI-checked Cap widget in a 1×1
`WKWebView` (`CapCaptchaHost` must stay in the window or WebKit throttles it).
`AccountManager` stores the session via `KeychainService` and renews the ~15-minute token
on demand (`freshToken()`), at launch and on wake — deliberately not on a timer.
`PhoneCountries` is JetMail's country list and validation rules. Unit tests stub the server
(`AccountSignInTests.swift`); the real OTP + captcha flow can only be checked by signing in.

**Who said what (10+ person calls)** — Deepgram `diarize=true` on the system-audio
stream assigns "Speaker N" names to each line. `TranscriptSegment.speakerName`
(DB column `speaker_name`, migrated) holds it; turns split by name; AI notes and
exports use `label`.

**Auto-update** — `UpdaterManager` wraps Sparkle. The appcast feed and update `.zip` are
self-hosted at `https://www.vocallabs.ai/releases/vocalflow/`; `Info.plist`'s `SUFeedURL`
must match. `make-pkg.sh` regenerates and EdDSA-signs the appcast as part of a release.

## Non-obvious constraints

- **The `.app` bundle is hand-assembled** (`build.sh` / `make-pkg.sh`), not produced by
  Xcode. Sparkle.framework is copied into `Contents/Frameworks/` and found at runtime via
  the `@executable_path/../Frameworks` rpath baked in through `Package.swift`'s linker
  flags. Don't remove that linker setting.
- `make-pkg.sh` is the canonical, re-runnable release pipeline: universal build, inside-out
  signing of embedded Sparkle, notarization (keychain profile `AC_PROFILE_DIALER`, team
  `R65MP66K97`), stapling, zip, appcast generation. Config is overridable via env vars at
  the top of the script.
- `DEPLOY_TARGET` in `make-pkg.sh` must stay in sync with `Package.swift` `platforms` and
  `Info.plist` `LSMinimumSystemVersion`.

## Cross-platform reuse

`DeepgramService`, `LLMService`, `FocusWordsDictionary`, `APIError`, `ZibiBackend`,
`SubspaceAuthService`, `PhoneCountries`, `NoteModels` and `LocalNotesDatabase` are
platform-agnostic (Foundation/AVFoundation/SQLite, no AppKit). `ios/VocalFlow/Shared/` holds
**copies** of them (byte-identical) plus iOS adaptations of `AccountManager`, `CapCaptcha`,
`SignInView`, `Theme`, `BeeMark`, `MeetingTranscriber`, `MeetingRecorder`, `NoteEnhancer`,
`NotesStore` and `ZibiNotesSync` (ios/README.md lists what differs). When you change one of
these on the Mac, update the iOS copy too. Everything else in `Sources/VocalFlow/` is
macOS-only (global hotkey, Cmd+V injection, Accessibility type-over, menu bar, Sparkle,
system-audio capture and mute).

### iOS port (`ios/`)
`ios/VocalFlow.xcodeproj` (checked in; Xcode 16 synchronized folders, membership via
exception sets) has two targets. iOS blocks mic capture inside keyboards, so the **app**
(`ios/VocalFlow/`) records and streams in the background (`DictationController`, one
`DictationStream` per dictation, then AI Polish + Dictionary) and the **keyboard**
(`ios/VocalFlowKeyboard/`: only `KeyboardViewController` + `SharedTranscript`) is a remote
control over an App Group mailbox + Darwin notifications. The app has the same sign-in
(session in the Keychain), Zibi server routing, bee theme, onboarding, and mic-only meeting
notes ("Speaker N" via diarize) synced to `karlo_zibi_notes`. `xcodebuild build` needs the
iOS platform component (not installed here); type-check instead, per target, with
`xcrun --sdk iphonesimulator swiftc -typecheck -target arm64-apple-ios26.2-simulator -swift-version 5 <files>`
(`-application-extension` for the keyboard; file lists in ios/README.md). The keyboard flow,
background recording and captcha can only be checked on a physical iPhone.

### Windows port (`windows/`)
A C#/.NET 8 WPF tray app with the same features in C#: phone sign-in (Cap captcha in
WebView2, session via the DPAPI `CredentialStore`), Zibi server routing (`Core/ZibiBackend`,
`ZIBI_BACKEND_URL` overrides for localhost), per-press dictation streams, bee theme, meeting
notes (mic + WASAPI loopback, "Speaker N" via diarize, SQLite in `%APPDATA%\VocalFlow`) and
`karlo_zibi_notes` sync. It compiles on macOS but can't run here:
`~/.dotnet/dotnet build windows/VocalFlow/VocalFlow.csproj -p:EnableWindowsTargeting=true`
(the .NET 8 SDK is unpacked in `~/.dotnet`). Pure logic is linked into
`windows/VocalFlow.CoreTests` (net8.0), so `~/.dotnet/dotnet test windows/VocalFlow.CoreTests`
runs on the Mac. UI, captcha, audio, hotkey and tray need a Windows PC.
