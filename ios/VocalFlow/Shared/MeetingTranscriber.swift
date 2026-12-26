import Foundation
import AVFoundation
import os.log

private let mtLogger = Logger(subsystem: "com.vocalflow.app", category: "meeting")

/// One long-lived Deepgram live-transcription stream for a meeting — one instance
/// per audio source (mic = "Me", system audio = "Them").
///
/// Differs from `DeepgramService` (push-to-talk dictation, shared with iOS) in that
/// it runs for an hour+, reports timestamped final segments, sends KeepAlives, and
/// transparently reconnects if the socket drops mid-meeting.
final class MeetingTranscriber: NSObject, URLSessionWebSocketDelegate {
    struct Options {
        var model: String
        /// Ask Deepgram to tell voices apart (the other side of a call: many people, one stream).
        var diarize: Bool = false
        var language: String
        var keyterms: [String]
        /// Languages the user speaks, for "multi" (see `DeepgramService.languageHintItems`).
        var languageHints: [String] = []
    }

    let label: String
    /// Latest interim (not yet final) text for the current utterance. Main queue.
    var onInterim: ((String) -> Void)?
    /// A finalized utterance with start/end seconds since `sessionStart`, Deepgram's speaker number
    /// when diarizing (0-based), and which connection it came over (1, 2, … — Deepgram numbers
    /// speakers afresh on every connection, so speaker 0 before a reconnect needn't be speaker 0
    /// after it). Main queue.
    var onFinal: ((_ text: String, _ start: Double, _ end: Double, _ speaker: Int?, _ connection: Int) -> Void)?
    /// Connection problems worth surfacing in the UI. Main queue.
    var onError: ((String) -> Void)?

    private let options: Options
    private var sessionStart = Date()
    private var urlSession: URLSession!
    private var task: URLSessionWebSocketTask?
    /// Seconds between `sessionStart` and when the current socket began receiving
    /// audio. Deepgram timestamps restart at 0 on every connection.
    private var connectionOffset: Double = 0
    /// Counts connections, for `onFinal`.
    private var connectionNumber = 0

    private let lock = NSLock()
    private var isSocketOpen = false
    private var pendingFrames: [Data] = []
    private var pendingBytes = 0
    /// Buffer up to ~30 s of 16 kHz mono Int16 audio while (re)connecting.
    private static let maxBufferedBytes = 16_000 * 2 * 30

    private var isActive = false
    private var isFinishing = false
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var keepAliveTimer: DispatchSourceTimer?
    private var reconnectAttempts = 0
    private var reconnectPending = false
    /// Handshakes the server refused in a row (401/403). Its sign-in check also answers 401 when it
    /// can't reach the auth backend for a moment, so a meeting retries with a fresh login token before
    /// giving up; audio keeps buffering meanwhile. Reset when a socket opens.
    private var authFailures = 0
    private static let maxAuthRetries = 3

    private static let maxKeyterms = 100
    /// AgentPanda's server: it holds the Deepgram key and passes the socket through to Deepgram.
    private let backend: PandaBackend

