import SwiftUI
import AppKit

/// A single note: title, the user's own notes, AI-enhanced notes, the live/saved
/// transcript, and the record / generate controls.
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
    @State private var showTranscript = true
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
                    controlPill.padding(.bottom, 18)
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

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showTranscript.toggle() }
            } label: {
                Label("Transcript", systemImage: "text.bubble")
            }
            .buttonStyle(VLSecondaryButtonStyle())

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
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color.vlTextPrimary)

            metaRow
            tabPicker

            Group {
                switch tab {
                case .myNotes:
                    editor(text: binding(\.userNotes, default: ""),
                           placeholder: "Write notes during the meeting — Zibi enhances them with the transcript.")
                case .enhanced:
                    enhancedContent
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 80) // room for the floating control pill
        .frame(maxWidth: 780)
        .frame(maxWidth: .infinity)
    }

    private var metaRow: some View {
        HStack(spacing: 8) {
            if let note {
                Chip(icon: "calendar", text: Self.dateText(note))
                if let start = note.startedAt, let end = note.endedAt, end > start {
                    Chip(icon: "clock", text: ElapsedText.format(end.timeIntervalSince(start)))
                }
                Menu {
                    Button("None") { update { $0.folderID = nil } }
                    ForEach(store.folders) { folder in
                        Button(folder.name) { update { $0.folderID = folder.id } }
                    }
                } label: {
                    Chip(icon: "folder", text: store.folders.first { $0.id == note.folderID }?.name ?? "Add to folder")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            Spacer()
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
                .font(.system(size: 12, weight: .medium))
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
                Text("Writing your notes…").font(.system(size: 13)).foregroundStyle(Color.vlTextSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        } else if let markdown = note?.enhancedNotes, note?.hasEnhancedNotes == true {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer()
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
                Image(systemName: "sparkles").font(.system(size: 26)).foregroundStyle(Color.vlAccentHover)
                Text(appState.isLLMConfigured
                     ? "Enhanced notes appear here after the meeting. You can also generate them any time."
                     : "Sign in to Zibi to generate notes.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.vlTextSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        }
    }

    private func editor(text: Binding<String>, placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty && !placeholder.isEmpty {
                Text(placeholder)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.vlTextSecondary.opacity(0.7))
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(.system(size: 14))
                .foregroundStyle(Color.vlTextPrimary)
                .scrollContentBackground(.hidden)
                .lineSpacing(3)
        }
    }

    // MARK: - Control pill

    @ViewBuilder
    private var controlPill: some View {
        HStack(spacing: 10) {
            if isRecordingThis && recorder.state == .stopping {
                ProgressView().controlSize(.small)
                Text("Finishing transcript…").font(.system(size: 12)).foregroundStyle(Color.vlTextSecondary)
            } else if isRecordingThis {
                PulsingDot()
                Text("Recording").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.vlTextPrimary)
                ElapsedText(since: recorder.recordingStartedAt)
                Button {
                    Task { await recorder.stop() }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(VLSecondaryButtonStyle())
            } else if recorder.state != .idle {
                Image(systemName: "record.circle").foregroundStyle(Color.vlError)
                Text("Another note is recording").font(.system(size: 12)).foregroundStyle(Color.vlTextSecondary)
            } else {
                Button {
                    Task { await recorder.start(noteID: noteID) }
                } label: {
                    Label(segments.isEmpty ? "Start recording" : "Resume recording", systemImage: "record.circle")
                }
                .buttonStyle(VLAccentButtonStyle())

                Button {
                    Task { await recorder.enhance(noteID: noteID) }
                } label: {
                    if isEnhancing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(note?.hasEnhancedNotes == true ? "Regenerate notes" : "Generate notes",
                              systemImage: "sparkles")
                    }
                }
                .buttonStyle(VLSecondaryButtonStyle())
                .disabled(!recorder.canEnhance(noteID))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.vlControlBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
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
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
}

private struct Chip: View {
    let icon: String
    let text: String
    var body: some View {
        Label(text, systemImage: icon)
            .font(.system(size: 12))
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
                Text("Transcript").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.vlTextPrimary)
                Spacer()
                if isRecording {
                    HStack(spacing: 5) { PulsingDot(); Text("Live").font(.system(size: 11)) }
                        .foregroundStyle(Color.vlTextSecondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(Color.vlCardBorder).frame(height: 1)

            if turns.isEmpty && interimMe.isEmpty && interimThem.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble").font(.system(size: 22))
                    Text(isRecording ? "Listening…" : "The transcript appears here while you record.")
                        .font(.system(size: 12))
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
                Text(label).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(speaker == .them ? SpeakerColors.color(for: label) : Color.vlTextSecondary)
                if let time { Text(time).font(.system(size: 10, design: .monospaced)) }
            }
            .foregroundStyle(Color.vlTextSecondary)
            Text(text)
                .font(.system(size: 12.5))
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
        Color(hex: 0xFFB800), Color(hex: 0x7DD3FC), Color(hex: 0xF9A8D4), Color(hex: 0x86EFAC),
        Color(hex: 0xC4B5FD), Color(hex: 0xFDBA74), Color(hex: 0x5EEAD4), Color(hex: 0xFCA5A5),
    ]

    static func color(for name: String) -> Color {
        // Stable across launches (String.hashValue isn't).
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[sum % palette.count]
    }
}
