import Foundation

/// Turns the user's rough notes + the meeting transcript into polished Markdown
/// notes. Prompt assembly and response parsing are pure (and unit-tested); the
/// network call goes through `LLMService.chat`.
enum NoteEnhancer {
    /// Rough cap on transcript characters sent to the LLM (~25k tokens). Long
    /// meetings keep their beginning and end, which carry intros and wrap-ups.
    static let maxTranscriptCharacters = 100_000

    struct Result: Equatable {
        /// Suggested title, or nil if the model didn't give one.
        let title: String?
        let markdown: String
    }

    // MARK: - Transcript formatting

    /// A run of consecutive lines from the same speaker, merged for display and prompting.
    struct Turn: Equatable {
        let speaker: Speaker
        let startMs: Int
        let text: String
        /// The other side's speaker by name ("Priya", "Speaker 2"); "" when unknown.
        var name: String = ""

        /// "Priya", "Speaker 2", "Me" or "Them".
        var label: String { name.isEmpty ? speaker.displayName : name }
    }

    /// Merge consecutive same-speaker segments (Deepgram finalizes every pause, so a
    /// single spoken turn arrives as several short segments). A gap longer than
    /// `maxGapMs` starts a new turn even for the same speaker; so does another person on the
    /// other side (named by the browser extension or diarization).
    static func turns(from segments: [TranscriptSegment], maxGapMs: Int = 4_000) -> [Turn] {
        var result: [Turn] = []
        var lastEndMs = 0
        for segment in segments.sorted(by: { $0.startMs < $1.startMs }) {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let name = segment.speakerName ?? ""
            if let last = result.last, last.speaker == segment.speaker, last.name == name,
               segment.startMs - lastEndMs <= maxGapMs {
                result[result.count - 1] = Turn(speaker: last.speaker, startMs: last.startMs,
                                                text: last.text + " " + text, name: name)
            } else {
                result.append(Turn(speaker: segment.speaker, startMs: segment.startMs, text: text, name: name))
            }
            lastEndMs = max(lastEndMs, segment.endMs)
        }
        return result
    }

