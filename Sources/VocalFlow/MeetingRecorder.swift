import AVFoundation
import Foundation
import os.log

private let recLogger = Logger(subsystem: "com.vocalflow.app", category: "meeting")

/// Records a meeting into a note: mic → "Me" stream, system audio → "Them" stream,
/// each through its own Deepgram connection. Final lines are appended to the note's
/// transcript and flushed to the store every few seconds; on stop, the transcript
/// is flushed and (if an LLM is configured) enhanced notes are generated.
@MainActor
final class MeetingRecorder: ObservableObject {
    enum State: Equatable {
        case idle
        case recording
        case stopping
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var activeNoteID: UUID?
    /// Full transcript of the active note (previous sessions + this one).
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var interimMe = ""
    @Published private(set) var interimThem = ""
    @Published private(set) var recordingStartedAt: Date?
    /// Notes currently being enhanced by the LLM (drives spinners).
    @Published private(set) var enhancingNoteIDs: Set<UUID> = []
    @Published var lastError: String?
    /// System audio needs the Core Audio tap API (macOS 14.2+). Older systems record the mic only.
    var systemAudioSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    var isRecording: Bool { state == .recording }

    private let appState: AppState
    private let store: NotesStore
    private let micEngine = AudioEngine()
    private var systemCapture: AnyObject?
    private var meStream: MeetingTranscriber?
    private var themStream: MeetingTranscriber?
    private var unsavedSegments: [TranscriptSegment] = []
    /// When each unsaved "Me" line arrived. They wait `echoHoldSeconds` before being saved, so an
    /// other-side line that arrives a little later can still show them to be echo (`EchoFilter`).
    private var meArrivals: [UUID: Date] = [:]
    private static let echoHoldSeconds: TimeInterval = 6
    private var echoLinesRemoved = 0
    private var flushTimer: Timer?
    /// Offset added to this session's timestamps so a resumed recording continues
    /// after the note's existing transcript instead of restarting at 00:00.
    private var sessionOffsetMs = 0

    init(appState: AppState, store: NotesStore) {
        self.appState = appState
        self.store = store
    }

    // MARK: - Start / stop

    func start(noteID: UUID) async {
        guard state == .idle else { return }
        guard ZibiBackend.shared.isSignedIn else {
            lastError = "Sign in to Zibi to record meetings."
            return
        }
        guard var note = store.note(id: noteID) else { return }

        // Ask for the mic up front: if permission is undecided (always the case right
        // after a rebuild, since the ad-hoc signature changes), AVAudioEngine.start()
        // would otherwise block the main thread until the user answers the prompt.
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                lastError = "Microphone access was denied. Allow it in System Settings → Privacy & Security → Microphone."
                return
            }
        case .denied, .restricted:
            lastError = "Microphone access is off. Allow it in System Settings → Privacy & Security → Microphone."
            return
        default:
            break
        }

        lastError = nil
        state = .recording
        activeNoteID = noteID
        appState.isMeetingActive = true
        interimMe = ""
        interimThem = ""

        let existing = await store.fetchSegments(noteID: noteID)
        segments = existing
        sessionOffsetMs = (existing.map(\.endMs).max() ?? 0) + (existing.isEmpty ? 0 : 1_000)
        unsavedSegments = []
        meArrivals = [:]
        echoLinesRemoved = 0

        let sessionStart = Date()
        recordingStartedAt = sessionStart
        if note.startedAt == nil {
            note.startedAt = sessionStart
        }
        note.endedAt = nil
        await store.saveNow(note)

        let options = MeetingTranscriber.Options(
            model: appState.selectedModel,
            language: appState.selectedLanguage,
            keyterms: appState.focusWordTerms
        )
        let me = makeStream(label: "me", speaker: .me, options: options, noteID: noteID)
        me.start(sessionStart: sessionStart)
        meStream = me

        do {
            try micEngine.startCapture(deviceUID: appState.selectedAudioDeviceUID) { buffer, _ in
                me.send(buffer)
            }
        } catch {
            lastError = "Microphone failed: \(error.localizedDescription)"
            recLogger.error("Mic capture failed: \(error.localizedDescription, privacy: .public)")
        }

