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
    - Write in the same language the meeting was held in. If it was Hinglish, write in \
    Hinglish using Roman script.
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
        return [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": parts.joined(separator: "\n\n")]
        ]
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

    /// iOS copy: takes the `LLMService` (and an optional profile) instead of the Mac's `AppState`.
    static func enhance(note: Note, segments: [TranscriptSegment], llm: LLMService,
                        profile: UserProfile = UserProfile()) async throws -> Result {
        let messages = buildMessages(title: note.title, userNotes: note.userNotes, segments: segments,
                                     profile: profile)
        let raw = try await llm.chat(messages: messages)
        return parse(raw)
    }
}
