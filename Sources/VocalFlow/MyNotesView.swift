import SwiftUI
import AppKit

/// "My notes" space: page header, an Ask bar that chats over your notes, one-click
/// recipes, and every note grouped by day.
struct MyNotesPage: View {
    @ObservedObject var appState: AppState
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    @ObservedObject var chat: NotesChatStore

    @AppStorage("my_notes_intro_dismissed") private var introDismissed = false
    @State private var notePendingDelete: Note?

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                    .padding(.top, 54)
                    .padding(.bottom, 26)

                if !introDismissed {
                    privacyCard.padding(.bottom, 26)
                }

                AskBar(appState: appState, isBusy: chat.isThinking) { question in
                    router.route = .chat
                    Task { await chat.ask(question) }
                }
                RecipeChips { recipe in
                    router.route = .chat
                    Task { await chat.ask(recipe: recipe) }
                }
                .padding(.top, 12)

                Rectangle().fill(Color.vlCardBorder).frame(height: 1).padding(.vertical, 26)

                HStack {
                    Label("Notes", systemImage: "doc.text")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.vlTextPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                    Spacer()
                    Button {
                        Task {
                            let note = await store.createNote()
                            router.openNoteID = note.id
                        }
                    } label: {
                        Label("New note", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(VLSecondaryButtonStyle())
                    Button {
                        Task {
                            let note = await store.createNote()
                            router.openNoteID = note.id
                            await recorder.start(noteID: note.id)
                        }
                    } label: {
                        Label("Start meeting", systemImage: "record.circle")
                    }
                    .buttonStyle(VLAccentButtonStyle())
                    .disabled(recorder.state != .idle)
                }
                .padding(.bottom, 14)

                notesList
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 40)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .alert("Delete “\(notePendingDelete?.displayTitle ?? "")”?",
               isPresented: Binding(get: { notePendingDelete != nil },
                                    set: { if !$0 { notePendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let note = notePendingDelete { Task { await store.deleteNote(id: note.id) } }
                notePendingDelete = nil
            }
            Button("Cancel", role: .cancel) { notePendingDelete = nil }
        } message: {
            Text("The notes and transcript are deleted permanently.")
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.vlControlBg)
                RoundedRectangle(cornerRadius: 9).stroke(Color.vlControlBorder, lineWidth: 1)
                Image(systemName: "lock.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.vlTextSecondary)
            }
            .frame(width: 36, height: 36)
            .padding(.bottom, 6)

            Text("My notes")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(Color.vlTextPrimary)
            Text("All your meeting notes, in one place.")
                .font(.system(size: 14))
                .foregroundStyle(Color.vlTextSecondary)
            Label("Private to you", systemImage: "lock.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.vlTextSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var privacyCard: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Your private space")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
                Text("Notes are saved only on this Mac. Audio is never stored — only the transcript and notes.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.vlTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button {
                withAnimation { introDismissed = true }
            } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.vlTextSecondary)
            .help("Dismiss")
        }
        .padding(18)
        .background(Color.vlAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vlAccent.opacity(0.30), lineWidth: 1))
    }

    // MARK: - Notes list

    @ViewBuilder
    private var notesList: some View {
        let notes = store.notes.sorted { $0.listDate > $1.listDate }
        if notes.isEmpty {
            VStack(spacing: 8) {
                Text("No notes yet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
                Text("Start a meeting and your notes show up here.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.vlTextSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Self.groupByDay(notes), id: \.day) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.dayTitle(group.day))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.vlTextSecondary)
                            .padding(.leading, 10)
                            .padding(.bottom, 6)
                        ForEach(group.notes) { note in
                            MyNotesRow(note: note,
                                       subtitle: subtitle(for: note),
                                       isRecording: recorder.activeNoteID == note.id)
                                .onTapGesture { router.openNoteID = note.id }
                                .contextMenu {
                                    Menu("Move to Folder") {
                                        Button("None") { move(note, to: nil) }
                                        ForEach(store.folders) { f in Button(f.name) { move(note, to: f.id) } }
                                    }
                                    Divider()
                                    Button("Delete Note…", role: .destructive) { notePendingDelete = note }
                                        .disabled(recorder.activeNoteID == note.id)
                                }
                        }
                    }
                }
            }
        }
    }

    private func subtitle(for note: Note) -> String {
        if let folder = store.folders.first(where: { $0.id == note.folderID }) { return "Me · \(folder.name)" }
        return "Me"
    }

    private func move(_ note: Note, to folderID: UUID?) {
        var n = note
        n.folderID = folderID
        store.scheduleSave(n)
    }

    static func groupByDay(_ notes: [Note]) -> [(day: Date, notes: [Note])] {
        let calendar = Calendar.current
        var order: [Date] = []
        var groups: [Date: [Note]] = [:]
        for note in notes {
            let day = calendar.startOfDay(for: note.listDate)
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(note)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateFormat = calendar.isDate(day, equalTo: Date(), toGranularity: .year) ? "EEE d MMM" : "EEE d MMM yyyy"
        return formatter.string(from: day)
    }
}