        if #available(macOS 14.2, *), appState.captureSystemAudio {
            var themOptions = options
            themOptions.diarize = true // many people on one stream: tell their voices apart
            let them = makeStream(label: "them", speaker: .them, options: themOptions, noteID: noteID)
            them.start(sessionStart: sessionStart)
            themStream = them
            let capture = SystemAudioCapture()
            do {
                try capture.start { buffer in them.send(buffer) }
                systemCapture = capture
            } catch {
                them.cancel()
                themStream = nil
                lastError = "Couldn't capture system audio — only your mic is being transcribed. (\(error.localizedDescription))"
            }
        }

        flushTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.flush() }
        }
        recLogger.info("Meeting recording started for note \(noteID.uuidString, privacy: .public)")
    }

    func stop() async {
        guard state == .recording, let noteID = activeNoteID else { return }
        state = .stopping
        flushTimer?.invalidate()
        flushTimer = nil

        micEngine.stopCapture()
        if #available(macOS 14.2, *) {
            (systemCapture as? SystemAudioCapture)?.stop()
        }
        systemCapture = nil

        // Let both streams deliver their last finals before flushing.
        let streams = [meStream, themStream].compactMap { $0 }
        await withTaskGroup(of: Void.self) { group in
            for stream in streams { group.addTask { await stream.finish() } }
        }
        meStream = nil
        themStream = nil
        interimMe = ""
        interimThem = ""

        removeEchoes()
        await flush(includingRecentMe: true)
        if var note = store.note(id: noteID) {
            note.endedAt = Date()
            await store.saveNow(note)
        }

        state = .idle
        activeNoteID = nil
        recordingStartedAt = nil
        appState.isMeetingActive = false
        recLogger.info("Meeting recording stopped; \(self.segments.count) transcript lines, \(self.echoLinesRemoved) echo lines from the speakers removed")

        if appState.isLLMConfigured && appState.autoGenerateNotes {
            await enhance(noteID: noteID)
        }
    }

    // MARK: - Enhance

    func canEnhance(_ noteID: UUID) -> Bool {
        appState.isLLMConfigured && !enhancingNoteIDs.contains(noteID)
            && !(isRecording && activeNoteID == noteID)
    }

    /// Generate AI notes from the note's user notes + transcript. Overwrites any
    /// previous enhanced notes; renames the note if it still has the default title.
    func enhance(noteID: UUID) async {
        guard appState.isLLMConfigured else {
            lastError = "Sign in to Zibi to generate notes."
            return
        }
        guard !enhancingNoteIDs.contains(noteID), let note = store.note(id: noteID) else { return }
        enhancingNoteIDs.insert(noteID)
        defer { enhancingNoteIDs.remove(noteID) }

        let transcript = activeNoteID == noteID ? segments : await store.fetchSegments(noteID: noteID)
        guard !transcript.isEmpty || !note.userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastError = "Nothing to summarize yet — record a meeting or type some notes first."
            return
        }
        do {
            let result = try await NoteEnhancer.enhance(note: note, segments: transcript, appState: appState)
            // Re-read: the user may have edited the note while the LLM was running.
            guard var latest = store.note(id: noteID) else { return }
            latest.enhancedNotes = result.markdown
            if let title = result.title,
               latest.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || latest.title == Note.untitled {
                latest.title = title
            }
            await store.saveNow(latest)
        } catch let error as APIError {
            lastError = "Couldn't generate notes: \(error.userMessage)"
        } catch {
            lastError = "Couldn't generate notes: \(error.localizedDescription)"
        }
    }

    // MARK: - Internals

    private func makeStream(label: String, speaker: Speaker,
                            options: MeetingTranscriber.Options, noteID: UUID) -> MeetingTranscriber {
        let stream = MeetingTranscriber(label: label, options: options)
        stream.onInterim = { [weak self] text in
            guard let self else { return }
            switch speaker {
            case .me:   self.interimMe = text
            case .them: self.interimThem = text
            }
        }
        stream.onFinal = { [weak self] text, start, end, voice in
            guard let self, self.activeNoteID == noteID else { return }
            let segment = TranscriptSegment(
                id: UUID(), noteID: noteID, speaker: speaker, text: text,
                startMs: self.sessionOffsetMs + Int(start * 1000),
                endMs: self.sessionOffsetMs + Int(end * 1000),
                speakerName: speaker == .them ? voice.map { "Speaker \($0 + 1)" } : nil
            )
            // The mic heard the other side through the speakers: that's them, not the user.
            if speaker == .me, EchoFilter.isEcho(segment, otherSide: self.segments) {
                self.echoLinesRemoved += 1
                return
            }
            // Keep the list ordered: the two streams' finals can arrive slightly out of order.
            if let index = self.segments.lastIndex(where: { $0.startMs <= segment.startMs }) {
                self.segments.insert(segment, at: index + 1)
            } else {
                self.segments.insert(segment, at: 0)
            }
            self.unsavedSegments.append(segment)
            if speaker == .me {
                self.meArrivals[segment.id] = Date()
            } else {
                // An other-side line can arrive after the mic's echo of it.
                self.removeEchoes()
            }
        }
        stream.onError = { [weak self] message in
            self?.lastError = message
        }
        return stream
    }

    /// Drops unsaved "Me" lines that turn out to repeat the other side (`EchoFilter`).
    private func removeEchoes() {
        let echoes = Set(unsavedSegments.filter {
            $0.speaker == .me && EchoFilter.isEcho($0, otherSide: segments)
        }.map(\.id))
        guard !echoes.isEmpty else { return }
        segments.removeAll { echoes.contains($0.id) }
        unsavedSegments.removeAll { echoes.contains($0.id) }
        for id in echoes { meArrivals[id] = nil }
        echoLinesRemoved += echoes.count
    }

    /// Saves finished lines. Recent "Me" lines wait a few seconds (see `meArrivals`) unless the
    /// recording is over.
    private func flush(includingRecentMe: Bool = false) async {
        let cutoff = Date().addingTimeInterval(-Self.echoHoldSeconds)
        let batch = unsavedSegments.filter { segment in
            guard !includingRecentMe, segment.speaker == .me, let arrived = meArrivals[segment.id] else { return true }
            return arrived <= cutoff
        }
        guard !batch.isEmpty else { return }
        let ids = Set(batch.map(\.id))
        unsavedSegments.removeAll { ids.contains($0.id) }
        for id in ids { meArrivals[id] = nil }
        let saved = await store.insertSegments(batch)
        if !saved {
            // Put them back (ahead of anything new) and retry on the next tick.
            unsavedSegments.insert(contentsOf: batch, at: 0)
        }
    }
}
