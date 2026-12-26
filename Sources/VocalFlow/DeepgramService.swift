import Foundation
import AVFoundation
import os.log

private let dgLogger = Logger(subsystem: "com.vocalflow.app", category: "deepgram")

// MARK: - Public model type

struct DeepgramModel: Identifiable, Hashable {
    let canonicalName: String
    let displayName: String
    let languages: [String]
    var id: String { canonicalName }
}

// MARK: - One dictation

/// One hotkey press: its socket, the audio captured before the socket opened, and its words.
/// A new press gets a new stream while the last one may still be finishing, so neither loses
/// the other's words. All state is guarded by `DeepgramService.lock`.
final class DictationStream {
    fileprivate var request: URLRequest?
    fileprivate var task: URLSessionWebSocketTask?
    fileprivate var attempts = 0
    /// When the current attempt started opening, for the "opened in N ms" log.
    fileprivate var openStartedAt = Date()
    fileprivate var isOpen = false
    /// The server couldn't be reached (after a retry), or the socket dropped mid-recording.
    fileprivate var gaveUp = false
    fileprivate var pendingFrames: [Data] = []
    fileprivate var pendingBytes = 0
    fileprivate var accumulated = ""
    fileprivate var interim = ""
    /// The key was released: no more audio, deliver the words once Deepgram is done.
    fileprivate var closeRequested = false
    fileprivate var finished = false
    fileprivate var onFinal: ((String) -> Void)?
    fileprivate var timeout: DispatchWorkItem?
    /// When the key went down, for `onStreamEnded`.
    fileprivate let createdAt = Date()

