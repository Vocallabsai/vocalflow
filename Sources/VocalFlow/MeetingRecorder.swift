import AVFoundation
import Foundation
import os.log

private let recLogger = Logger(subsystem: "com.vocalflow.app", category: "meeting")

/// Records a meeting into a note: mic → "Me" stream, system audio → "Them" stream,
/// each through its own Deepgram connection. Final lines are appended to the note's
/// transcript and flushed to the store every few seconds; on stop, the transcript
/// is flushed and (if an LLM is configured) enhanced notes are generated.
///
/// "Them" lines start as "Speaker N" (Deepgram's voices). While the AgentPanda browser extension
/// reports a Google Meet call (`MeetExtensionBridge`), `SpeakerNamer` swaps those for real names,
/// during the meeting and once more when it stops; lines already saved are renamed in the store.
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
    /// How much audio each stream produced, checked against the clock at stop.
    private var audioTally = AudioTally()
    private var meStream: MeetingTranscriber?
    private var themStream: MeetingTranscriber?
    private var unsavedSegments: [TranscriptSegment] = []
    /// When each unsaved "Me" line arrived. They wait `echoHoldSeconds` before being saved, so an
    /// other-side line that arrives a little later can still show them to be echo (`EchoFilter`).
    private var meArrivals: [UUID: Date] = [:]
    private static let echoHoldSeconds: TimeInterval = 6
    private var echoLinesRemoved = 0
    /// Lines of the user's that held some of the other side's words, cut out.
    private var echoLinesTrimmed = 0
    private var flushTimer: Timer?
    /// This recording's place in today's streaming time (`UsageMeter`).
    private var usageToken: UUID?
    /// Google Meet's speakers, from the browser extension (nil when not wired up).
    private let meet: MeetExtensionBridge?
    /// This session's "Them" lines: Deepgram's voice ("connection:speaker") and their "Speaker N".
    private var themVoices: [UUID: (voice: String?, fallback: String?)] = [:]
    /// Saved lines whose speaker name changed since, waiting for the next flush.
    private var renamedSaved: [UUID: String?] = [:]
    private var lastNaming = Date.distantPast
    private var namedLines = 0
    /// Offset added to this session's timestamps so a resumed recording continues
    /// after the note's existing transcript instead of restarting at 00:00.
    private var sessionOffsetMs = 0

    init(appState: AppState, store: NotesStore, meet: MeetExtensionBridge? = nil) {
        self.appState = appState
        self.store = store
        self.meet = meet
    }

    // MARK: - Start / stop

    func start(noteID: UUID) async {
        guard state == .idle else { return }
        guard PandaBackend.shared.isSignedIn else {
            lastError = "Sign in to AgentPanda to record meetings."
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
        echoLinesTrimmed = 0
        themVoices = [:]
        renamedSaved = [:]
        namedLines = 0

        let sessionStart = Date()
        recordingStartedAt = sessionStart
        if note.startedAt == nil {
            note.startedAt = sessionStart
        }
        // In a Google Meet call: its title beats "New note" (the AI may still rename it).
        if let meet, meet.timeline.inMeeting, let title = meet.timeline.meetingTitle,
           note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || note.title == Note.untitled {
            note.title = title
        }
        note.endedAt = nil
        await store.saveNow(note)

        let options = MeetingTranscriber.Options(
            model: appState.selectedModel,
            language: appState.selectedLanguage,
            keyterms: appState.focusWordTerms,
            languageHints: appState.languageHints
        )
        let me = makeStream(label: "me", speaker: .me, options: options, noteID: noteID)
        me.start(sessionStart: sessionStart)
        meStream = me
        let tally = AudioTally()
        audioTally = tally

        do {
            try micEngine.startCapture(deviceUID: appState.selectedAudioDeviceUID) { buffer, _ in
                tally.add(mic: buffer.frameLength)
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
                try capture.start { buffer in
                    tally.add(system: buffer.frameLength)
                    them.send(buffer)
                }
                systemCapture = capture
            } catch {
                them.cancel()
                themStream = nil
                lastError = "Couldn't capture system audio — only your mic is being transcribed. (\(error.localizedDescription))"
            }
        }

        // The server counts each stream: the mic's, and system audio's when it's captured.
        usageToken = UsageMeter.shared.begin(streams: themStream == nil ? 1 : 2)

        flushTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.nameSpeakers()
                await self?.flush()
            }
        }
        let meetState = meet.map { "extension \($0.isConnected ? "connected" : "not connected"), \($0.timeline.inMeeting ? "in a Meet call" : "no Meet call")" } ?? "no extension bridge"
        recLogger.notice("Meeting recording started for note \(noteID.uuidString, privacy: .public); Google Meet: \(meetState, privacy: .public)")
    }

    /// Each stream should have produced as many seconds of audio as the recording lasted. A wrong
    /// sample rate shows up here, e.g. 231 s of system audio in 252 s (44.1 kHz read as 48 kHz).
    private func logAudioCheck(wall: TimeInterval, systemAudio: Bool) {
        let seconds = audioTally.seconds
        let system = systemAudio ? String(format: "%.1f s", seconds.system) : "off"
        recLogger.notice("Audio check: mic \(String(format: "%.1f", seconds.mic), privacy: .public) s, system audio \(system, privacy: .public), in \(String(format: "%.1f", wall), privacy: .public) s of recording")
        for (name, audio) in [("mic", seconds.mic), ("system audio", systemAudio ? seconds.system : 0)] {
            if let off = AudioTally.drift(audio: audio, wall: wall), off > 0.03 {
                recLogger.error("Audio check: \(name, privacy: .public) is \(Int((off * 100).rounded()))% off the clock; its sample rate is probably wrong")
            }
        }
    }

    func stop() async {
        guard state == .recording, let noteID = activeNoteID else { return }
        state = .stopping
        flushTimer?.invalidate()
        flushTimer = nil
        UsageMeter.shared.end(usageToken)
        usageToken = nil

        micEngine.stopCapture()
        if #available(macOS 14.2, *) {
            (systemCapture as? SystemAudioCapture)?.stop()
        }
        let hadSystemAudio = systemCapture != nil
        systemCapture = nil
        if let startedAt = recordingStartedAt {
            logAudioCheck(wall: Date().timeIntervalSince(startedAt), systemAudio: hadSystemAudio)
        }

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
        nameSpeakers()
        await flush(includingRecentMe: true)
        if var note = store.note(id: noteID) {
            note.endedAt = Date()
            recordMeetPeople(into: &note)
            await store.saveNow(note)
        }

        state = .idle
        activeNoteID = nil
        recordingStartedAt = nil
        appState.isMeetingActive = false
        recLogger.notice("Meeting recording stopped; \(self.segments.count) transcript lines, \(self.echoLinesRemoved) echo lines from the speakers removed, \(self.echoLinesTrimmed) lines with their words cut out, \(self.namedLines) of \(self.themVoices.count) other-side lines named from Google Meet")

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
            lastError = "Sign in to AgentPanda to generate notes."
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
        stream.onFinal = { [weak self] text, start, end, voice, connection in
            guard let self, self.activeNoteID == noteID else { return }
            let fallback = speaker == .them ? voice.map { "Speaker \($0 + 1)" } : nil
            var segment = TranscriptSegment(
                id: UUID(), noteID: noteID, speaker: speaker, text: text,
                startMs: self.sessionOffsetMs + Int(start * 1000),
                endMs: self.sessionOffsetMs + Int(end * 1000),
                speakerName: fallback
            )
            if speaker == .them {
                self.themVoices[segment.id] = (voice.map { "\(connection):\($0)" }, fallback)
            }
            // The mic heard the other side through the speakers: that's them, not the user.
            if speaker == .me, EchoFilter.isEcho(segment, otherSide: self.segments) {
                self.echoLinesRemoved += 1
                return
            }
            // …or only some of their words, inside the user's own sentence.
            if speaker == .me, let kept = EchoFilter.trimmed(segment, otherSide: self.segments) {
                self.echoLinesTrimmed += 1
                guard !kept.isEmpty else { return }
                segment.text = kept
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
                if Date().timeIntervalSince(self.lastNaming) > 2 { self.nameSpeakers() }
            }
        }
        stream.onError = { [weak self] message in
            self?.lastError = message
        }
        return stream
    }

    /// Drops unsaved "Me" lines that turn out to repeat the other side, and cuts their words out
    /// of the ones that hold some (`EchoFilter`).
    private func removeEchoes() {
        var echoes = Set(unsavedSegments.filter {
            $0.speaker == .me && EchoFilter.isEcho($0, otherSide: segments)
        }.map(\.id))
        echoLinesRemoved += echoes.count
        for segment in unsavedSegments where segment.speaker == .me && !echoes.contains(segment.id) {
            guard let kept = EchoFilter.trimmed(segment, otherSide: segments) else { continue }
            echoLinesTrimmed += 1
            if kept.isEmpty {
                echoes.insert(segment.id)
                continue
            }
            if let i = segments.firstIndex(where: { $0.id == segment.id }) { segments[i].text = kept }
            if let i = unsavedSegments.firstIndex(where: { $0.id == segment.id }) { unsavedSegments[i].text = kept }
        }
        guard !echoes.isEmpty else { return }
        segments.removeAll { echoes.contains($0.id) }
        unsavedSegments.removeAll { echoes.contains($0.id) }
        for id in echoes { meArrivals[id] = nil }
    }

    /// Puts Google Meet's names on this session's "Them" lines (`SpeakerNamer`), or puts back
    /// "Speaker N" where the evidence changed its mind. Cheap enough to rerun as lines arrive.
    private func nameSpeakers() {
        lastNaming = Date()
        guard let meet, let started = recordingStartedAt, !themVoices.isEmpty else { return }
        let base = started.timeIntervalSince1970
        let lines: [SpeakerNamer.Line] = segments.compactMap { segment in
            guard let info = themVoices[segment.id] else { return nil }
            return SpeakerNamer.Line(id: segment.id, voice: info.voice,
                                     start: base + Double(segment.startMs - sessionOffsetMs) / 1000,
                                     end: base + Double(segment.endMs - sessionOffsetMs) / 1000,
                                     text: segment.text)
        }
        let now = Date().timeIntervalSince1970
        let from = base - 5
        // The user may be in Meet's list as if they were someone else (see `meetUserName`).
        let user = meetUserName(from: from, now: now)
        func notUser(_ name: String) -> Bool {
            guard let user else { return true }
            return SpeakerNamer.clean(name).caseInsensitiveCompare(user) != .orderedSame
        }
        let names = SpeakerNamer.names(for: lines,
                                       spans: meet.timeline.speakingSpans(from: from, to: now, now: now).filter { notUser($0.name) },
                                       remoteNames: meet.timeline.remoteNames(from: from, to: now).filter(notUser),
                                       listsEveryone: meet.timeline.listsEveryone)
        namedLines = names.count
        let unsaved = Set(unsavedSegments.map(\.id))
        for index in segments.indices {
            let id = segments[index].id
            guard let info = themVoices[id] else { continue }
            let name = names[id] ?? info.fallback
            guard segments[index].speakerName != name else { continue }
            segments[index].speakerName = name
            if unsaved.contains(id) {
                if let i = unsavedSegments.firstIndex(where: { $0.id == id }) { unsavedSegments[i].speakerName = name }
            } else {
                renamedSaved[id] = name
            }
        }
    }

    /// Keeps who was in the Google Meet call on the note, for the transcript that goes to the
    /// account: the user's own name in the call and everyone Meet listed during this session
    /// (added to earlier sessions' list). Nothing when this session wasn't a Meet call.
    private func recordMeetPeople(into note: inout Note) {
        guard let meet, let started = recordingStartedAt else { return }
        let timeline = meet.timeline
        let now = Date().timeIntervalSince1970
        let from = started.timeIntervalSince1970 - 5
        let user = meetUserName(from: from, now: now)
        let names = timeline.remoteNames(from: from, to: now).filter { name in
            user.map { SpeakerNamer.clean(name).caseInsensitiveCompare($0) != .orderedSame } ?? true
        }
        guard timeline.inMeeting || !names.isEmpty || user != nil else { return }
        if let user { note.selfName = user }
        note.attendance = attendance(for: note)
        guard !names.isEmpty else { return }
        var all = note.participants ?? []
        for name in names where !all.contains(name) { all.append(name) }
        note.participants = all
    }

    /// Who has been in the call so far: saved from the note's earlier recordings, plus the one
    /// running now. Worked out here from the lists the call already showed; nothing goes to the server.
    func attendance(for note: Note) -> [Attendee]? {
        guard activeNoteID == note.id, let meet, let started = recordingStartedAt else { return note.attendance }
        let now = Date().timeIntervalSince1970
        let from = started.timeIntervalSince1970 - 5
        let people = meet.timeline.attendance(from: from, to: now, user: meetUserName(from: from, now: now))
        let all = Attendee.merge(note.attendance ?? [], people)
        return all.isEmpty ? nil : all
    }

    /// The user's own name in this session's Meet call: what the extension said, else what
    /// `SpeakerNamer.userName` finds (the profile name in Meet's list, or the name whose speaking
    /// indicator follows the user's mic lines). Cleaned; nil when unknown.
    private func meetUserName(from: TimeInterval, now: TimeInterval) -> String? {
        guard let meet, let started = recordingStartedAt else { return nil }
        if let me = meet.timeline.me?.name, !me.isEmpty { return SpeakerNamer.clean(me) }
        let base = started.timeIntervalSince1970
        func times(_ speaker: Speaker) -> [ClosedRange<TimeInterval>] {
            segments.filter { $0.speaker == speaker && $0.startMs >= sessionOffsetMs }.map { segment in
                let start = base + Double(segment.startMs - sessionOffsetMs) / 1000
                return start...max(start, base + Double(segment.endMs - sessionOffsetMs) / 1000)
            }
        }
        let user = SpeakerNamer.userName(listed: meet.timeline.remoteNames(from: from, to: now),
                                         profileName: appState.profileName,
                                         spans: meet.timeline.speakingSpans(from: from, to: now, now: now),
                                         mine: times(.me), theirs: times(.them))
        return user.map(SpeakerNamer.clean)
    }

    /// Saves finished lines. Recent "Me" lines wait a few seconds (see `meArrivals`) unless the
    /// recording is over.
    private func flush(includingRecentMe: Bool = false) async {
        if !renamedSaved.isEmpty {
            let renamed = renamedSaved
            renamedSaved = [:]
            if !(await store.updateSpeakerNames(renamed)) {
                renamedSaved.merge(renamed) { newer, _ in newer }
            }
        }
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
            // Put them back (ahead of anything new) and retry on the next tick, with any speaker
            // name that changed meanwhile.
            let current = Dictionary(segments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            unsavedSegments.insert(contentsOf: batch.map { current[$0.id] ?? $0 }, at: 0)
            for line in batch { renamedSaved[line.id] = nil }
        }
    }
}

/// Counts the 16 kHz frames each meeting stream handed on, from the audio threads, so a recording
/// can check that its audio kept pace with the clock (`MeetingRecorder.logAudioCheck`).
final class AudioTally: @unchecked Sendable {
    private let lock = NSLock()
    private var micFrames: Int64 = 0
    private var systemFrames: Int64 = 0

    func add(mic frames: AVAudioFrameCount) {
        lock.lock(); micFrames += Int64(frames); lock.unlock()
    }

    func add(system frames: AVAudioFrameCount) {
        lock.lock(); systemFrames += Int64(frames); lock.unlock()
    }

    var seconds: (mic: Double, system: Double) {
        lock.lock(); defer { lock.unlock() }
        return (Double(micFrames) / 16_000, Double(systemFrames) / 16_000)
    }

    /// How far `audio` seconds are from `wall` seconds of recording, as a share (0.08 = 8% off).
    /// nil when there's no audio or the recording is too short to tell.
    static func drift(audio: Double, wall: Double) -> Double? {
        guard wall >= 20, audio > 0 else { return nil }
        return abs(audio - wall) / wall
    }
}
