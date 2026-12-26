import SwiftUI

// Meeting notes on iPhone: the Home card, the list, and one note (AI notes + transcript).
// Mic only: iOS doesn't let apps record other apps' audio.

/// Home's Meetings card: start/stop, the live recording, the latest notes.
struct MeetingsCard: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var store: NotesStore
    /// Open a note (pushes it on Home's navigation stack).
    let open: (UUID) -> Void
    let openAll: () -> Void
    @State private var starting = false

    var body: some View {
        VLCard {
            VLCardHeader(title: "Meetings")
            if recorder.state != .idle, let id = recorder.activeNoteID {
                Button { open(id) } label: {
                    HStack(spacing: 10) {
                        PulsingDot()
                        Text(recorder.state == .stopping ? "Finishing…" : "Recording")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.vlTextPrimary)
                        ElapsedText(since: recorder.recordingStartedAt)
                        Spacer()
                        Text("Open").font(.system(size: 14)).foregroundStyle(Color.vlAccent)
                    }
                }
                .buttonStyle(.plain)
                if recorder.state == .recording {
                    Button { Task { await recorder.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(VLSecondaryButtonStyle())
                }
            } else {
                Button {
                    starting = true
                    Task {
                        if let id = await recorder.startNewMeeting() { open(id) }
                        starting = false
                    }
                } label: {
                    Label(starting ? "Starting…" : "Start a meeting", systemImage: "record.circle")
                }
                .buttonStyle(VLAccentButtonStyle())
                .disabled(starting)
                Text("Records with this iPhone's microphone, so it hears the people in the room. It can't hear other apps, so it won't catch the other side of a call on this phone.")
                    .vlCaption()
            }
            if let error = recorder.lastError {
                ErrorBanner(text: error) { recorder.lastError = nil }
            }
            let recent = Array(store.notes.prefix(3))
            if !recent.isEmpty {
                VLInlineDivider()
                ForEach(recent) { note in
                    Button { open(note.id) } label: { NoteRow(note: note, enhancing: recorder.enhancingNoteIDs.contains(note.id)) }
                        .buttonStyle(.plain)
                }
                if store.notes.count > recent.count {
                    Button("All notes (\(store.notes.count))", action: openAll)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.vlAccent)
                }
            }
        }
    }
}

