import Foundation

/// "Ask anything" over the user's meeting notes. Context assembly is pure and
/// unit-tested; `NotesChatStore` owns the conversation and the LLM call.
struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant }
    let id = UUID()
    let role: Role
    var text: String
    var isError = false
}

/// One-click prompts shown under the Ask bar.
enum NotesChatRecipe: String, CaseIterable, Identifiable {
    case weeklyRecap, recentTodos, keyDecisions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .weeklyRecap:  return "Write weekly recap"
        case .recentTodos:  return "List recent to-dos"
        case .keyDecisions: return "Key decisions this month"
        }
    }

    var icon: String {
        switch self {
        case .weeklyRecap:  return "calendar"
        case .recentTodos:  return "checklist"
        case .keyDecisions: return "flag"
        }
    }

    var prompt: String {
        switch self {
        case .weeklyRecap:
            return "Write a recap of my meetings from the last 7 days: what happened, key decisions, and open action items. Group it by topic."
        case .recentTodos:
            return "List every open action item from my meetings in the last 14 days as a checklist, with the owner and the meeting it came from."
        case .keyDecisions:
            return "What were the key decisions made in my meetings over the last 30 days? Give each one with its meeting and date."
        }
    }

    /// Only notes from this many days back are sent with the recipe.
    var lookbackDays: Int {
        switch self {
        case .weeklyRecap:  return 7
        case .recentTodos:  return 14
        case .keyDecisions: return 30
        }
    }
}

enum NotesChat {
    /// ~6k tokens of notes: leaves room for the question and answer inside Groq's
    /// free-tier 8K tokens/minute limit. Newest notes are kept first.
    static let contextCharacterBudget = 24_000
    static let maxHistoryMessages = 4
    static let maxHistoryMessageCharacters = 1_500

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM yyyy, HH:mm"
        return f
    }()

    /// The text the model sees for one note: AI notes if present, else the user's own.
    static func noteBlock(_ note: Note) -> String? {
        let body = (note.hasEnhancedNotes ? note.enhancedNotes ?? "" : note.userNotes)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        return "### \(note.displayTitle) — \(dateFormatter.string(from: note.listDate))\n\(body)"
    }

    /// Newest-first note blocks that fit in `budget` characters, optionally only
    /// notes on/after `since`. A block that doesn't fit is truncated if there's
    /// meaningful room left, otherwise selection stops.
    static func contextBlocks(from notes: [Note], since: Date?, budget: Int = contextCharacterBudget) -> [String] {
        var remaining = budget
        var blocks: [String] = []
        for note in notes.sorted(by: { $0.listDate > $1.listDate }) {
            if let since, note.listDate < since { continue }
            guard let block = noteBlock(note) else { continue }
            if block.count <= remaining {
                blocks.append(block)
                remaining -= block.count + 2
            } else {
                if remaining > 800 { blocks.append(String(block.prefix(remaining)) + "\n[…truncated]") }
                break
            }
        }
        return blocks
    }

    static func buildMessages(question: String, notes: [Note], history: [ChatMessage],
                              now: Date, since: Date?,
                              profile: UserProfile = UserProfile()) -> [[String: String]] {
        let blocks = contextBlocks(from: notes, since: since)
        let aboutUser = profile.promptContext.map { "\nAbout the user:\n\($0)\n" } ?? ""
        let todayFormatter = DateFormatter()
        todayFormatter.dateFormat = "EEEE d MMMM yyyy"
        let system = """
        You are VocalFlow's assistant. You answer questions using the user's meeting notes below.
        - Use only these notes. If the answer isn't in them, say you couldn't find it in their notes.
        - Say which meeting (title and date) information comes from.
        - Be concise. Use Markdown bullets and short headings when helpful.
        - Reply in the language the user writes in (Hinglish in Roman script if they write Hinglish).
        Today is \(todayFormatter.string(from: now)).
        \(aboutUser)
        Meeting notes (newest first):
        \(blocks.isEmpty ? "(no meeting notes in this period)" : blocks.joined(separator: "\n\n"))
        """
        var messages: [[String: String]] = [["role": "system", "content": system]]
        for message in history.filter({ !$0.isError }).suffix(maxHistoryMessages) {
            messages.append(["role": message.role.rawValue,
                             "content": String(message.text.prefix(maxHistoryMessageCharacters))])
        }
        messages.append(["role": "user", "content": question])
        return messages
    }
}

/// The current chat conversation (in memory; a fresh chat each launch).
@MainActor
final class NotesChatStore: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isThinking = false

    private let appState: AppState
    private let store: NotesStore

    init(appState: AppState, store: NotesStore) {
        self.appState = appState
        self.store = store
    }

    func ask(_ question: String, lookbackDays: Int? = nil) async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking else { return }
        let history = messages
        messages.append(ChatMessage(role: .user, text: trimmed))

        guard appState.isLLMConfigured else {
            messages.append(ChatMessage(role: .assistant,
                                        text: "Pick an AI provider, key and model in Settings → AI Polish to chat with your notes.",
                                        isError: true))
            return
        }

        isThinking = true
        defer { isThinking = false }
        let since = lookbackDays.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: Date()) }
        let request = NotesChat.buildMessages(question: trimmed, notes: store.notes, history: history,
                                              now: Date(), since: since, profile: appState.userProfile)
        do {
            let answer = try await appState.llmService.chat(
                messages: request,
                provider: appState.selectedLLMProvider,
                apiKey: appState.currentLLMAPIKey,
                model: appState.currentLLMModel,
                temperature: 0.3
            )
            messages.append(ChatMessage(role: .assistant, text: answer))
        } catch let error as APIError {
            messages.append(ChatMessage(role: .assistant, text: "Couldn't get an answer: \(error.userMessage)", isError: true))
        } catch {
            messages.append(ChatMessage(role: .assistant, text: "Couldn't get an answer: \(error.localizedDescription)", isError: true))
        }
    }

    func ask(recipe: NotesChatRecipe) async {
        await ask(recipe.prompt, lookbackDays: recipe.lookbackDays)
    }

    func newChat() {
        guard !isThinking else { return }
        messages = []
    }
}