    init(label: String, options: Options, backend: PandaBackend = .shared) {
        self.label = label
        self.options = options
        self.backend = backend
        super.init()
        urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    // MARK: - Lifecycle

    func start(sessionStart: Date) {
        self.sessionStart = sessionStart
        isActive = true
        isFinishing = false
        connect()
        startKeepAlive()
    }

    /// Ask Deepgram to flush remaining audio as final results, then close.
    /// Returns once the socket closes or after a timeout.
    func finish() async {
        guard isActive else { return }
        isFinishing = true
        stopKeepAlive()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            finishContinuation = continuation
            let open = isSocketOpen
            lock.unlock()

            if open, let task {
                task.send(.string(#"{"type":"CloseStream"}"#)) { _ in }
            } else {
                completeFinish()
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.completeFinish()
            }
        }
    }

    /// Tear down immediately without waiting for final results.
    func cancel() {
        isActive = false
        stopKeepAlive()
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        completeFinish()
    }

    private func completeFinish() {
        lock.lock()
        let continuation = finishContinuation
        finishContinuation = nil
        isSocketOpen = false
        pendingFrames.removeAll()
        pendingBytes = 0
        lock.unlock()
        guard let continuation else { return }
        isActive = false
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        continuation.resume()
    }

    // MARK: - Audio

    /// Accepts 16 kHz mono Int16 buffers (the format AudioEngine / SystemAudioCapture emit).
    func send(_ buffer: AVAudioPCMBuffer) {
        guard isActive, !isFinishing, let channel = buffer.int16ChannelData else { return }
        let data = Data(bytes: channel[0], count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
        guard !data.isEmpty else { return }

        lock.lock()
        let open = isSocketOpen
        if !open {
            pendingFrames.append(data)
            pendingBytes += data.count
            while pendingBytes > Self.maxBufferedBytes, !pendingFrames.isEmpty {
                pendingBytes -= pendingFrames.removeFirst().count
            }
        }
        let currentTask = task
        lock.unlock()

        if open { currentTask?.send(.data(data)) { _ in } }
    }

    // MARK: - Connection

    /// (Re)connects through AgentPanda's server with a fresh login token — a meeting outlives one
    /// token, so every reconnect asks for it again. Audio keeps buffering meanwhile.
    private func connect() {
        Task { [weak self] in
            guard let self else { return }
            guard let token = await self.backend.token() else {
                mtLogger.error("[\(self.label, privacy: .public)] no login token; not connecting")
                DispatchQueue.main.async { [weak self] in self?.onError?("Sign in to AgentPanda to transcribe meetings.") }
                return
            }
            // The meeting may have ended while the token was fetched.
            guard self.isActive, !self.isFinishing else { return }
            self.openSocket(token: token)
        }
    }

    private func openSocket(token: String) {
        guard var components = URLComponents(url: backend.listenURL, resolvingAgainstBaseURL: false) else { return }
        var items = [
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "model", value: options.model),
            URLQueryItem(name: "language", value: options.language),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "interim_results", value: "true"),
            // Finalize after 500 ms of silence → roughly sentence-sized segments.
            URLQueryItem(name: "endpointing", value: "500"),
        ]
        if options.diarize { items.append(URLQueryItem(name: "diarize", value: "true")) }
        items += DeepgramService.languageHintItems(model: options.model, language: options.language,
                                                   hints: options.languageHints)
        // Same gate as DeepgramService: keyterms are only confirmed on Nova-3 + English.
        if options.model.hasPrefix("nova-3") && options.language.hasPrefix("en") {
            for term in options.keyterms.prefix(Self.maxKeyterms) {
                let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { items.append(URLQueryItem(name: "keyterm", value: trimmed)) }
            }
        }
        components.queryItems = items
        guard let url = components.url else { return }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30

        let newTask = urlSession.webSocketTask(with: request)
        lock.lock()
        let oldTask = task
        task = newTask
        isSocketOpen = false
        lock.unlock()
        oldTask?.cancel(with: .goingAway, reason: nil)
        connectionOffset = Date().timeIntervalSince(sessionStart)
        connectionNumber += 1
        newTask.resume()
        mtLogger.info("[\(self.label, privacy: .public)] connecting (offset \(self.connectionOffset, format: .fixed(precision: 1))s)")
        receive(on: newTask)
    }

    private func scheduleReconnect(reason: String) {
        guard isActive, !isFinishing else { return }
        // A single drop can be reported by receive(), didClose and didComplete —
        // only the first one schedules a reconnect.
        lock.lock()
        if reconnectPending { lock.unlock(); return }
        reconnectPending = true
        lock.unlock()
        reconnectAttempts += 1
        let delay = min(10.0, 1.0 * Double(reconnectAttempts))
        mtLogger.error("[\(self.label, privacy: .public)] stream dropped (\(reason, privacy: .public)); reconnecting in \(delay)s")
        if reconnectAttempts == 3 {
            let message = "Transcription connection is unstable (\(label)). Retrying…"
            DispatchQueue.main.async { [weak self] in self?.onError?(message) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.reconnectPending = false; self.lock.unlock()
            guard self.isActive, !self.isFinishing else { return }
            self.connect()
        }
    }

    private func receive(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self, socket === self.task else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message { self.handle(text) }
                self.receive(on: socket)
            case .failure(let error):
                if self.isFinishing {
                    self.completeFinish()
                } else {
                    self.lock.lock(); self.isSocketOpen = false; self.lock.unlock()
                    self.scheduleReconnect(reason: error.localizedDescription)
                }
            }
        }
    }

    /// The speaker who said most of the words (diarization), or nil when Deepgram gave none.
    static func mainSpeaker(_ words: [LiveMessage.Word]) -> Int? {
        var counts: [Int: Int] = [:]
        for word in words { if let speaker = word.speaker { counts[speaker, default: 0] += 1 } }
        return counts.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key
    }

