# Zibi for Windows

A native Windows port of Zibi (formerly VocalFlow): hold a hotkey, speak, release, and your words
are typed into whatever text field has focus. It also takes meeting notes: your mic and your PC's
audio are transcribed live, and Zibi writes titled AI notes when the meeting ends.

This is a **separate C#/.NET 8 (WPF) codebase** that mirrors the macOS Swift app in the repo root.
The two share only their design/spec, not code. Users see "Zibi"; the exe (`VocalFlow.exe`),
namespaces, `%APPDATA%\VocalFlow`, the DPAPI entropy, the single-instance mutex and update asset
names keep the old name so existing installs keep working.

## How it works

1. Sign in with your phone number (a 6-digit code by SMS). There are **no API keys** to enter.
2. Hold the trigger key (default **Right Alt**) and speak. Audio streams to Zibi's server
   (`/zibi/listen`), which passes it to Deepgram, signed with your login token.
3. Release: the words are (optionally) cleaned up by AI Polish (`/zibi/polish`, DeepSeek on Zibi's
   server), then pasted at your cursor. **Esc** while recording cancels.

Dictation, meetings and AI Polish need sign-in. Pressing the hotkey while signed out opens the
sign-in window.

## Requirements

- Windows 10 / 11 (x64)
- [.NET 8 Desktop Runtime](https://dotnet.microsoft.com/download/dotnet/8.0) to run (or the .NET 8 SDK to build)
- [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/) for the
  sign-in security check (built into Windows 11 and most Windows 10 PCs)

## Build & run

```powershell
cd windows/VocalFlow
dotnet build
dotnet run
```

Zibi lives in the **system tray** (the bee). Double-click it to open your notes (or the setup
window if you aren't signed in). Right-click for meeting notes, settings and quit.

```powershell
# Single self-contained .exe (runs without .NET installed)
dotnet publish -c Release -r win-x64 --self-contained true `
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true
```

### Zibi's server

Production is `https://superapi.subspace.money`. To use a local superduperfast server, set
`ZIBI_BACKEND_URL` before starting Zibi (plain `http` is accepted only for `localhost` /
`127.0.0.1`; anything else invalid falls back to production):

```powershell
$env:ZIBI_BACKEND_URL = "http://localhost:3000"; dotnet run
```

Sign-in always uses Subspace's Hasura (`https://db.subspace.money/v1/graphql`).

### Tests

`VocalFlow.CoreTests` (net8.0) links the platform-neutral `Core/*.cs` files, so it runs on Windows,
macOS or Linux. HTTP is stubbed and the dictation tests use a local fake `/zibi/listen`; nothing
calls a live service.

```powershell
dotnet test windows/VocalFlow.CoreTests/VocalFlow.CoreTests.csproj
```

`VocalFlow.Tests` (net8.0-windows) is the older Windows-only project; its TypeOverDetector cases
also run in `VocalFlow.CoreTests`. Code linked into the tests must stay free of WPF/WinForms types.

### App icon

`VocalFlow/Assets/zibi.ico` (exe, window and tray icon) is packed from the Mac app's
`Resources/AppIcon.iconset/*.png`. After the Mac icon changes, run `python3 windows/scripts/make-ico.py`.

## First run

A setup window walks through: **welcome → sign in → microphone check → practice → ready**.

- **Sign in**: pick your country, enter your number, then the 6-digit code (resend after 30 s). An
  invisible captcha (the same pinned, hash-checked Cap widget the Mac app uses) runs in a 1×1
  WebView2 while you type.
- **Microphone check**: Zibi listens briefly and shows a level bar. If it hears nothing, it links to
  Windows **Settings → Privacy → Microphone** (desktop apps must be allowed).
- **Practice**: dictate into a text box to see it work.

Everyone goes through this setup once, including people who used an older version with their
own Deepgram key (the same as the Mac app).

Your session (login + refresh token) is stored **encrypted with Windows DPAPI** in
`%APPDATA%\VocalFlow\credentials.json` (old API keys there are left unused). The login token lasts
~15 minutes and is renewed when needed, at launch and when the PC wakes, never on a timer.
Settings → **Account** shows your name and number and has **Sign out**.

## Meeting notes

Tray → **Start Meeting Notes** (or **Start meeting notes** in the notes window) creates a note and
records two streams: your mic as **Me**, and your PC's audio (WASAPI loopback: Zoom, Meet, Teams…) as
the other side, with Deepgram diarization naming voices **Speaker 1, Speaker 2…**. Stop it from the
tray or the notes window; Zibi then writes AI notes (title, summary, topics, action items).

- Notes and transcripts are stored only on this PC: `%APPDATA%\VocalFlow\notes.sqlite` (same schema
  as the Mac's). Audio is never stored.
- The notes window shows each meeting's AI notes, your own typed notes and the transcript, with
  **Generate / Regenerate notes**, **Copy notes**, **Copy transcript** and **Delete**.
- Settings → **Meetings**: transcribe other participants (system audio), write notes automatically,
  and **Send AI notes to your account**.

**Send AI notes to your account** (on by default) upserts each note's title, meeting times and AI
notes (never the transcript, your typed notes or audio) into your account's `karlo_zibi_notes` row on
Subspace's Hasura, with your own login token, so Oplo can read them. Deleting a note soft-deletes the
row. Failed uploads stay queued (per account, in `settings.json`) and are retried at launch, on wake,
on sign-in and after the next change; signing out or switching accounts drops the queue.

## Architecture: macOS → Windows

| Concern | macOS (Swift) | Windows (C#) |
|---|---|---|
| Server routes / token | `ZibiBackend` | `Core/ZibiBackend` |
| Push-to-talk streams | `DeepgramService` (`DictationStream`) | `Core/DeepgramService` + `Core/DeepgramSocket` (`ClientWebSocket`) |
| AI Polish / notes AI | `LLMService` | `Core/LlmService` |
| Phone sign-in | `SubspaceAuthService`, `PhoneCountries`, `AccountManager` | same names in `Core/` |
| Captcha | `CapCaptcha` (WKWebView) | `UI/CapCaptcha` (WebView2) |
| Setup flow | `OnboardingFlow`, `SignInView` | `UI/OnboardingWindow`, `UI/SignInView` |
| Meeting streams | `MeetingTranscriber`, `MeetingRecorder` | `Core/MeetingTranscriber`, `Services/MeetingRecorder` |
| System audio | `SystemAudioCapture` (Core Audio tap) | `Services/SystemAudioCapture` (WASAPI loopback) |
| Notes storage | `LocalNotesDatabase`, `NotesStore` | `Core/LocalNotesDatabase` (Microsoft.Data.Sqlite), `Core/NotesStore` |
| AI notes | `NoteEnhancer`, `MarkdownView` | `Core/NoteEnhancer`, `Core/MarkdownBlocks`, `UI/MarkdownRenderer` |
| Notes sync | `ZibiNotesSync` | `Core/ZibiNotesSync` |
| App state / settings | `AppState` + `UserDefaults` | `Core/AppState` + `Services/SettingsStore` (JSON) |
| Session storage | `KeychainService` (plain UserDefaults) | `Services/CredentialStore` (DPAPI) |
| Mic capture → 16 kHz mono PCM | `AudioEngine` | `Services/AudioEngine` + `Core/PcmConverter` |
| Global hotkey | `HotkeyManager` (`NSEvent` monitor) | `Services/HotkeyManager` (`WH_KEYBOARD_LL` hook) |
| Text injection | `TextInjector` (Cmd+V) | `Services/TextInjector` (`SendInput` Ctrl+V) |
| Type-over learning | `TypeOverWatcher` (AX) | `Core/TypeOverWatcher` (UI Automation) |
| Tray / menu | `MenuBarController` | `UI/TrayController`, windows via `UI/Shell` |
| Bee theme & mascot | `Theme.swift`, `BeeMark.swift` | `UI/Theme.xaml`, `UI/BeeMark.xaml` |

## Differences from the macOS version

- **Hotkeys** are Windows modifier keys: Right/Left **Alt**, Right/Left **Ctrl** (Right Alt is the
  default, the closest analog to Right Option). On some layouts Right Alt is **AltGr** and also emits
  Left Ctrl; pick Right Ctrl or Left Alt if that interferes.
- **No permission prompts.** Windows needs no Accessibility grant for `SendInput`/hooks; microphone
  access is a system privacy switch (tray → **Microphone Privacy…**).
- **System audio** uses WASAPI loopback, which sends nothing while nothing plays; Zibi fills those
  gaps with silence so both streams keep the same clock.
- **Not ported yet:** calendar integration, meeting-detected notifications, the floating meeting pill,
  chat over notes, folders, the scrolling marketing landing page (a simple welcome screen instead),
  run-at-login and an installer.
- **Feedback sounds** map to Windows system sounds.

## Type-over keyword learning: coverage & limits

After Zibi injects dictated text, it briefly watches the focused field; if you edit a word it
just typed into a close spelling variant (e.g. `Jon` → `John`), the corrected spelling is auto-added
to your **Focus Words** as a spelling lock (which biases Deepgram toward it next time). Re-spelling
the same word updates that entry in place rather than piling up duplicates.

**Where it works.** Anywhere the focused control exposes its text to **UI Automation** — Notepad,
WordPad, standard Win32 edit boxes, most WinUI / WPF / WinForms apps, and many native editors. Focus
is resolved to the text control itself or, if the app focuses a container, its immediate child.

**Where it does *not* work (platform limits, not bugs).**
- **Chromium / Electron apps** — Chrome, Edge, VS Code, Slack, Discord, Teams and other web-view UIs
  render their own text and don't expose it usably to UI Automation.
- **Terminals** and **custom-drawn / canvas editors** — their text isn't published to UIA.
- **Elevated (admin) windows** — a normally-run Zibi can't read into a process running as
  administrator (Windows UIPI). Only run Zibi elevated if you specifically need this.
- This is the same class of limitation as the macOS version, which likewise depends on the
  accessibility layer.

**Behavioral notes.**
- **~2 s settle** — it learns only after you pause editing for about two seconds, so a half-typed
  word (e.g. `Joh`) is never learned.
- **One correction per dictation** — the baseline is captured per injection, so it learns a single
  word swap from each dictated snippet.
- **Conservative on purpose** — only single-word swaps within a small edit distance, length ≥ 3, and
  excluding everyday/common words are learned, to keep Focus Words clean.
- **Privacy** — it only diffs against the words it injected and keeps just the wrong → right pair; it
  never stores or transmits the surrounding field text.