    fileprivate var liveText: String {
        [accumulated, interim].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

// MARK: - Service

class DeepgramService: NSObject, URLSessionWebSocketDelegate {
    /// AgentPanda's server: it holds the Deepgram key and passes the socket through to Deepgram.
    private let backend: PandaBackend

    /// Fired whenever the live transcript changes (interim or final). Always called on the main queue.
    /// The string is the running transcript from the start of the current session, including the
    /// latest interim guess, so it's safe to bind directly to UI state.
    var onPartialTranscript: ((String) -> Void)?

    /// A dictation couldn't reach AgentPanda's server (even after a retry), or lost it mid-recording.
    /// Called on the main queue with a message for the user.
    var onConnectionError: ((String) -> Void)?

    /// A dictation ended (delivered or cancelled), with how long it lasted from `beginSession`.
    /// Called on the main queue; the Mac's usage meter adds it to today's streaming time.
    var onStreamEnded: ((TimeInterval) -> Void)?

    private var session: URLSession!
    private let lock = NSLock()
    /// The latest press: the one whose live text the overlay shows.
    private var current: DictationStream?
    /// Open sockets, for the delegate callbacks.
    private var streamsByTask: [Int: DictationStream] = [:]

    /// Audio kept while the socket opens. Capped (~60 s of 16-kHz mono Int16) so a stuck
    /// handshake can't grow it without bound.
    private static let maxBufferedBytes = 16_000 * 2 * 60
    /// One retry: a failed handshake is usually the server's sign-in check timing out.
    static let maxAttempts = 2
    private static let retryDelay: TimeInterval = 0.4
    /// After the key is released and the close signal is sent. Deepgram normally sends its last
    /// words and closes within a second; this only guards against a hung socket.
    static var finishTimeout: TimeInterval = 5
    /// After the key is released while the socket is still opening (token, sign-in check, retry).
    static var connectTimeout: TimeInterval = 15
    /// Sent together at key-up, after the buffered audio. `Finalize` makes Deepgram mark the result
    /// for the last of the audio `from_finalize`, which is delivered at once (~0.7 s on production);
    /// `CloseStream` then ends the socket (~0.5 s later), the fallback if that mark never comes.
    private static let finalizeMessage = #"{"type":"Finalize"}"#
    private static let closeMessage = #"{"type":"CloseStream"}"#

    init(backend: PandaBackend = .shared) {
        self.backend = backend
        super.init()
        session = URLSession(
            configuration: .default,
            delegate: self,
            delegateQueue: nil
        )
    }

    /// Deepgram caps keyterm prompting at 500 tokens per request; keep well under that and avoid
    /// an oversized query string by sending at most this many terms.
    private static let maxKeyterms = 100

    // MARK: - Dictation

    /// Starts a dictation (a key press): audio sent to the returned stream is kept until its
    /// socket opens, so capture can begin before the login token is even in hand.
    @discardableResult
    func beginSession() -> DictationStream {
        let stream = DictationStream()
        // The last press keeps finishing on its own (`HotkeyManager` closes or cancels every one).
        lock.lock()
        current = stream
        lock.unlock()
        emit("")
        return stream
    }

    /// Deepgram's Nova-3 "multi" sometimes hears Hindi or Hinglish as another language (Telugu,
    /// Kannada, Spanish…). `language_hint` (repeatable; Nova-3 + multi only) biases detection
    /// towards the languages the user actually speaks without forbidding others. Only codes from
    /// `AppState.hintableLanguages`: an unknown code makes Deepgram refuse the connection.
    static func languageHintItems(model: String, language: String, hints: [String]) -> [URLQueryItem] {
        guard model.hasPrefix("nova-3"), language == "multi" else { return [] }
        var seen = Set<String>()
        return hints.filter { seen.insert($0).inserted }.map { URLQueryItem(name: "language_hint", value: $0) }
    }

    /// Opens the stream's socket through AgentPanda's server (`/panda/listen`), signed with the user's
    /// login token. Audio sent since `beginSession()` is flushed once it opens.
    func connect(_ stream: DictationStream, token: String, model: String, language: String, keyterms: [String] = [],
                 languageHints: [String] = []) {
        guard !token.isEmpty else { cancel(stream); return }

        guard var components = URLComponents(url: backend.listenURL, resolvingAgainstBaseURL: false) else {
            preconditionFailure("Invalid listen URL")
        }
        var queryItems = [
            URLQueryItem(name: "encoding",        value: "linear16"),
            URLQueryItem(name: "sample_rate",     value: "16000"),
            URLQueryItem(name: "channels",        value: "1"),
            URLQueryItem(name: "model",           value: model),
            URLQueryItem(name: "language",        value: language),
            URLQueryItem(name: "punctuate",       value: "true"),
            URLQueryItem(name: "interim_results", value: "true"),
        ]

        // Keyterm prompting biases recognition toward the user's focus words. Gate strictly on
        // Nova-3 + English (our default, and the config we've confirmed accepts the param): this
        // query rides the same handshake all dictation depends on, so an unsupported param would
        // 400 and break every recording. The LLM glossary still corrects spelling for every other
        // model/language, so a tight gate costs only the recognition boost, never the feature.
        if model.hasPrefix("nova-3") && language.hasPrefix("en") {
            for term in keyterms.prefix(Self.maxKeyterms) {
                let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                queryItems.append(URLQueryItem(name: "keyterm", value: trimmed))
            }
        }
        queryItems += Self.languageHintItems(model: model, language: language, hints: languageHints)
        components.queryItems = queryItems

        guard let url = components.url else {
            preconditionFailure("Failed to build Deepgram listen URL from components")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30

        lock.lock()
        let live = !stream.finished
        if live { stream.request = request }
        lock.unlock()
        guard live else { return } // cancelled while the token was fetched
        dgLogger.info("WebSocket connecting (model=\(model), language=\(language))")
        open(stream)
    }

    /// Sends a captured buffer to the stream, or keeps it until the socket opens.
    func sendAudio(_ buffer: AVAudioPCMBuffer, to stream: DictationStream) {
        guard let channelData = buffer.int16ChannelData else { return }
        let data = Data(bytes: channelData[0], count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)

        lock.lock()
        defer { lock.unlock() }
        // After the key is released nothing may follow the close signal.
        guard !stream.finished, !stream.closeRequested, !stream.gaveUp else { return }
        if stream.isOpen, let task = stream.task {
            // Sent under the lock so audio stays in order with the flush in `didOpen`.
            task.send(.data(data)) { _ in }
        } else {
            stream.pendingFrames.append(data)
            stream.pendingBytes += data.count
            while stream.pendingBytes > Self.maxBufferedBytes, !stream.pendingFrames.isEmpty {
                stream.pendingBytes -= stream.pendingFrames.removeFirst().count
            }
        }
    }

    /// The key was released: returns the stream's words once Deepgram has transcribed all of
    /// its audio — including audio still buffered because the socket hasn't opened yet.
    func closeStream(_ stream: DictationStream) async -> String {
        await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            lock.lock()
            guard !stream.finished else {
                lock.unlock()
                continuation.resume(returning: "")
                return
            }
            stream.onFinal = { continuation.resume(returning: $0) }
            stream.closeRequested = true
            let gaveUp = stream.gaveUp
            var closeSent = false
            if stream.isOpen, let task = stream.task {
                task.send(.string(Self.finalizeMessage)) { _ in }
                task.send(.string(Self.closeMessage)) { _ in }
                closeSent = true
            }
            lock.unlock()

            if gaveUp {
                finish(stream)
            } else {
                // Not open yet: the close signal follows the buffered audio in `didOpen`.
                scheduleTimeout(stream, after: closeSent ? Self.finishTimeout : Self.connectTimeout)
            }
        }
    }

    /// Ends a dictation without its words (Esc, a mic failure, signed out). A `closeStream`
    /// still waiting on it returns "".
    func cancel(_ stream: DictationStream) {
        lock.lock()
        let isCurrent = current === stream
        let ended = end(stream, deliver: false)
        lock.unlock()
        guard let ended else { return }
        ended.task?.cancel(with: .normalClosure, reason: nil)
        ended.callback?("")
        if isCurrent { emit("") }
    }

    // MARK: - Socket

    private func open(_ stream: DictationStream) {
        lock.lock()
        guard !stream.finished, let request = stream.request else {
            lock.unlock()
            return
        }
        stream.attempts += 1
        stream.openStartedAt = Date()
        stream.gaveUp = false
        let task = session.webSocketTask(with: request)
        stream.task = task
        streamsByTask[task.taskIdentifier] = stream
        lock.unlock()
        task.resume()
        receiveNext(task, stream)
    }

    private func receiveNext(_ task: URLSessionWebSocketTask, _ stream: DictationStream) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    self.handleMessage(text, stream)
                }
                self.receiveNext(task, stream)
            case .failure(let error):
                self.socketEnded(task, error: error)
            }
        }
    }

    /// The socket closed or failed (both the receive callback and the delegate report it; only
    /// the first counts). Retries a handshake that failed, delivers the words if the key was
    /// already released.
    private func socketEnded(_ task: URLSessionWebSocketTask, error: Error?) {
        lock.lock()
        guard let stream = streamsByTask.removeValue(forKey: task.taskIdentifier),
              stream.task === task, !stream.finished else {
            lock.unlock()
            return
        }
        let wasOpen = stream.isOpen
        let attempts = stream.attempts
        stream.task = nil
        stream.isOpen = false
        let dailyLimit = PandaBackend.isDailyLimit(task.response)
        if dailyLimit { NotificationCenter.default.post(name: PandaBackend.dailyLimitReached, object: nil) }
        let retry = !wasOpen && attempts < Self.maxAttempts && !dailyLimit
        if !retry { stream.gaveUp = true }
        let closeRequested = stream.closeRequested
        lock.unlock()

        let status = (task.response as? HTTPURLResponse)?.statusCode
        if retry {
            dgLogger.error("WebSocket didn't open (HTTP \(status ?? 0), \(error?.localizedDescription ?? "closed", privacy: .public)); retrying")
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
                self?.open(stream)
            }
            return
        }
        if closeRequested && wasOpen {
            // The normal end: Deepgram closes the socket after its last words.
            finish(stream)
            return
        }
        dgLogger.error("WebSocket \(wasOpen ? "dropped" : "failed") (HTTP \(status ?? 0)): \(error?.localizedDescription ?? "closed", privacy: .public)")
        report(Self.connectionMessage(status: status, opened: wasOpen, error: error, dailyLimit: dailyLimit))
        if closeRequested { finish(stream) }
    }

    private static func connectionMessage(status: Int?, opened: Bool, error: Error?, dailyLimit: Bool = false) -> String {
        if dailyLimit { return "Dictation: today's AgentPanda limit is used up. It resets at midnight (India time)." }
        if opened { return "Dictation: lost the connection to AgentPanda's server. The words so far were kept." }
        switch status {
        case 429: return "Dictation: too many at once on AgentPanda's server. Try again in a moment."
        case 401, 403: return "Dictation: AgentPanda's server couldn't check your sign-in. Try again in a moment."
        case 404: return "Dictation: AgentPanda's server doesn't have speech-to-text yet."
        case 503: return "Dictation: speech-to-text isn't set up on AgentPanda's server."
        case .some(let code): return "Dictation: AgentPanda's server answered \(code). Try again."
        case nil: return "Dictation: couldn't reach AgentPanda's server (\(error?.localizedDescription ?? "no answer"))."
        }
    }

    private func handleMessage(_ json: String, _ stream: DictationStream) {
        guard let data = json.data(using: .utf8),
              let response = try? JSONDecoder().decode(DeepgramResponse.self, from: data),
              response.channel != nil else {
            return // Metadata and other non-transcript messages
        }
        let transcript = response.channel?.alternatives?.first?.transcript ?? ""

        lock.lock()
        guard !stream.finished else {
            lock.unlock()
            return
        }
        if response.isFinal == true {
            if !transcript.isEmpty {
                stream.accumulated += (stream.accumulated.isEmpty ? "" : " ") + transcript
            }
            // Final result supersedes any interim guess for this utterance.
            stream.interim = ""
        } else {
            // Interim: each message replaces the previous interim guess for the current utterance.
            stream.interim = transcript
        }
        let live = stream.liveText
        let isCurrent = current === stream
        // The key is up and Deepgram has transcribed the last of the audio: no need to wait for
        // the socket to close. (Not `speech_final`: audio flushed after a slow open can hold
        // several utterances, each ending in one.)
        let done = stream.closeRequested && response.fromFinalize == true
        lock.unlock()
        if isCurrent { emit(live) }
        if done { finish(stream) }
    }

    // MARK: - Ending

    private func scheduleTimeout(_ stream: DictationStream, after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            dgLogger.error("No end from the server after \(seconds)s; using the words so far")
            self?.finish(stream)
        }
        lock.lock()
        guard !stream.finished else {
            lock.unlock()
            return
        }
        stream.timeout?.cancel()
        stream.timeout = item
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// Delivers the words to `closeStream` (including a last interim guess, if the socket ended
    /// before Deepgram finalized it) and closes the socket.
    private func finish(_ stream: DictationStream) {
        lock.lock()
        guard stream.closeRequested, let ended = end(stream, deliver: true) else {
            lock.unlock()
            return
        }
        lock.unlock()
        ended.task?.cancel(with: .normalClosure, reason: nil)
        ended.callback?(ended.text)
    }

    /// Marks the stream finished and clears it. Call with `lock` held; nil if it already was.
    private func end(_ stream: DictationStream, deliver: Bool)
        -> (task: URLSessionWebSocketTask?, callback: ((String) -> Void)?, text: String)? {
        guard !stream.finished else { return nil }
        stream.finished = true
        if let ended = onStreamEnded {
            let seconds = Date().timeIntervalSince(stream.createdAt)
            DispatchQueue.main.async { ended(seconds) }
        }
        stream.timeout?.cancel()
        stream.timeout = nil
        let text = deliver ? stream.liveText : ""
        let callback = stream.onFinal
        stream.onFinal = nil
        let task = stream.task
        if let task { streamsByTask[task.taskIdentifier] = nil }
        stream.task = nil
        stream.isOpen = false
        stream.pendingFrames.removeAll()
        stream.pendingBytes = 0
        return (task, callback, text)
    }

    private func emit(_ text: String) {
        let callback = onPartialTranscript
        DispatchQueue.main.async { callback?(text) }
    }

    private func report(_ message: String) {
        let callback = onConnectionError
        DispatchQueue.main.async { callback?(message) }
    }

    /// Deepgram's streaming models, through AgentPanda's server (`/panda/models`).
    func fetchModels() async throws -> [DeepgramModel] {
        guard let token = await backend.token() else { throw APIError.signedOut }

        var request = URLRequest(url: backend.modelsURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            dgLogger.error("/v1/models network error: \(error.localizedDescription)")
            throw APIError.network(error.localizedDescription)
        }

        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(httpStatus) else {
            let body = String(data: data, encoding: .utf8)
            dgLogger.error("/v1/models HTTP \(httpStatus): \(body ?? "<binary>")")
            throw APIError.http(status: httpStatus, body: body)
        }
        guard let root = try? JSONDecoder().decode(ModelsResponse.self, from: data) else {
            let body = String(data: data, encoding: .utf8)
            dgLogger.error("/v1/models decode failed: \(body ?? "<binary>")")
            throw APIError.decoding
        }

        // Group by canonical_name; collect languages union, streaming if any variant supports it
        var streamingSupport: [String: Bool] = [:]
        var displayNames: [String: String] = [:]
        var languageMap: [String: [String]] = [:]
        for m in root.stt ?? [] {
            guard let canonical = m.canonicalName, !canonical.isEmpty else { continue }
            streamingSupport[canonical] = (streamingSupport[canonical] ?? false) || (m.streaming ?? false)
            if displayNames[canonical] == nil { displayNames[canonical] = m.name }
            let existing = languageMap[canonical] ?? []
            let newLangs = (m.languages ?? []).filter { !existing.contains($0) }
            languageMap[canonical] = existing + newLangs
        }
        let models = streamingSupport
            .filter { $0.value }
            .map { (canonical, _) in
                var langs = (languageMap[canonical] ?? []).sorted()
                // Inject "multi" for nova-2 and nova-3 families (not returned by API)
                if canonical.hasPrefix("nova-2") || canonical.hasPrefix("nova-3") {
                    langs.append("multi")
                }
                return DeepgramModel(
                    canonicalName: canonical,
                    displayName: displayNames[canonical] ?? canonical,
                    languages: langs
                )
            }
            .sorted { $0.canonicalName < $1.canonicalName }
        dgLogger.info("/v1/models returned \(models.count) streaming models")
        return models
    }
}

