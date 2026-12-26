import AVFoundation
import Combine
import Foundation
import UIKit
import os.log

private let recLogger = Logger(subsystem: "com.vocalflow.app", category: "meeting")

// iOS adaptation of Sources/VocalFlow/MeetingRecorder.swift. iOS can't record other apps' audio,
// so there is one stream: the iPhone's microphone (everyone in the room), with Deepgram's
// diarization telling voices apart ("Speaker 1", "Speaker 2"…). Every line is stored as the
// `.them` speaker with that name, like the Mac's diarized system-audio lines. Also on iOS:
// the dictation hot mic is released first (`onWillStart`), audio interruptions (a phone call)
// pause and resume the mic, and AI notes get a background task so they finish if the user
// leaves the app right after Stop.

/// Records a meeting into a note: mic → AgentPanda's server (Deepgram). Final lines are appended to
/// the note's transcript and saved every few seconds; on stop, the transcript is saved and AI
/// notes are written (`NoteEnhancer` through `/panda/polish`).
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
    @Published private(set) var interim = ""
    @Published private(set) var recordingStartedAt: Date?
    /// Notes currently being written by the AI (drives spinners).
    @Published private(set) var enhancingNoteIDs: Set<UUID> = []
    @Published var lastError: String?

    /// Called right before the microphone is taken (dictation lets go of its hot mic).
    var onWillStart: (() -> Void)?

    var isRecording: Bool { state == .recording }
    /// AI runs on AgentPanda's server for any signed-in user.
    var isLLMConfigured: Bool { account.isSignedIn }

    private let account: AccountManager
    private let settings: AppSettings
    private let store: NotesStore
    private let mic = MicCapture()
    private let llm = LLMService()
    private var stream: MeetingTranscriber?
    private var unsavedSegments: [TranscriptSegment] = []
    private var flushTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?
    /// Offset added to this session's timestamps so a resumed recording continues after the
    /// note's existing transcript instead of restarting at 00:00.
    private var sessionOffsetMs = 0

    private static let model = "nova-3-general"
    private static let language = "en-US"

    init(account: AccountManager, settings: AppSettings, store: NotesStore) {
        self.account = account
        self.settings = settings
        self.store = store
    }

    // MARK: - Start / stop

    /// A new note, recording. Returns its id (nil if recording couldn't start).
    func startNewMeeting() async -> UUID? {
        guard state == .idle else { return nil }
        guard account.isSignedIn else {
            lastError = "Sign in to AgentPanda to record meetings."
            return nil
        }
        let note = await store.createNote()
        await start(noteID: note.id)
        if state == .idle, store.note(id: note.id)?.hasEnhancedNotes == false,
           await store.fetchSegments(noteID: note.id).isEmpty {
            await store.deleteNote(id: note.id) // never got going: don't leave an empty note behind
            return nil
        }
        return note.id
    }

    func start(noteID: UUID) async {
        guard state == .idle else { return }
        guard account.isSignedIn else {
            lastError = "Sign in to AgentPanda to record meetings."
            return
        }
        guard var note = store.note(id: noteID) else { return }

        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            guard await AVAudioApplication.requestRecordPermission() else {
                lastError = "The microphone is off for AgentPanda. Turn it on in Settings → AgentPanda."
                return
            }
        case .denied:
            lastError = "The microphone is off for AgentPanda. Turn it on in Settings → AgentPanda."
            return
        default:
            break
        }

        onWillStart?()
        lastError = nil
        state = .recording
        activeNoteID = noteID
        interim = ""

        let existing = await store.fetchSegments(noteID: noteID)
        segments = existing
        sessionOffsetMs = (existing.map(\.endMs).max() ?? 0) + (existing.isEmpty ? 0 : 1_000)
        unsavedSegments = []

        let sessionStart = Date()
        recordingStartedAt = sessionStart
        if note.startedAt == nil {
            note.startedAt = sessionStart
        }
        note.endedAt = nil
        await store.saveNow(note)

        // One mic, many voices: ask Deepgram to tell them apart.
        let options = MeetingTranscriber.Options(model: Self.model, diarize: true, language: Self.language,
                                                 keyterms: settings.focusWordTerms)
        let transcriber = makeStream(options: options, noteID: noteID)
        transcriber.start(sessionStart: sessionStart)
        stream = transcriber
        mic.onBuffer = Self.audioHandler(transcriber)

        do {
            try mic.start()
        } catch {
            recLogger.error("Mic capture failed: \(error.localizedDescription, privacy: .public)")
            mic.onBuffer = nil
            transcriber.cancel()
            stream = nil
            state = .idle
            activeNoteID = nil
            recordingStartedAt = nil
            lastError = "Microphone failed: \(error.localizedDescription)"
            return
        }

        flushTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.flush() }
        }
        observeInterruptions()
        recLogger.info("Meeting recording started for note \(noteID.uuidString, privacy: .public)")
    }

    func stop() async {
        guard state == .recording, let noteID = activeNoteID else { return }
        state = .stopping
        flushTimer?.invalidate()
        flushTimer = nil
        stopObservingInterruptions()

        mic.onBuffer = nil
        mic.stop()

        // Let the stream deliver its last finals before saving.
        await stream?.finish()
        stream = nil
        interim = ""

        await flush()
        if var note = store.note(id: noteID) {
            note.endedAt = Date()
            await store.saveNow(note)
        }

        state = .idle
        activeNoteID = nil
        recordingStartedAt = nil
        recLogger.info("Meeting recording stopped; \(self.segments.count) transcript lines")

        if isLLMConfigured {
            await enhance(noteID: noteID)
        }
    }

    // MARK: - AI notes

    func canEnhance(_ noteID: UUID) -> Bool {
        isLLMConfigured && !enhancingNoteIDs.contains(noteID) && !(state != .idle && activeNoteID == noteID)
    }

    /// Write AI notes from the transcript. Overwrites earlier AI notes; names the note if it
    /// still has the default title.
    func enhance(noteID: UUID) async {
        guard isLLMConfigured else {
            lastError = "Sign in to AgentPanda to write notes."
            return
        }
        guard !enhancingNoteIDs.contains(noteID), let note = store.note(id: noteID) else { return }
        enhancingNoteIDs.insert(noteID)
        // Finishes even if the user leaves the app right after Stop.
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "meeting-notes")
        defer {
            enhancingNoteIDs.remove(noteID)
            UIApplication.shared.endBackgroundTask(bgTask)
        }

        let transcript = activeNoteID == noteID ? segments : await store.fetchSegments(noteID: noteID)
        guard !transcript.isEmpty || !note.userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastError = "Nothing to write up yet: record a meeting first."
            return
        }
        do {
            let result = try await NoteEnhancer.enhance(note: note, segments: transcript, llm: llm)
            // Re-read: the note may have been renamed while the AI was writing.
            guard var latest = store.note(id: noteID) else { return }
            latest.enhancedNotes = result.markdown
            if let title = result.title,
               latest.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || latest.title == Note.untitled {
                latest.title = title
            }
            await store.saveNow(latest)
        } catch let error as APIError {
            lastError = "Couldn't write notes: \(error.userMessage)"
        } catch {
            lastError = "Couldn't write notes: \(error.localizedDescription)"
        }
    }

    // MARK: - Internals

    /// Runs on the audio thread: built outside the main actor on purpose.
    private nonisolated static func audioHandler(_ stream: MeetingTranscriber) -> (AVAudioPCMBuffer, AVAudioFormat) -> Void {
        { buffer, _ in stream.send(buffer) }
    }

    private func makeStream(options: MeetingTranscriber.Options, noteID: UUID) -> MeetingTranscriber {
        let stream = MeetingTranscriber(label: "mic", options: options)
        stream.onInterim = { [weak self] text in
            self?.interim = text
        }
        stream.onFinal = { [weak self] text, start, end, voice, _ in
            guard let self, self.activeNoteID == noteID else { return }
            let segment = TranscriptSegment(
                id: UUID(), noteID: noteID, speaker: .them, text: text,
                startMs: self.sessionOffsetMs + Int(start * 1000),
                endMs: self.sessionOffsetMs + Int(end * 1000),
                speakerName: voice.map { "Speaker \($0 + 1)" } ?? "Speaker"
            )
            // Keep the list ordered.
            if let index = self.segments.lastIndex(where: { $0.startMs <= segment.startMs }) {
                self.segments.insert(segment, at: index + 1)
            } else {
                self.segments.insert(segment, at: 0)
            }
            self.unsavedSegments.append(segment)
        }
        stream.onError = { [weak self] message in
            self?.lastError = message
        }
        return stream
    }

    private func flush() async {
        guard !unsavedSegments.isEmpty else { return }
        let batch = unsavedSegments
        unsavedSegments.removeAll()
        let saved = await store.insertSegments(batch)
        if !saved {
            // Put them back (ahead of anything new) and retry on the next tick.
            unsavedSegments.insert(contentsOf: batch, at: 0)
        }
    }

    // MARK: - Interruptions (a phone call, Siri, another app taking the mic)

    private func observeInterruptions() {
        stopObservingInterruptions()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init)
            MainActor.assumeIsolated { self?.interruption(type) }
        }
    }

    private func stopObservingInterruptions() {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?) {
        guard state == .recording else { return }
        switch type {
        case .began:
            lastError = "Recording paused: another app is using the microphone."
        case .ended:
            // The engine stopped with the interruption: set it up again, whatever the system's
            // resume hint (a meeting should keep going). The stream kept its connection with
            // KeepAlives.
            mic.stop()
            do {
                try mic.start()
                lastError = nil
            } catch {
                lastError = "Recording paused: the microphone didn't come back. Stop and resume the recording."
            }
        default:
            break
        }
    }
}