    static func timestamp(ms: Int) -> String {
        let totalSeconds = max(0, ms / 1000)
        let h = totalSeconds / 3600, m = (totalSeconds % 3600) / 60, s = totalSeconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func transcriptText(_ segments: [TranscriptSegment]) -> String {
        let full = turns(from: segments)
            .map { "[\(timestamp(ms: $0.startMs))] \($0.label): \($0.text)" }
            .joined(separator: "\n")
        guard full.count > maxTranscriptCharacters else { return full }
        let half = maxTranscriptCharacters / 2
        return String(full.prefix(half)) + "\n\n[… middle of the meeting omitted for length …]\n\n"
            + String(full.suffix(half))
    }

    // MARK: - Prompt

    static let systemPrompt = """
    You are an expert meeting note-taker. You turn a raw meeting transcript, plus the \
    rough notes the user typed during the meeting, into clear, skimmable notes.

    The transcript labels the user as "Me". Everyone else is labelled by name when AgentPanda knows it \
    (e.g. "Priya"), as "Speaker 2" when only their voice could be told apart, or as "Them". \
    When names are known, say who decided or will do what.

    Rules:
    - The user's own notes are the skeleton: keep every point they wrote, in their order, \
    and enrich each one with the relevant details from the transcript.
    - Then add any other important topics, decisions, numbers, names and dates from the transcript.
    - Never invent facts. If something is unclear in the transcript, leave it out.
    - Write in the language named at the end of the message ("Write the notes in: …"), which \
    is the language the meeting was spoken in. Hinglish means Hindi and English the way people \
    mix them, written only in Roman (English) letters — never Devanagari. Keep names, numbers \
    and technical terms as they were said.
    - Be concise: short bullet points, no filler, no transcript quotes longer than a sentence.

    Output format (Markdown):
    TITLE: <a short, specific title for the meeting, max 8 words>
    <one-line summary of the meeting>

    ### <Topic heading>
    - <bullet>
      - <sub-bullet, if needed>

    (more topic sections as needed)

    ### Action items
    - [ ] <owner if known>: <task>

    Omit the "Action items" section if there are none. Output only the notes.
    """

    static func buildMessages(title: String, userNotes: String,
                              segments: [TranscriptSegment],
                              profile: UserProfile = UserProfile()) -> [[String: String]] {
        var parts: [String] = []
        if let context = profile.promptContext {
            parts.append("About me:\n\(context)")
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty && trimmedTitle != Note.untitled {
            parts.append("Meeting title: \(trimmedTitle)")
        }
        let notes = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append("My notes:\n" + (notes.isEmpty ? "(none)" : notes))
        let transcript = transcriptText(segments)
        parts.append("Transcript:\n" + (transcript.isEmpty ? "(no transcript)" : transcript))
        parts.append("Write the notes in: " + spokenLanguage(segments).instruction)
        return [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": parts.joined(separator: "\n\n")]
        ]
    }

    // MARK: - Language

    /// The language AI notes are written in: what the meeting was spoken in.
    enum NotesLanguage: Equatable {
        /// Hindi, or Hindi mixed with English: notes in Roman-script Hinglish.
        case hinglish
        case english
        /// Another language, by name ("Tamil", "Japanese").
        case other(String)

        var instruction: String {
            switch self {
            case .hinglish: return "Hinglish (Hindi and English mixed, written only in Roman letters, no Devanagari)"
            case .english: return "English"
            case .other(let name): return "\(name) (in its usual script)"
            }
        }
    }

    /// Hindi words people write in Roman letters, to tell Hinglish from English.
    private static let hinglishWords: Set<String> = [
        "hai", "hain", "kya", "nahi", "nahin", "toh", "mein", "mujhe", "aur", "bhi", "kar", "karo", "karna",
        "karte", "raha", "rahi", "rahe", "hum", "tum", "aap", "yeh", "woh", "kuch", "bhai", "acha", "accha",
        "theek", "thik", "abhi", "matlab", "haan", "bas", "wala", "wali", "diya", "liya", "hoga", "hogi",
        "kaise", "kyun", "kab", "kahan", "isko", "usko", "mera", "meri", "tera", "hamara", "lekin", "agar",
    ]

    /// Common short words of languages written in Roman letters, to tell them apart.
    private static let latinWords: [(name: String, words: Set<String>)] = [
        ("English", ["the", "and", "is", "are", "to", "of", "it", "that", "we", "you", "this", "for", "on",
                     "with", "can", "will", "be", "have", "what", "so", "not", "do", "i", "my", "our"]),
        ("Spanish", ["el", "los", "las", "que", "y", "por", "para", "con", "una", "pero", "como", "más",
                     "muy", "está", "podemos", "sí", "qué", "porque", "del", "al", "es", "lunes", "nosotros"]),
        ("French", ["le", "les", "et", "est", "des", "une", "pour", "pas", "dans", "ce", "qui", "sur", "avec",
                    "nous", "vous", "je", "mais", "du", "au", "il", "c'est", "très", "oui"]),
        ("German", ["der", "die", "das", "und", "ist", "nicht", "ich", "wir", "mit", "auf", "ein", "eine",
                    "den", "zu", "dem", "für", "auch", "wie", "aber", "sind", "noch", "kann", "haben", "ja"]),
        ("Portuguese", ["os", "não", "um", "uma", "mais", "mas", "você", "isso", "eu", "ele", "foi", "são",
                        "também", "muito", "já", "quando", "obrigado", "vamos"]),
        ("Italian", ["il", "gli", "non", "sono", "della", "ma", "anche", "questo", "più", "ci", "perché",
                     "io", "noi", "voi", "hai", "fare", "molto", "grazie", "allora"]),
        ("Dutch", ["het", "een", "van", "niet", "dat", "ik", "je", "we", "voor", "op", "zijn", "maar", "ook",
                   "wat", "kan", "naar", "dit", "er", "nog", "wel", "hebben"]),
    ]

    /// Which language the meeting was spoken in, from the transcript's letters: Devanagari (or
    /// Roman text full of Hindi words) is Hinglish, Roman text otherwise English, and another script
    /// that language. Deepgram sometimes writes Hindi speech in Telugu or Kannada script; next to
    /// any real share of Devanagari that still counts as Hindi.
    static func spokenLanguage(_ segments: [TranscriptSegment]) -> NotesLanguage {
        var counts: [String: Int] = [:]
        var latinWords: [String] = []
        for segment in segments {
            for scalar in segment.text.unicodeScalars where CharacterSet.letters.contains(scalar) {
                counts[script(of: scalar.value), default: 0] += 1
            }
            latinWords += segment.text.lowercased()
                .components(separatedBy: CharacterSet.letters.inverted)
                .filter { !$0.isEmpty && $0.unicodeScalars.allSatisfy { $0.value < 0x250 } }
        }
        let total = counts.values.reduce(0, +)
        guard total > 0 else { return .english }
        func share(_ script: String) -> Double { Double(counts[script] ?? 0) / Double(total) }

        let indic = ["Bengali", "Punjabi", "Gujarati", "Tamil", "Telugu", "Kannada", "Malayalam"]
        let indicShare = indic.reduce(0) { $0 + share($1) }
        if share("Devanagari") >= 0.15 || (share("Devanagari") >= 0.05 && indicShare > 0) {
            return .hinglish
        }
        if share("Latin") >= 0.5 {
            let hindi = latinWords.filter { hinglishWords.contains($0) }.count
            if !latinWords.isEmpty && Double(hindi) / Double(latinWords.count) >= 0.06 { return .hinglish }
            // Another language in Roman letters (Spanish, French…) when its common words outnumber English's.
            let scores = Self.latinWords.map { language in
                (language.name, latinWords.filter { language.words.contains($0) }.count)
            }
            let english = scores.first { $0.0 == "English" }?.1 ?? 0
            if let best = scores.filter({ $0.0 != "English" }).max(by: { $0.1 < $1.1 }), best.1 >= 2, best.1 > english {
                return .other(best.0)
            }
            return .english
        }
        // Japanese mixes kana with Chinese characters; any real share of kana means Japanese.
        if share("Japanese") >= 0.1 { return .other("Japanese") }
        if let (script, _) = counts.filter({ $0.key != "Latin" && $0.key != "Other" }).max(by: { $0.value < $1.value }),
           share(script) >= 0.3 {
            return script == "Devanagari" ? .hinglish : .other(script)
        }
        return .english
    }

    /// The writing system a letter belongs to, named by the language it's mostly used for.
    private static func script(of value: UInt32) -> String {
        switch value {
        case 0x41...0x24F: return "Latin"
        case 0x900...0x97F: return "Devanagari"
        case 0x980...0x9FF: return "Bengali"
        case 0xA00...0xA7F: return "Punjabi"
        case 0xA80...0xAFF: return "Gujarati"
        case 0xB80...0xBFF: return "Tamil"
        case 0xC00...0xC7F: return "Telugu"
        case 0xC80...0xCFF: return "Kannada"
        case 0xD00...0xD7F: return "Malayalam"
        case 0x600...0x6FF: return "Arabic"
        case 0x400...0x4FF: return "Russian"
        case 0x3040...0x30FF: return "Japanese"
        case 0xAC00...0xD7AF, 0x1100...0x11FF: return "Korean"
        case 0x4E00...0x9FFF: return "Chinese"
        default: return "Other"
        }
    }

    /// Split the model's `TITLE:` line off the notes body. Tolerates the title being
    /// wrapped in Markdown (e.g. "**TITLE:** …" or "# TITLE: …").
    static func parse(_ raw: String) -> Result {
        var lines = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
        var title: String?
        if let first = lines.first {
            let cleaned = first.replacingOccurrences(of: "*", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces))
            if cleaned.lowercased().hasPrefix("title:") {
                let value = cleaned.dropFirst("title:".count).trimmingCharacters(in: .whitespaces)
                title = value.isEmpty ? nil : value
                lines.removeFirst()
            }
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(title: title, markdown: body)
    }

    // MARK: - Network

    static func enhance(note: Note, segments: [TranscriptSegment], appState: AppState) async throws -> Result {
        let messages = buildMessages(title: note.title, userNotes: note.userNotes, segments: segments,
                                     profile: appState.userProfile)
        let raw = try await appState.llmService.chat(messages: messages)
        return parse(raw)
    }
}
