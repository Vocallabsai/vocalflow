import AVFoundation
import Combine
import UIKit

/// The dictation engine. iOS forbids mic capture inside keyboard extensions, so the app records
/// and the keyboard is a remote control (`SharedTranscript`: App Group mailbox + Darwin pings):
///   1. Keyboard 🎤 → "start" command. Mic still hot from a recent dictation → recording starts
///      here in the background, no app switch. Otherwise the keyboard opens
///      `vocalflow://dictate?host=<bundle id>`, the app starts recording and bounces back.
///   2. Mic → `DeepgramService` (`/panda/listen` on AgentPanda's server, signed with the account's login
///      token), one `DictationStream` per dictation: audio is buffered until the socket opens.
///   3. Keyboard ✓ → the stream is closed, the words are polished on AgentPanda's server if any AI
///      Polish step is on (`/panda/polish`; on failure the raw words are used), the Dictionary is
///      applied, and the text goes to the keyboard, which inserts it.
@MainActor
final class DictationController: ObservableObject {
    enum Phase {
        case starting, recording, transcribing, done
        case failed(String)
    }

    @Published var isActive = false
    @Published var phase: Phase = .starting
    @Published var liveText = ""
    @Published var finalText = ""
    /// True when we auto-returned to the host app — recording continues in the background and
    /// the keyboard is the primary UI.
    @Published var runningInBackground = false
    /// The mic is held open so the next dictation can start instantly from the keyboard.
    @Published private(set) var micHot = false
    @Published private(set) var lastDictationAt: Date?

    static let signedOutMessage = "Open AgentPanda and sign in."
    static let meetingMessage = "AgentPanda is recording a meeting."
    static let nothingHeardMessage = "Nothing heard — try again."

    /// Set by the app: true while a meeting is recording (it owns the microphone then).
    var isMeetingRecording: () -> Bool = { false }

    private let settings: AppSettings
    private let account: AccountManager
    private let mic = MicCapture()
    private let deepgram = DeepgramService()
    private let llm = LLMService()
    private let level = LevelMeter()
    private var commandObserver: DarwinObserver?
    private var returnURL: URL?
    private var stayInApp = false

    /// The dictation in progress. An earlier one may still be finishing (server, AI Polish):
    /// it still delivers its text, but only the latest one owns the phase and the shared state.
    private var activeStream: DictationStream?
    /// The server connection failed during this dictation (shown if no words came through).
    private var connectionError: String?
    /// Shown on the keyboard while the words are being finished ("Polishing…").
    private var transcribingMessage = ""

    /// Rewrites the shared state while busy (recording: every 0.15 s with the live words and mic
    /// level; finishing: every 2 s). The keyboard treats a silent state as a dead app.
    private var stateTimer: Timer?
    private var keepAliveTimer: Timer?
    private static let keepAliveSeconds: TimeInterval = 180
    private static let model = "nova-3-general"
    private static let language = "en-US"

    init(settings: AppSettings, account: AccountManager) {
        self.settings = settings
        self.account = account
        // The keyboard is waiting: don't let one polish call hold it for the default 90 s.
        llm.requestTimeout = 15

        deepgram.onPartialTranscript = { [weak self] text in
            guard let self, case .recording = self.phase, !text.isEmpty else { return }
            self.liveText = text
        }
        deepgram.onConnectionError = { [weak self] message in
            self?.connectionFailed(message)
        }
        // Commands from the keyboard, delivered foreground OR background.
        commandObserver = DarwinObserver(name: SharedTranscript.commandNote) { [weak self] in
            guard let self, let command = SharedTranscript.takeCommand() else { return }
            switch command {
            case "start":  self.startFromKeyboard()
            case "stop":   self.finish()
            case "cancel": self.cancel()
            default: break
            }
        }
    }

    // MARK: - Starting

    /// 🎤 tapped on the keyboard. Hot mic → start instantly in the background (no app switch).
    /// Cold + we happen to be in front → normal start. Cold + in the background → nothing; the
    /// keyboard times out and opens the app via URL.
    private func startFromKeyboard() {
        if case .recording = phase { return }   // already going
        if isMeetingRecording() {
            fail(Self.meetingMessage)
            return
        }
        // The hot mic was stopped behind our back (e.g. a phone call took the audio session).
        if micHot && !mic.isRunning { coolDown() }
        if micHot {
            guard account.isSignedIn else {
                fail(Self.signedOutMessage)
                return
            }
            startHotDictation()
        } else if UIApplication.shared.applicationState == .active {
            begin(returnToHost: nil)
        }
    }

    private func startHotDictation() {
        keepAliveTimer?.invalidate()
        isActive = true
        runningInBackground = true
        resetForNewDictation()
        openStream()
        phase = .recording
        SharedTranscript.writeState(.recording)
        startStateHeartbeat()
    }