// MARK: - URLSessionWebSocketDelegate

extension DeepgramService {
    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocolName: String?
    ) {
        lock.lock()
        // A socket we already replaced (retry) or ended is ignored.
        guard let stream = streamsByTask[webSocketTask.taskIdentifier],
              stream.task === webSocketTask, !stream.finished else {
            lock.unlock()
            return
        }
        let frames = stream.pendingFrames
        stream.pendingFrames.removeAll()
        stream.pendingBytes = 0
        stream.isOpen = true
        // Under the lock: the buffered audio goes before anything the audio thread sends next,
        // and a key already released gets its close signal after that audio, never before.
        for frame in frames {
            webSocketTask.send(.data(frame)) { _ in }
        }
        let closeNow = stream.closeRequested
        if closeNow {
            webSocketTask.send(.string(Self.finalizeMessage)) { _ in }
            webSocketTask.send(.string(Self.closeMessage)) { _ in }
        }
        let attempt = stream.attempts
        let openMs = Int(Date().timeIntervalSince(stream.openStartedAt) * 1000)
        lock.unlock()

        dgLogger.info("WebSocket opened in \(openMs) ms (attempt \(attempt)) — flushed \(frames.count) buffered audio frames\(closeNow ? ", key already released" : "")")
        if closeNow { scheduleTimeout(stream, after: Self.finishTimeout) }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        socketEnded(webSocketTask, error: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let webSocketTask = task as? URLSessionWebSocketTask else { return }
        socketEnded(webSocketTask, error: error)
    }
}

// MARK: - Response Models

private struct DeepgramResponse: Codable {
    let channel: DeepgramChannel?
    let isFinal: Bool?
    let speechFinal: Bool?
    let fromFinalize: Bool?

    enum CodingKeys: String, CodingKey {
        case channel
        case isFinal      = "is_final"
        case speechFinal  = "speech_final"
        case fromFinalize = "from_finalize"
    }
}

private struct DeepgramChannel: Codable {
    let alternatives: [DeepgramAlternative]?
}

private struct DeepgramAlternative: Codable {
    let transcript: String?
    let confidence: Double?
}

private struct ModelsResponse: Codable {
    let stt: [ModelEntry]?
    let tts: [ModelEntry]?
}

private struct ModelEntry: Codable {
    let name: String?
    let canonicalName: String?
    let streaming: Bool?
    let languages: [String]?

    enum CodingKeys: String, CodingKey {
        case name
        case canonicalName = "canonical_name"
        case streaming
        case languages
    }
}