    private func handle(_ json: String) {
        guard let data = json.data(using: .utf8),
              let message = try? JSONDecoder().decode(LiveMessage.self, from: data),
              message.type == nil || message.type == "Results" else { return }
        let transcript = message.channel?.alternatives?.first?.transcript?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if message.isFinal == true {
            let start = connectionOffset + (message.start ?? 0)
            let end = start + (message.duration ?? 0)
            let speaker = Self.mainSpeaker(message.channel?.alternatives?.first?.words ?? [])
            let connection = connectionNumber
            DispatchQueue.main.async { [weak self] in
                self?.onInterim?("")
                if !transcript.isEmpty { self?.onFinal?(transcript, start, end, speaker, connection) }
            }
        } else {
            DispatchQueue.main.async { [weak self] in self?.onInterim?(transcript) }
        }
    }

    // MARK: - KeepAlive

    /// Deepgram closes a stream after ~10 s without audio. Audio normally flows
    /// continuously, but a stalled device shouldn't kill an hour-long meeting.
    private func startKeepAlive() {
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let open = self.isSocketOpen
            let socket = self.task
            self.lock.unlock()
            if open { socket?.send(.string(#"{"type":"KeepAlive"}"#)) { _ in } }
        }
        timer.resume()
        keepAliveTimer = timer
    }

    private func stopKeepAlive() {
        keepAliveTimer?.cancel()
        keepAliveTimer = nil
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        lock.lock()
        guard webSocketTask === task else { lock.unlock(); return }
        let frames = pendingFrames
        pendingFrames.removeAll()
        pendingBytes = 0
        isSocketOpen = true
        lock.unlock()
        reconnectAttempts = 0
        authFailures = 0
        mtLogger.info("[\(self.label, privacy: .public)] stream open, flushing \(frames.count) buffered frames")
        for frame in frames { webSocketTask.send(.data(frame)) { _ in } }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === task else { return }
        if isFinishing {
            completeFinish()
        } else {
            lock.lock(); isSocketOpen = false; lock.unlock()
            let why = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "code \(closeCode.rawValue)"
            if why == Self.dailyLimitReason { stopForDailyLimit(); return }
            scheduleReconnect(reason: why)
        }
    }

    /// What the server says when it closes a stream because the user's day of streaming is used up.
    private static let dailyLimitReason = "daily limit reached"

    /// The day's streaming time is used up: reconnecting would only be refused until midnight.
    private func stopForDailyLimit() {
        lock.lock(); isSocketOpen = false; lock.unlock()
        isActive = false
        stopKeepAlive()
        NotificationCenter.default.post(name: PandaBackend.dailyLimitReached, object: nil)
        mtLogger.error("[\(self.label, privacy: .public)] daily limit reached; not reconnecting")
        DispatchQueue.main.async { [weak self] in
            self?.onError?("Today's AgentPanda transcription time is used up, so this meeting stopped transcribing. It resets at midnight (India time).")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Handshake failures (bad key, network down) land here, not in receive().
        guard let error, task === self.task, !isFinishing else { return }
        if PandaBackend.isDailyLimit(task.response) {
            stopForDailyLimit()
            return
        }
        if let http = task.response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            authFailures += 1
            if authFailures <= Self.maxAuthRetries {
                lock.lock(); isSocketOpen = false; lock.unlock()
                mtLogger.error("[\(self.label, privacy: .public)] server refused the session (HTTP \(http.statusCode)); retry \(self.authFailures) of \(Self.maxAuthRetries)")
                scheduleReconnect(reason: "HTTP \(http.statusCode)")
                return
            }
            isActive = false
            stopKeepAlive()
            DispatchQueue.main.async { [weak self] in
                self?.onError?("AgentPanda's transcription server rejected the session. Please sign in again.")
            }
            return
        }
        lock.lock(); isSocketOpen = false; lock.unlock()
        scheduleReconnect(reason: error.localizedDescription)
    }
}

struct LiveMessage: Decodable {
    let type: String?
    let channel: Channel?
    let isFinal: Bool?
    let start: Double?
    let duration: Double?

    struct Channel: Decodable { let alternatives: [Alternative]? }
    struct Alternative: Decodable { let transcript: String?; let words: [Word]? }
    struct Word: Decodable { let speaker: Int? }

    enum CodingKeys: String, CodingKey {
        case type, channel, start, duration
        case isFinal = "is_final"
    }
}