    /// Bundle-id → URL-scheme map for bouncing back to where the user was dictating. Unknown
    /// hosts fall back to the manual ‹ back link.
    private static let returnSchemes: [String: String] = [
        "com.apple.MobileSMS": "sms:",
        "com.apple.mobilemail": "message:",
        "com.apple.mobilenotes": "mobilenotes:",
        "net.whatsapp.WhatsApp": "whatsapp://",
        "com.tinyspeck.chatlyio": "slack://",
        "ph.telegra.Telegraph": "tg://",
        "com.burbn.instagram": "instagram://",
        "com.google.chrome.ios": "googlechrome://",
        "com.hammerandchisel.discord": "discord://",
        "com.google.Gmail": "googlegmail://",
    ]

    /// The keyboard opened `vocalflow://dictate` (or Try again): start in front, then bounce back.
    func begin(returnToHost host: String?) {
        returnURL = host.flatMap { Self.returnSchemes[$0] }.flatMap { URL(string: $0) }
        // Dictating into a field inside AgentPanda itself: don't leave the app.
        stayInApp = host != nil && host == Bundle.main.bundleIdentifier
        if isMeetingRecording() {
            isActive = true
            runningInBackground = false
            fail(Self.meetingMessage)
            return
        }
        guard account.isSignedIn else {
            // The app is in front and shows its sign-in screen; the keyboard says why.
            SharedTranscript.writeState(.failed, message: Self.signedOutMessage)
            isActive = false
            return
        }
        isActive = true
        runningInBackground = false
        phase = .starting
        resetForNewDictation()
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard granted else {
                    self.fail("Microphone is off for AgentPanda. Turn it on in Settings → AgentPanda.")
                    return
                }
                self.startRecording()
            }
        }
    }

    private func startRecording() {
        let stream = openStream()
        do {
            try mic.start()
        } catch {
            deepgram.cancel(stream)
            activeStream = nil
            fail(error.localizedDescription)
            return
        }
        phase = .recording
        SharedTranscript.writeState(.recording)
        startStateHeartbeat()
        if !stayInApp { bounceBack() }
    }

    private func resetForNewDictation() {
        liveText = ""
        finalText = ""
        connectionError = nil
        transcribingMessage = ""
        level.value = 0
    }

    /// A new stream for this dictation: audio is kept from now on and sent once the socket
    /// (through AgentPanda's server, signed with the account's login token) opens.
    @discardableResult
    private func openStream() -> DictationStream {
        let deepgram = self.deepgram
        let stream = deepgram.beginSession()
        activeStream = stream
        let keyterms = settings.focusWordTerms
        Task { [weak self] in
            guard let token = await self?.account.freshToken() else {
                deepgram.cancel(stream)
                if let self, self.activeStream === stream { self.fail(Self.signedOutMessage) }
                return
            }
            deepgram.connect(stream, token: token, model: Self.model, language: Self.language, keyterms: keyterms)
        }
        mic.onBuffer = Self.audioHandler(deepgram: deepgram, stream: stream, level: level)
        return stream
    }

    /// Runs on the audio thread: built outside the main actor on purpose.
    private nonisolated static func audioHandler(deepgram: DeepgramService, stream: DictationStream,
                                                 level: LevelMeter) -> (AVAudioPCMBuffer, AVAudioFormat) -> Void {
        { buffer, _ in
            deepgram.sendAudio(buffer, to: stream)
            level.value = rmsLevel(buffer)
        }
    }

    /// Cheap RMS over a strided sample of the buffer (runs on the audio thread).
    private nonisolated static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.int16ChannelData?[0] else { return 0 }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var sum = 0.0, count = 0
        var i = 0
        while i < frames {
            let v = Double(channel[i]) / 32768
            sum += v * v
            count += 1
            i += 8
        }
        return (sum / Double(max(count, 1))).squareRoot()
    }

    /// Hop straight back to whatever app the user was typing in. The audio session keeps running
    /// thanks to UIBackgroundModes=audio; the keyboard takes over as the UI.
    private func bounceBack() {
        // Give the session a beat to be fully established before backgrounding.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, case .recording = self.phase else { return }
            self.runningInBackground = true
            // The `suspend` selector backgrounds us and iOS resumes the previous app — universal,
            // no host-app detection needed. (Private API: an App Store build would lead with the
            // URL-scheme map and keep this as fallback.)
            let suspend = NSSelectorFromString("suspend")
            if UIApplication.shared.responds(to: suspend) {
                UIApplication.shared.perform(suspend)
            } else if let url = self.returnURL {
                UIApplication.shared.open(url)
            }
        }
    }

    // MARK: - Finishing

    /// ✓ on the keyboard (or Done in the app): close the stream, polish, hand the text over.
    func finish() {
        guard case .recording = phase, let stream = activeStream else { return }
        phase = .transcribing
        transcribingMessage = ""
        SharedTranscript.writeState(.transcribing)
        startStateHeartbeat()
        // Stop streaming but keep the engine + session hot so the next dictation can start
        // instantly from the keyboard (keep-alive window).
        mic.onBuffer = nil
        // Safety net in case iOS reevaluates our background rights while we finish.
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "finish-dictation")
        Task { [weak self] in
            defer { UIApplication.shared.endBackgroundTask(bgTask) }
            guard let self else { return }
            // Waits for the server too: words buffered before the socket opened still arrive.
            let raw = await self.deepgram.closeStream(stream)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                guard self.activeStream === stream else { return }
                self.activeStream = nil
                self.fail(self.connectionError ?? Self.nothingHeardMessage,
                          keepMicHot: self.connectionError == nil)
                return
            }
            let text = await self.polish(raw, stream: stream)
            // Always deliver: the user dictated it, even if a newer dictation started meanwhile.
            SharedTranscript.post(text)
            guard self.activeStream === stream else { return }
            self.activeStream = nil
            self.stopStateHeartbeat()
            self.finalText = text
            self.lastDictationAt = Date()
            SharedTranscript.writeState(.done)
            self.phase = .done
            self.startKeepAlive()
            // If the keyboard drove this, our work is done — go idle so the next start is clean.
            if self.runningInBackground { self.isActive = false }
        }
    }

    /// AI Polish on AgentPanda's server when any step is on (raw words if it fails), then the
    /// Dictionary's expansions — the same order as the Mac.
    private func polish(_ raw: String, stream: DictationStream) async -> String {
        let options = settings.polishOptions
        var text = raw
        if options.hasAnyStep && account.isSignedIn {
            if activeStream === stream {
                transcribingMessage = "Polishing…"
                SharedTranscript.writeState(.transcribing, message: transcribingMessage)
            }
            do {
                text = try await llm.processText(raw, options: options)
            } catch let error as APIError {
                NSLog("[dictation] AI Polish failed, sending the raw words: %@", error.userMessage)
            } catch {
                NSLog("[dictation] AI Polish failed, sending the raw words: %@", error.localizedDescription)
            }
        }
        return FocusWordsDictionary.apply(settings.focusWords, to: text)
    }

    /// AgentPanda's server couldn't be reached, or dropped mid-recording. No more audio can reach this
    /// stream, so finish now with the words so far (or show the problem if there are none).
    private func connectionFailed(_ message: String) {
        guard activeStream != nil else { return }
        connectionError = message
        if case .recording = phase { finish() }
    }

    // MARK: - Keep-alive, cancel, failure

    private func startKeepAlive() {
        // Only meaningful while the mic is actually open (and not handed to a meeting).
        guard mic.isRunning, !isMeetingRecording() else {
            coolDown()
            return
        }
        micHot = true
        keepAliveTimer?.invalidate()
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: Self.keepAliveSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.coolDown() }
        }
    }

    /// Fully release the microphone (ends the mic indicator; the next dictation needs the app
    /// switch again).
    func coolDown() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
        micHot = false
        mic.onBuffer = nil
        if mic.isRunning { mic.stop() }
    }

    /// A meeting is starting: it takes the microphone, so end any dictation and the hot mic.
    func releaseMicForMeeting() {
        if activeStream != nil, case .recording = phase { cancel() }
        coolDown()
    }

    func cancel() {
        stopStateHeartbeat()
        if let stream = activeStream { deepgram.cancel(stream) }
        activeStream = nil
        coolDown()
        SharedTranscript.clearState()
        isActive = false
        runningInBackground = false
    }

    func retry() { begin(returnToHost: nil) }

    /// Ends the dictation with a message for the keyboard (and the app, when it's in front).
    private func fail(_ message: String, keepMicHot: Bool = false) {
        stopStateHeartbeat()
        if let stream = activeStream {
            deepgram.cancel(stream)
            activeStream = nil
        }
        if keepMicHot { startKeepAlive() } else { coolDown() }
        phase = .failed(message)
        SharedTranscript.writeState(.failed, message: message)
        // Driven from the keyboard: the keyboard shows it, nothing to show here.
        if runningInBackground { isActive = false }
    }

    // MARK: - Shared state heartbeat

    private func startStateHeartbeat() {
        stateTimer?.invalidate()
        let recording: Bool
        if case .recording = phase { recording = true } else { recording = false }
        stateTimer = Timer.scheduledTimer(withTimeInterval: recording ? 0.15 : 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch self.phase {
                case .recording:
                    SharedTranscript.writeState(.recording, partial: self.liveText, level: self.level.value)
                case .transcribing:
                    SharedTranscript.writeState(.transcribing, message: self.transcribingMessage)
                default:
                    break
                }
            }
        }
    }

    private func stopStateHeartbeat() {
        stateTimer?.invalidate()
        stateTimer = nil
    }
}

/// The latest mic level, written on the audio thread and read by the heartbeat.
final class LevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0.0
    var value: Double {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}
