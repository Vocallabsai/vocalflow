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

    private enum Tab { case myNotes, enhanced }

    @State private var tab: Tab = .myNotes
    @State private var editingEnhanced = false
    @State private var showTranscript = false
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
            HStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    mainColumn
                    askArea
                }
                if showTranscript {
                    TranscriptPanel(segments: segments,
                                    interimMe: isRecordingThis ? recorder.interimMe : "",
                                    interimThem: isRecordingThis ? recorder.interimThem : "",
                                    isRecording: isRecordingThis)
                        .frame(width: 330)
                        .transition(.move(edge: .trailing))
                }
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
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 34)
        .padding(.bottom, 8)
    }

    // MARK: - Main column

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error = recorder.lastError {
                Banner(icon: "exclamationmark.triangle.fill", tint: .vlError, text: error,
                       actionTitle: "Dismiss", action: { recorder.lastError = nil })
            }

            TextField("New note", text: binding(\.title, default: ""))
                .textFieldStyle(.plain)
                .font(.vl(32))
                .tracking(-0.4)
                .foregroundStyle(Color.vlTextPrimary)

            toolbar
                .padding(.bottom, 4)

            Group {
                switch tab {
                case .myNotes:
                    editor(text: binding(\.userNotes, default: ""),
                           placeholder: "Write notes. Panda adds the rest from the meeting when it ends.")
                case .enhanced:
                    enhancedContent
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, VLPage.horizontal)
        .padding(.bottom, askAnswer == nil ? 96 : 330) // room for "Ask anything" (and its answer)
        .frame(maxWidth: VLPage.readingWidth)
        .frame(maxWidth: .infinity)
    }

    /// My notes / Enhanced, the transcript button, date, folder — and on the right the recording
    /// pill while recording, else Start / Resume.
    private var toolbar: some View {
        HStack(spacing: 8) {
            tabPicker
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showTranscript.toggle() }
            } label: {
                Image(systemName: "quote.closing")
                    .font(.vl(12, .medium))
                    .foregroundStyle(showTranscript ? Color.vlTextPrimary : Color.vlTextSecondary)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(showTranscript ? Color.vlControlBg : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showTranscript ? "Hide the transcript" : "Show the transcript")
            if let note {
                Chip(icon: "calendar", text: Self.dateText(note) + durationText(note))
                    .lineLimit(1)
                    .fixedSize()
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
            }
            Spacer(minLength: 8)
            sessionControls
        }
    }

    private var tabPicker: some View {
        HStack(spacing: 4) {
            tabButton("My notes", icon: "pencil", tab: .myNotes)
            tabButton("Enhanced", icon: "sparkles", tab: .enhanced)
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
                .padding(.horizontal, 10)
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
                     : "Sign in to Panda to generate notes.")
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
            askAnswer = "Sign in to Panda to ask about this meeting."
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

private struct TranscriptPanel: View {
    let segments: [TranscriptSegment]
    let interimMe: String
    let interimThem: String
    let isRecording: Bool
    var body: some View {
        let turns = NoteEnhancer.turns(from: segments)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transcript").font(.vl(13, .semibold)).foregroundStyle(Color.vlTextPrimary)
                Spacer()
                if isRecording {
                    HStack(spacing: 5) { PulsingDot(); Text("Live").font(.vl(11)) }
                        .foregroundStyle(Color.vlTextSecondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(Color.vlCardBorder).frame(height: 1)

            if turns.isEmpty && interimMe.isEmpty && interimThem.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble").font(.vl(22))
                    Text(isRecording ? "Listening…" : "The transcript appears here while you record.")
                        .font(.vl(12))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(Color.vlTextSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                                TurnBubble(speaker: turn.speaker, label: turn.label, text: turn.text,
                                           time: NoteEnhancer.timestamp(ms: turn.startMs), isInterim: false)
                            }
                            if !interimThem.isEmpty {
                                TurnBubble(speaker: .them, label: Speaker.them.displayName,
                                           text: interimThem, time: nil, isInterim: true)
                            }
                            if !interimMe.isEmpty {
                                TurnBubble(speaker: .me, label: Speaker.me.displayName, text: interimMe, time: nil, isInterim: true)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(12)
                    }
                    .onChange(of: segments.count) { _ in
                        withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
        .background(Color.vlSidebarBg)
        .overlay(alignment: .leading) { Rectangle().fill(Color.vlCardBorder).frame(width: 1) }
    }
}

private struct TurnBubble: View {
    let speaker: Speaker
    /// "Priya", "Speaker 2", "Me" or "Them".
    let label: String
    let text: String
    let time: String?
    let isInterim: Bool

    var body: some View {
        VStack(alignment: speaker == .me ? .trailing : .leading, spacing: 3) {
            HStack(spacing: 6) {
                if speaker == .them {
                    Circle().fill(SpeakerColors.color(for: label)).frame(width: 7, height: 7)
                }
                Text(label).font(.vl(10, .semibold))
                    .foregroundStyle(speaker == .them ? SpeakerColors.color(for: label) : Color.vlTextSecondary)
                if let time { Text(time).font(.vlMono(10)) }
            }
            .foregroundStyle(Color.vlTextSecondary)
            Text(text)
                .font(.vl(12.5))
                .italic(isInterim)
                .foregroundStyle(isInterim ? Color.vlTextSecondary : Color.vlTextPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(speaker == .me ? Color.vlAccent.opacity(0.28) : Color.vlControlBg)
                )
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: speaker == .me ? .trailing : .leading)
    }
}

/// A steady colour per person, so a busy call is easy to follow.
enum SpeakerColors {
    static let palette: [Color] = [
        Color(hex: 0xA5B4FC), Color(hex: 0x7DD3FC), Color(hex: 0xF9A8D4), Color(hex: 0x86EFAC),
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