/// Every note, newest first. Swipe to delete.
struct NotesListView: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var store: NotesStore
    @State private var pendingDelete: Note?

    var body: some View {
        List {
            if store.notes.isEmpty {
                Text("No meetings yet. Start one from Home.")
                    .vlCaption()
                    .listRowBackground(Color.vlCardBg)
            }
            ForEach(store.notes) { note in
                NavigationLink(value: HomeRoute.note(note.id)) {
                    NoteRow(note: note, enhancing: recorder.enhancingNoteIDs.contains(note.id))
                }
                .listRowBackground(Color.vlCardBg)
                .swipeActions(edge: .trailing) {
                    if !(recorder.state != .idle && recorder.activeNoteID == note.id) {
                        Button(role: .destructive) { pendingDelete = note } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Meeting notes")
        .navigationBarTitleDisplayMode(.inline)
        .vlScreen()
        .confirmationDialog("Delete “\(pendingDelete?.displayTitle ?? "")”?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let note = pendingDelete { Task { await store.deleteNote(id: note.id) } }
                pendingDelete = nil
            }
        } message: {
            Text("The notes and transcript are deleted for good.")
        }
    }
}

/// One note: title, time, AI notes and the transcript with speakers.
struct NoteDetailView: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var store: NotesStore
    let noteID: UUID
    @Environment(\.dismiss) private var dismiss

    private enum Tab: Hashable { case notes, transcript }
    @State private var tab: Tab = .notes
    @State private var savedSegments: [TranscriptSegment] = []
    @State private var confirmDelete = false

    private var note: Note? { store.note(id: noteID) }
    private var isRecordingThis: Bool { recorder.activeNoteID == noteID && recorder.state != .idle }
    private var isEnhancing: Bool { recorder.enhancingNoteIDs.contains(noteID) }
    private var segments: [TranscriptSegment] { isRecordingThis ? recorder.segments : savedSegments }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TextField(Note.untitled, text: titleBinding, axis: .vertical)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
                if let note { metaRow(note) }
                controls
                if let error = recorder.lastError {
                    ErrorBanner(text: error) { recorder.lastError = nil }
                }
                Picker("", selection: $tab) {
                    Text("AI notes").tag(Tab.notes)
                    Text("Transcript").tag(Tab.transcript)
                }
                .pickerStyle(.segmented)
                switch tab {
                case .notes:      notesContent
                case .transcript: transcriptContent
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { menu } }
        .vlScreen()
        .task(id: noteID) {
            savedSegments = await store.fetchSegments(noteID: noteID)
            tab = isRecordingThis ? .transcript : .notes
        }
        .onChange(of: isRecordingThis) { wasRecording, recording in
            // This note's recording finished → reload the saved transcript, show the notes being written.
            guard wasRecording, !recording else { return }
            Task { savedSegments = await store.fetchSegments(noteID: noteID) }
            tab = .notes
        }
        .confirmationDialog("Delete “\(note?.displayTitle ?? "")”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                dismiss()
                Task { await store.deleteNote(id: noteID) }
            }
        } message: {
            Text("The notes and transcript are deleted for good.")
        }
    }

    // MARK: - Pieces

    private func metaRow(_ note: Note) -> some View {
        HStack(spacing: 8) {
            Chip(icon: "calendar", text: note.listDate.formatted(date: .abbreviated, time: .shortened))
            if let start = note.startedAt, let end = note.endedAt, end > start {
                Chip(icon: "clock", text: ElapsedText.format(end.timeIntervalSince(start)))
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var controls: some View {
        if isRecordingThis {
            HStack(spacing: 10) {
                if recorder.state == .stopping {
                    ProgressView()
                    Text("Finishing the transcript…").foregroundStyle(Color.vlTextSecondary)
                } else {
                    PulsingDot()
                    Text("Recording").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.vlTextPrimary)
                    ElapsedText(since: recorder.recordingStartedAt)
                    Spacer()
                    Button { Task { await recorder.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(VLSecondaryButtonStyle())
                }
            }
        } else if recorder.state != .idle {
            Label("Another meeting is recording.", systemImage: "record.circle")
                .font(.system(size: 14)).foregroundStyle(Color.vlTextSecondary)
        } else {
            Button {
                Task { await recorder.start(noteID: noteID) }
            } label: {
                Label(segments.isEmpty ? "Start recording" : "Resume recording", systemImage: "record.circle")
            }
            .buttonStyle(VLSecondaryButtonStyle())
        }
    }

    @ViewBuilder
    private var notesContent: some View {
        if isEnhancing {
            VStack(spacing: 10) {
                ProgressView()
                Text("Writing your notes…").foregroundStyle(Color.vlTextSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        } else if let markdown = note?.enhancedNotes, note?.hasEnhancedNotes == true {
            VStack(alignment: .leading, spacing: 14) {
                MarkdownView(markdown: markdown)
                Button { Task { await recorder.enhance(noteID: noteID) } } label: {
                    Label("Regenerate notes", systemImage: "sparkles")
                }
                .buttonStyle(VLSecondaryButtonStyle())
                .disabled(!recorder.canEnhance(noteID))
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "sparkles").font(.system(size: 26)).foregroundStyle(Color.vlAccentHover)
                Text(isRecordingThis ? "Your notes are written when the meeting stops."
                     : segments.isEmpty ? "Record a meeting and AgentPanda writes the notes."
                     : "No notes yet.")
                    .foregroundStyle(Color.vlTextSecondary)
                    .multilineTextAlignment(.center)
                if !isRecordingThis && !segments.isEmpty {
                    Button { Task { await recorder.enhance(noteID: noteID) } } label: {
                        Label("Write notes", systemImage: "sparkles")
                    }
                    .buttonStyle(VLAccentButtonStyle())
                    .disabled(!recorder.canEnhance(noteID))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 30)
        }
    }

    @ViewBuilder
    private var transcriptContent: some View {
        let turns = NoteEnhancer.turns(from: segments)
        let interim = isRecordingThis ? recorder.interim : ""
        if turns.isEmpty && interim.isEmpty {
            Text(isRecordingThis ? "Listening…" : "No transcript.")
                .foregroundStyle(Color.vlTextSecondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 30)
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                    TurnBubble(label: turn.label, text: turn.text, time: NoteEnhancer.timestamp(ms: turn.startMs),
                               isInterim: false)
                }
                if !interim.isEmpty {
                    TurnBubble(label: "…", text: interim, time: nil, isInterim: true)
                }
            }
        }
    }

    private var menu: some View {
        Menu {
            if let note {
                ShareLink(item: NotesStore.markdown(for: note, segments: segments),
                          subject: Text(note.displayTitle)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button { UIPasteboard.general.string = note.enhancedNotes ?? "" } label: {
                    Label("Copy notes", systemImage: "doc.on.doc")
                }
                .disabled(!note.hasEnhancedNotes)
                Button { UIPasteboard.general.string = NoteEnhancer.transcriptText(segments) } label: {
                    Label("Copy transcript", systemImage: "text.quote")
                }
                .disabled(segments.isEmpty)
                Divider()
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(isRecordingThis)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { store.note(id: noteID)?.title ?? "" },
            set: { newValue in
                guard var current = store.note(id: noteID) else { return }
                current.title = newValue.replacingOccurrences(of: "\n", with: " ")
                store.scheduleSave(current)
            }
        )
    }
}

// MARK: - Small pieces

struct NoteRow: View {
    let note: Note
    var enhancing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(note.displayTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
                    .lineLimit(1)
                Spacer()
                if enhancing { ProgressView().controlSize(.small) }
            }
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Color.vlTextSecondary)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        var parts = [note.listDate.formatted(date: .abbreviated, time: .shortened)]
        if let start = note.startedAt, let end = note.endedAt, end > start {
            parts.append(ElapsedText.format(end.timeIntervalSince(start)))
        }
        return parts.joined(separator: " · ")
    }
}

private struct TurnBubble: View {
    /// "Speaker 2"
    let label: String
    let text: String
    let time: String?
    let isInterim: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(SpeakerColors.color(for: label)).frame(width: 7, height: 7)
                Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(SpeakerColors.color(for: label))
                if let time {
                    Text(time).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.vlTextSecondary)
                }
            }
            Text(text)
                .font(.system(size: 15))
                .italic(isInterim)
                .foregroundStyle(isInterim ? Color.vlTextSecondary : Color.vlTextPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.vlControlBg))
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Chip: View {
    let icon: String
    let text: String
    var body: some View {
        Label(text, systemImage: icon)
            .font(.system(size: 13))
            .foregroundStyle(Color.vlTextSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
    }
}

private struct ErrorBanner: View {
    let text: String
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.vlError)
            Text(text).font(.system(size: 14)).foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark").foregroundStyle(Color.vlTextSecondary) }
                .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(Color.vlError.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A red dot that breathes while recording.
struct PulsingDot: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Circle()
                .fill(Color.vlError)
                .frame(width: 10, height: 10)
                .opacity(0.55 + 0.45 * (0.5 + 0.5 * sin(t * 2 * .pi / 1.4)))
        }
        .frame(width: 10, height: 10)
    }
}

/// "12:34" since a date, ticking every second.
struct ElapsedText: View {
    let since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.format(since.map { context.date.timeIntervalSince($0) } ?? 0))
                .font(.system(size: 14).monospacedDigit())
                .foregroundStyle(Color.vlTextSecondary)
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// A steady colour per speaker, so a busy room is easy to follow (same palette as the Mac).
enum SpeakerColors {
    static let palette: [Color] = [
        Color(hex: 0xFFB800), Color(hex: 0x7DD3FC), Color(hex: 0xF9A8D4), Color(hex: 0x86EFAC),
        Color(hex: 0xC4B5FD), Color(hex: 0xFDBA74), Color(hex: 0x5EEAD4), Color(hex: 0xFCA5A5),
    ]

    static func color(for name: String) -> Color {
        // Stable across launches (String.hashValue isn't).
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[sum % palette.count]
    }
}
