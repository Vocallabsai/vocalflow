namespace VocalFlow.Core;

/// <summary>
/// Turns the user's rough notes + the meeting transcript into polished Markdown notes. Prompt assembly
/// and response parsing are pure (and unit-tested); the network call goes through
/// <see cref="LlmService.ChatAsync"/>. Port of the macOS NoteEnhancer.
/// </summary>
public static class NoteEnhancer
{
    /// <summary>
    /// Rough cap on transcript characters sent to the AI (~25k tokens). Long meetings keep their
    /// beginning and end, which carry intros and wrap-ups.
    /// </summary>
    public const int MaxTranscriptCharacters = 100_000;

    public sealed record Result(string? Title, string Markdown);

    /// <summary>A run of consecutive lines from the same speaker, merged for display and prompting.</summary>
    public sealed record Turn(Speaker Speaker, int StartMs, string Text, string Name = "")
    {
        /// <summary>"Speaker 2", "Me" or "Them".</summary>
        public string Label => Name.Length == 0 ? Speaker.DisplayName() : Name;
    }

    /// <summary>
    /// Merge consecutive same-speaker segments (Deepgram finalizes every pause, so one spoken turn
    /// arrives as several short segments). A gap longer than <paramref name="maxGapMs"/> starts a new
    /// turn even for the same speaker; so does another voice on the other side.
    /// </summary>
    public static List<Turn> Turns(IEnumerable<TranscriptSegment> segments, int maxGapMs = 4_000)
    {
        var result = new List<Turn>();
        var lastEndMs = 0;
        foreach (var segment in segments.OrderBy(s => s.StartMs))
        {
            var text = segment.Text.Trim();
            if (text.Length == 0) continue;
            var name = segment.SpeakerName ?? "";
            if (result.Count > 0 && result[^1] is var last && last.Speaker == segment.Speaker && last.Name == name &&
                segment.StartMs - lastEndMs <= maxGapMs)
            {
                result[^1] = last with { Text = last.Text + " " + text };
            }
            else
            {
                result.Add(new Turn(segment.Speaker, segment.StartMs, text, name));
            }
            lastEndMs = Math.Max(lastEndMs, segment.EndMs);
        }
        return result;
    }

    public static string Timestamp(int ms)
    {
        var total = Math.Max(0, ms / 1000);
        int h = total / 3600, m = total % 3600 / 60, s = total % 60;
        return h > 0 ? $"{h}:{m:00}:{s:00}" : $"{m:00}:{s:00}";
    }

    public static string TranscriptText(IEnumerable<TranscriptSegment> segments)
    {
        var full = string.Join("\n", Turns(segments).Select(t => $"[{Timestamp(t.StartMs)}] {t.Label}: {t.Text}"));
        if (full.Length <= MaxTranscriptCharacters) return full;
        var half = MaxTranscriptCharacters / 2;
        return full[..half] + "\n\n[… middle of the meeting omitted for length …]\n\n" + full[^half..];
    }

    // MARK: - Prompt

    public const string SystemPrompt = """
        You are an expert meeting note-taker. You turn a raw meeting transcript, plus the rough notes the user typed during the meeting, into clear, skimmable notes.

        The transcript labels the user as "Me". Everyone else is labelled by name when AgentPanda knows it (e.g. "Priya"), as "Speaker 2" when only their voice could be told apart, or as "Them". When names are known, say who decided or will do what.

        Rules:
        - The user's own notes are the skeleton: keep every point they wrote, in their order, and enrich each one with the relevant details from the transcript.
        - Then add any other important topics, decisions, numbers, names and dates from the transcript.
        - Never invent facts. If something is unclear in the transcript, leave it out.
        - Write in the same language the meeting was held in. If it was Hinglish, write in Hinglish using Roman script.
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
        """;

    public static IReadOnlyList<ChatMessage> BuildMessages(string title, string userNotes,
                                                          IEnumerable<TranscriptSegment> segments,
                                                          UserProfile? profile = null)
    {
        var parts = new List<string>();
        if ((profile ?? new UserProfile()).PromptContext is { } context) parts.Add($"About me:\n{context}");
        var trimmedTitle = title.Trim();
        if (trimmedTitle.Length > 0 && trimmedTitle != Note.Untitled) parts.Add($"Meeting title: {trimmedTitle}");
        var notes = userNotes.Trim();
        parts.Add("My notes:\n" + (notes.Length == 0 ? "(none)" : notes));
        var transcript = TranscriptText(segments);
        parts.Add("Transcript:\n" + (transcript.Length == 0 ? "(no transcript)" : transcript));
        return new[]
        {
            new ChatMessage("system", SystemPrompt),
            new ChatMessage("user", string.Join("\n\n", parts)),
        };
    }

    /// <summary>
    /// Split the model's <c>TITLE:</c> line off the notes body. Tolerates the title being wrapped in
    /// Markdown (e.g. "**TITLE:** …" or "# TITLE: …").
    /// </summary>
    public static Result Parse(string raw)
    {
        var lines = raw.Trim().Split('\n').ToList();
        string? title = null;
        if (lines.Count > 0)
        {
            var cleaned = lines[0].Replace("*", "").Trim(' ', '#', '\t');
            if (cleaned.StartsWith("title:", StringComparison.OrdinalIgnoreCase))
            {
                var value = cleaned["title:".Length..].Trim(' ', '\t');
                title = value.Length == 0 ? null : value;
                lines.RemoveAt(0);
            }
        }
        return new Result(title, string.Join("\n", lines).Trim());
    }

    // MARK: - Network

    public static async Task<Result> EnhanceAsync(Note note, IEnumerable<TranscriptSegment> segments,
                                                  UserProfile profile, LlmService llm)
    {
        var messages = BuildMessages(note.Title, note.UserNotes, segments, profile);
        var raw = await llm.ChatAsync(messages).ConfigureAwait(false);
        return Parse(raw);
    }
}