private struct MyNotesRow: View {
    let note: Note
    let subtitle: String
    let isRecording: Bool
    @State private var hovering = false

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.vlControlBg)
                RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1)
                Image(systemName: isRecording ? "record.circle" : "doc")
                    .font(.system(size: 14))
                    .foregroundStyle(isRecording ? Color.vlError : Color.vlTextSecondary)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(note.displayTitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.vlTextPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.vlTextSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(Self.timeFormatter.string(from: note.listDate))
                .font(.system(size: 13))
                .foregroundStyle(Color.vlTextSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(hovering ? Color.vlCardBg : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: - Ask bar + recipes (shared with the Chat page)

struct AskBar: View {
    @ObservedObject var appState: AppState
    var isBusy: Bool
    var placeholder = "Ask anything about your notes"
    let onSubmit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var showDictationHint = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.vlTextPrimary)
                    .focused($focused)
                    .onSubmit(submit)

                if !appState.currentLLMModel.isEmpty {
                    Text(Self.shortModelName(appState.currentLLMModel))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.vlTextSecondary)
                        .lineLimit(1)
                        .help("Model: \(appState.currentLLMModel) — change it in Settings → AI Polish")
                }

                Button {
                    focused = true
                    showDictationHint = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { showDictationHint = false }
                } label: {
                    Image(systemName: "mic").font(.system(size: 14))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.vlTextSecondary)
                .help("Dictate your question: hold \(appState.selectedHotkey.displayName)")

                Button(action: submit) {
                    ZStack {
                        Circle().fill(canSubmit ? AnyShapeStyle(LinearGradient.vlAccent) : AnyShapeStyle(Color.vlControlBorder))
                        if isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
            .padding(.leading, 22)
            .padding(.trailing, 10)
            .frame(height: 56)
            .background(Color.vlControlBg, in: Capsule())
            .overlay(Capsule().stroke(focused ? Color.vlAccent.opacity(0.6) : Color.vlControlBorder, lineWidth: 1))

            if showDictationHint {
                Text("Hold \(appState.selectedHotkey.displayName) and speak — VocalFlow types your question here.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.vlTextSecondary)
                    .padding(.leading, 22)
                    .transition(.opacity)
            }
        }
    }

    private var canSubmit: Bool {
        !isBusy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard canSubmit else { return }
        let question = text
        text = ""
        onSubmit(question)
    }

    /// "openai/gpt-oss-120b" → "gpt-oss-120b".
    static func shortModelName(_ id: String) -> String {
        id.split(separator: "/").last.map(String.init) ?? id
    }
}

struct RecipeChips: View {
    let onSelect: (NotesChatRecipe) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(NotesChatRecipe.allCases) { recipe in
                Button {
                    onSelect(recipe)
                } label: {
                    Label(recipe.title, systemImage: recipe.icon)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.vlTextSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlCardBorder, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
    }
}
