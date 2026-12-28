import SwiftUI
import AppKit

/// A single note, laid out like Granola's: a big title, one toolbar (My notes / Enhanced,
/// transcript, date, folder, and the recording pill or Start on the right), the notes, and
/// "Ask anything" about this meeting at the bottom. The live transcript stays out of the way
/// unless you open it (the quote button), so writing notes during a call gets the whole width.
///
/// The store is the single source of truth — every edit goes through
/// `store.scheduleSave`, which updates memory immediately and persists debounced.
struct NoteDetailView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    let noteID: UUID
    var backTitle = "Home"
    let onBack: () -> Void

    private enum Tab { case myNotes, enhanced, transcript }

    @State private var tab: Tab = .myNotes
    @State private var editingEnhanced = false
    @State private var asking = false
    @State private var askedQuestion = ""
    @State private var askAnswer: String?
    @State private var savedSegments: [TranscriptSegment] = []
    @State private var confirmDelete = false

    private var note: Note? { store.note(id: noteID) }
    private var isRecordingThis: Bool { recorder.activeNoteID == noteID && recorder.state != .idle }
    private var isEnhancing: Bool { recorder.enhancingNoteIDs.contains(noteID) }
    private var segments: [TranscriptSegment] { isRecordingThis ? recorder.segments : savedSegments }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack(alignment: .bottom) {
                mainColumn
                askArea
            }
        }
        .task(id: noteID) {
            savedSegments = await store.fetchSegments(noteID: noteID)
            if note?.hasEnhancedNotes == true { tab = .enhanced }
        }
        .onChange(of: recorder.state) { state in
            // Recording finished → reload the now-saved transcript.
            if state == .idle {
                Task { savedSegments = await store.fetchSegments(noteID: noteID) }
            }
        }
        .onChange(of: isEnhancing) { enhancing in
            if enhancing { tab = .enhanced; editingEnhanced = false }
        }
        .alert("Delete “\(note?.displayTitle ?? "")”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                onBack()
                Task { await store.deleteNote(id: noteID) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The notes and transcript are deleted permanently.")
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onBack) {
                Label(backTitle, systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.vlTextSecondary)

            Spacer()

            Menu {
                Menu("Move to Folder") {
                    Button("None") { update { $0.folderID = nil } }
                    ForEach(store.folders) { folder in
                        Button(folder.name) { update { $0.folderID = folder.id } }
                    }
                }
                Button("Copy Notes") { copyToPasteboard(note?.enhancedNotes ?? note?.userNotes ?? "") }
                Button("Copy Transcript") { copyToPasteboard(NoteEnhancer.transcriptText(segments)) }
                Divider()
                Button("Delete Note…", role: .destructive) { confirmDelete = true }
                    .disabled(isRecordingThis)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28)
        }
        // In the note's column, so "Home" starts where the title does and "…" ends with the toolbar.
        .padding(.horizontal, VLPage.horizontal)
        .padding(.top, 34)
        .padding(.bottom, 10)
        .frame(maxWidth: VLPage.readingWidth)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Main column

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let error = recorder.lastError {
                Banner(icon: "exclamationmark.triangle.fill", tint: .vlError, text: error,
                       actionTitle: "Dismiss", action: { recorder.lastError = nil })
            }

            // Wraps a long title onto more lines instead of cutting it off at the column's edge.
            TextField("New note", text: binding(\.title, default: ""), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...3)
                .font(.vl(32))
                .tracking(-0.4)
                .foregroundStyle(Color.vlTextPrimary)

            toolbar
                .padding(.bottom, 8)

            Group {
                switch tab {
                case .myNotes:
                    editor(text: binding(\.userNotes, default: ""),
                           placeholder: "Write notes. AgentPanda adds the rest from the meeting when it ends.")
                case .enhanced:
                    enhancedContent
                case .transcript:
                    TranscriptView(segments: segments,
                                   interimMe: isRecordingThis ? recorder.interimMe : "",
                                   interimThem: isRecordingThis ? recorder.interimThem : "",
                                   isRecording: isRecordingThis,
                                   startedAt: note?.startedAt,
                                   myName: note?.selfName ?? appState.profileName)
                }
            }
            // The column's full width, so the Enhanced tab's buttons end where the toolbar does.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, VLPage.horizontal)
        .padding(.bottom, askAnswer == nil ? 96 : 330) // room for "Ask anything" (and its answer)
        .frame(maxWidth: VLPage.readingWidth)
        .frame(maxWidth: .infinity)
    }

    /// My notes / Enhanced, the transcript button, date, folder — and on the right the recording
    /// pill while recording, else Start / Resume.
    private var toolbar: some View {
        HStack(spacing: 6) {
            tabPicker
            if let note {
                // Gives up words before the toolbar runs past the note's column (a narrow window):
                // the date and length, then the date, then only the icon, with it all in the tooltip.
                ViewThatFits(in: .horizontal) {
                    Chip(icon: "calendar", text: Self.dateText(note) + durationText(note)).fixedSize()
                    Chip(icon: "calendar", text: Self.dateText(note)).fixedSize()
                    Image(systemName: "calendar")
                        .font(.vl(12))
                        .foregroundStyle(Color.vlTextSecondary)
                        .frame(width: 30, height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                }
                .layoutPriority(-1)
                .help(Self.dateText(note) + durationText(note))
                Menu {
                    Button("None") { update { $0.folderID = nil } }
                    ForEach(store.folders) { folder in
                        Button(folder.name) { update { $0.folderID = folder.id } }
                    }
                } label: {
                    if let name = store.folders.first(where: { $0.id == note.folderID })?.name {
                        Chip(icon: "folder", text: name)
                    } else {
                        Image(systemName: "folder.badge.plus")
                            .font(.vl(12))
                            .foregroundStyle(Color.vlTextSecondary)
                            .frame(width: 30, height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add to folder")
                AttendanceButton(note: note, recorder: recorder, isRecording: isRecordingThis)
            }
            Spacer(minLength: 8)
            sessionControls
        }
    }

    private var tabPicker: some View {
        HStack(spacing: 4) {
            tabButton("My notes", icon: "pencil", tab: .myNotes)
            tabButton("Enhanced", icon: "sparkles", tab: .enhanced)
            tabButton("Transcript", icon: "quote.bubble", tab: .transcript)
        }
        .padding(3)
        .background(Color.vlSidebarBg, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.vlCardBorder, lineWidth: 1))
    }

    private func tabButton(_ title: String, icon: String, tab target: Tab) -> some View {
        Button {
            tab = target
        } label: {
            Label(title, systemImage: icon)
                .font(.vl(12, .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .foregroundStyle(tab == target ? Color.vlTextPrimary : Color.vlTextSecondary)
                .background(RoundedRectangle(cornerRadius: 7).fill(tab == target ? Color.vlControlBg : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var enhancedContent: some View {
        if isEnhancing {
            VStack(spacing: 10) {
                ProgressView()
                Text("Writing your notes…").font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        } else if let markdown = note?.enhancedNotes, note?.hasEnhancedNotes == true {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer()
                    generateButton
                    Button(editingEnhanced ? "Done" : "Edit") { editingEnhanced.toggle() }
                        .buttonStyle(VLSecondaryButtonStyle())
                    Button("Copy") { copyToPasteboard(markdown) }
                        .buttonStyle(VLSecondaryButtonStyle())
                }
                if editingEnhanced {
                    editor(text: binding(\.enhancedNotes, default: ""), placeholder: "")
                } else {
                    ScrollView { MarkdownView(markdown: markdown).padding(.bottom, 20) }
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "sparkles").font(.vl(26)).foregroundStyle(Color.vlAccentHover)
                Text(appState.isLLMConfigured
                     ? "Enhanced notes appear here after the meeting. You can also generate them any time."
                     : "Sign in to AgentPanda to generate notes.")
                    .font(.vl(13))
                    .foregroundStyle(Color.vlTextSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                if appState.isLLMConfigured && !isRecordingThis {
                    generateButton.padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        }
    }

    private func editor(text: Binding<String>, placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty && !placeholder.isEmpty {
                Text(placeholder)
                    .font(.vl(14))
                    .foregroundStyle(Color.vlTextSecondary.opacity(0.7))
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(.vl(14))
                .foregroundStyle(Color.vlTextPrimary)
                .scrollContentBackground(.hidden)
                .lineSpacing(3)
        }
    }

    // MARK: - Recording controls

    @ViewBuilder
    private var sessionControls: some View {
        if isRecordingThis && recorder.state == .stopping {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Finishing…").font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
            }
        } else if isRecordingThis {
            // Granola-style pill: a live waveform, the time, and a stop square.
            HStack(spacing: 10) {
                RecordingBars()
                ElapsedText(since: recorder.recordingStartedAt)
                Button {
                    Task { await recorder.stop() }
                } label: {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.vlTextPrimary.opacity(0.85))
                        .frame(width: 11, height: 11)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.vlControlBg))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Stop recording")
                .accessibilityLabel("Stop recording")
            }
            .padding(.leading, 12)
            .padding(.trailing, 5)
            .frame(height: 32)
            .background(Capsule().fill(Color.vlCardBg))
            .overlay(Capsule().stroke(Color.vlControlBorder, lineWidth: 1))
        } else if recorder.state != .idle {
            Label("Another note is recording", systemImage: "record.circle")
                .font(.vl(12))
                .foregroundStyle(Color.vlTextSecondary)
        } else {
            Button {
                Task { await recorder.start(noteID: noteID) }
            } label: {
                Label(segments.isEmpty ? "Record" : "Resume", systemImage: "record.circle")
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(VLAccentButtonStyle())
            .help(segments.isEmpty ? "Start recording this meeting" : "Keep recording this meeting")
        }
    }

    /// " · 24 min" once a recording has ended.
    private func durationText(_ note: Note) -> String {
        guard !isRecordingThis, let start = note.startedAt, let end = note.endedAt, end > start else { return "" }
        let minutes = max(1, Int((end.timeIntervalSince(start) / 60).rounded()))
        return " · \(minutes) min"
    }

    private var generateButton: some View {
        Button {
            Task { await recorder.enhance(noteID: noteID) }
        } label: {
            Label(note?.hasEnhancedNotes == true ? "Regenerate" : "Generate notes", systemImage: "sparkles")
        }
        .buttonStyle(VLSecondaryButtonStyle())
        .disabled(!recorder.canEnhance(noteID))
    }

    // MARK: - Ask anything

    /// "Ask anything" about this meeting, with the answer in a card just above the bar.
    private var askArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let answer = askAnswer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(askedQuestion)
                            .font(.vl(12, .medium))
                            .foregroundStyle(Color.vlTextSecondary)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            askAnswer = nil
                        } label: {
                            Image(systemName: "xmark").font(.vl(11, .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.vlTextSecondary)
                        .help("Close")
                    }
                    ScrollView {
                        MarkdownView(markdown: answer)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }
                .padding(16)
                .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.vlCardBorder, lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 14, y: 4)
            }
            AskBar(appState: appState, isBusy: asking,
                   placeholder: isRecordingThis ? "Ask anything about this meeting so far" : "Ask anything") { question in
                Task { await ask(question) }
            }
        }
        .padding(.horizontal, VLPage.horizontal)
        .padding(.bottom, 20)
        .frame(maxWidth: VLPage.readingWidth)
    }

    private static let askPrompt = """
    You answer questions about one meeting from its notes and transcript. The transcript labels \
    the user "Me" and the others by name, "Speaker N" or "Them". Answer briefly, only from what is \
    there, and say so when it isn't. Answer in the language of the question (Hinglish in Roman \
    script when asked in Hinglish). Markdown is fine.
    """

    private func ask(_ question: String) async {
        askedQuestion = question
        guard appState.isLLMConfigured else {
            askAnswer = "Sign in to AgentPanda to ask about this meeting."
            return
        }
        asking = true
        defer { asking = false }
        var context = "Meeting: \(note?.displayTitle ?? "")"
        if let mine = note?.userNotes.trimmingCharacters(in: .whitespacesAndNewlines), !mine.isEmpty {
            context += "\n\nMy notes:\n\(mine)"
        }
        if let ai = note?.enhancedNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !ai.isEmpty {
            context += "\n\nAI notes:\n\(ai)"
        }
        let transcript = NoteEnhancer.transcriptText(segments)
        context += "\n\nTranscript:\n" + (transcript.isEmpty ? "(none yet)" : transcript)
        let messages = [["role": "system", "content": Self.askPrompt],
                        ["role": "user", "content": context + "\n\nQuestion: \(question)"]]
        do {
            askAnswer = try await appState.llmService.chat(messages: messages, temperature: 0.3)
        } catch let error as APIError {
            askAnswer = "Couldn't get an answer: \(error.userMessage)"
        } catch {
            askAnswer = "Couldn't get an answer: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func binding(_ keyPath: WritableKeyPath<Note, String>, default fallback: String) -> Binding<String> {
        Binding(
            get: { store.note(id: noteID)?[keyPath: keyPath] ?? fallback },
            set: { newValue in update { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func binding(_ keyPath: WritableKeyPath<Note, String?>, default fallback: String) -> Binding<String> {
        Binding(
            get: { store.note(id: noteID)?[keyPath: keyPath] ?? fallback },
            set: { newValue in update { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func update(_ change: (inout Note) -> Void) {
        guard var current = store.note(id: noteID) else { return }
        change(&current)
        store.scheduleSave(current)
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static func dateText(_ note: Note) -> String {
        let date = note.listDate
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        if Calendar.current.isDateInToday(date) {
            return "Today " + formatter.string(from: date)
        }
        if Calendar.current.isDateInYesterday(date) {
            return "Yesterday " + formatter.string(from: date)
        }
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
}

private struct Chip: View {
    let icon: String
    let text: String
    var body: some View {
        Label(text, systemImage: icon)
            .font(.vl(12))
            .foregroundStyle(Color.vlTextSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.vlControlBorder, lineWidth: 1))
    }
}

// MARK: - Transcript panel

/// The meeting's transcript in the note's own column, Granola-style (the user's screenshot,
/// 2026-12-19): each speaker's run under their name, each line a bubble, and the clock time in the
/// left margin when the minute changes. The user's lines say "<name>'s mic" in green; names from
/// Google Meet (the extension) get a steady colour; voices without a name stay "Speaker 2" in grey.
/// While recording, a line on top says whether Google Meet is giving names.
struct TranscriptView: View {
    let segments: [TranscriptSegment]
    let interimMe: String
    let interimThem: String
    let isRecording: Bool
    /// When the recording began, for the margin's clock times (offsets without it).
    let startedAt: Date?
    /// The user's name ("" for none): their lines read "<name>'s mic".
    let myName: String
    @ObservedObject var meet: MeetExtensionBridge = .shared

    private static let gutter: CGFloat = 52

    /// A run of lines from one voice: the user, a named person, or an unnamed voice.
    struct Block: Equatable {
        let speaker: Speaker
        /// Google Meet's name or Deepgram's "Speaker N"; nil for an unnamed other side.
        let name: String?
        let startMs: Int
        var lines: [String]
    }

    /// Consecutive lines of one voice, in time order. A pause of over a minute starts a new block,
    /// so the margin's times stay close to what they label.
    static func blocks(from segments: [TranscriptSegment]) -> [Block] {
        var blocks: [Block] = []
        var lastEndMs = 0
        for segment in segments.sorted(by: { $0.startMs < $1.startMs }) {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let name = segment.speaker == .me ? nil : segment.speakerName
            if let last = blocks.last, last.speaker == segment.speaker, last.name == name,
               segment.startMs - lastEndMs <= 60_000 {
                blocks[blocks.count - 1].lines.append(text)
            } else {
                blocks.append(Block(speaker: segment.speaker, name: name, startMs: segment.startMs, lines: [text]))
            }
            lastEndMs = max(lastEndMs, segment.endMs)
        }
        return blocks
    }

    /// Whether a name came from Google Meet (not Deepgram's "Speaker 2").
    static func isPersonName(_ name: String?) -> Bool {
        guard let name, !name.isEmpty else { return false }
        return name.range(of: #"^Speaker \d+$"#, options: .regularExpression) == nil
    }

    var body: some View {
        let blocks = Self.blocks(from: segments)
        VStack(alignment: .leading, spacing: 12) {
            if isRecording { meetStatus }
            if blocks.isEmpty && interimMe.isEmpty && interimThem.isEmpty {
                Text(isRecording ? "Listening…" : "No transcript for this note yet.")
                    .font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                                blockView(block, time: marginTime(block, previous: index > 0 ? blocks[index - 1] : nil))
                            }
                            if !interimThem.isEmpty {
                                blockView(Block(speaker: .them, name: nil, startMs: 0, lines: [interimThem]), time: nil, live: true)
                            }
                            if !interimMe.isEmpty {
                                blockView(Block(speaker: .me, name: nil, startMs: 0, lines: [interimMe]), time: nil, live: true)
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.vertical, 6)
                    }
                    .onChange(of: segments.count) { _ in
                        if isRecording { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
                    }
                }
            }
        }
    }

    private func blockView(_ block: Block, time: String?, live: Bool = false) -> some View {
        let style = Self.style(for: block, myName: myName)
        return VStack(alignment: .leading, spacing: 5) {
            Text(style.label)
                .font(.vl(12.5, .medium))
                .foregroundStyle(style.labelColor)
                .padding(.leading, Self.gutter)
            ForEach(Array(block.lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(index == 0 ? (time ?? "") : "")
                        .font(.vlMono(11))
                        .foregroundStyle(Color.vlTextSecondary)
                        .frame(width: Self.gutter - 10, alignment: .trailing)
                        .padding(.trailing, 10)
                    Text(line)
                        .font(.vl(13.5))
                        .italic(live)
                        .foregroundStyle(live ? Color.vlTextSecondary : Color.vlTextPrimary)
                        .lineSpacing(3)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(style.bubble))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The label and colours of a block's speaker.
    static func style(for block: Block, myName: String) -> (label: String, labelColor: Color, bubble: Color) {
        if block.speaker == .me {
            let name = myName.trimmingCharacters(in: .whitespacesAndNewlines)
            return (name.isEmpty ? "Your mic" : "\(name)'s mic", Color.vlAccent, Color.vlAccent.opacity(0.16))
        }
        if isPersonName(block.name), let name = block.name {
            let color = SpeakerColors.color(for: name)
            return (name, color, color.opacity(0.13))
        }
        return (block.name ?? "Other side", Color.vlTextSecondary, Color.vlControlBg)
    }

    /// The clock time (or offset) for a block, shown when its minute differs from the last block's.
    private func marginTime(_ block: Block, previous: Block?) -> String? {
        let minute = { (b: Block) in b.startMs / 60_000 }
        if let previous, minute(previous) == minute(block) { return nil }
        guard let startedAt else { return NoteEnhancer.timestamp(ms: block.startMs) }
        let date = startedAt.addingTimeInterval(Double(block.startMs) / 1000)
        return date.clockTime
    }

    /// While recording: whether Google Meet is giving names, so a call without them is noticed.
    @ViewBuilder
    private var meetStatus: some View {
        let (dot, text): (Color, String) = {
            if meet.isConnected && meet.inMeeting {
                let people = meet.participantCount == 1 ? "1 person" : "\(meet.participantCount) people"
                return (.vlSuccess, "Names from Google Meet · \(people)")
            }
            if meet.isConnected { return (.vlTextSecondary, "Extension on. Join the call in Chrome.") }
            return (.vlTextSecondary, "No names from Google Meet.")
        }()
        HStack(spacing: 7) {
            Circle().fill(dot).frame(width: 7, height: 7)
            Text(text).font(.vl(12)).foregroundStyle(Color.vlTextSecondary).lineLimit(1)
            if !meet.isConnected {
                Button("Add to Chrome") { MeetExtensionBridge.openWebStore() }
                    .buttonStyle(.plain)
                    .font(.vl(12, .bold))
                    .foregroundStyle(Color.vlAccent)
            }
        }
        .padding(.leading, Self.gutter)
    }
}

/// A steady colour per person, so a busy call is easy to follow.
enum SpeakerColors {
    /// No green: green means the user's own mic in the transcript.
    static let palette: [Color] = [
        Color(hex: 0xA5B4FC), Color(hex: 0x7DD3FC), Color(hex: 0xF9A8D4), Color(hex: 0xF0ABFC),
        Color(hex: 0xC4B5FD), Color(hex: 0xFDBA74), Color(hex: 0x5EEAD4), Color(hex: 0xFCA5A5),
    ]

    static func color(for name: String) -> Color {
        // Stable across launches (String.hashValue isn't).
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[sum % palette.count]
    }
}

/// The recording pill's live waveform: a row of bars rising and falling, in the accent green.
private struct RecordingBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<7, id: \.self) { i in
                    let wave = abs(sin(t * 5.2 + Double(i) * 0.9)) * abs(sin(t * 2.3 + Double(i) * 1.7))
                    Capsule()
                        .fill(Color.vlAccent)
                        .frame(width: 2, height: reduceMotion ? 6 : 3 + 11 * wave)
                }
            }
            .frame(height: 16)
        }
        .accessibilityHidden(true)
    }
}
