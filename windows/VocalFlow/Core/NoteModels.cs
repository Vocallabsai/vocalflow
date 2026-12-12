using System.Text.Json.Serialization;

namespace VocalFlow.Core;

// Meeting-notes data model, port of the macOS NoteModels. Stored on this PC by LocalNotesDatabase
// (notes as JSON rows with snake_case fields, transcript lines as columns).

/// <summary>
/// Who said a transcript line. <c>Me</c> = the local microphone, <c>Them</c> = system audio
/// (everyone else on the call).
/// </summary>
public enum Speaker { Me, Them }

public static class SpeakerExtensions
{
    public static string RawValue(this Speaker s) => s == Speaker.Me ? "me" : "them";

    public static Speaker? FromRawValue(string? raw) => raw switch
    {
        "me" => Speaker.Me,
        "them" => Speaker.Them,
        _ => null,
    };

    public static string DisplayName(this Speaker s) => s == Speaker.Me ? "Me" : "Them";
}

public sealed record TranscriptSegment(
    Guid Id,
    Guid NoteId,
    Speaker Speaker,
    string Text,
    int StartMs,   // milliseconds from the start of the note's first recording
    int EndMs,
    string? SpeakerName = null) // "Speaker 2" from Deepgram's diarization; null for the user's own lines
{
    /// <summary>"Speaker 2", "Me" or "Them".</summary>
    public string Label => SpeakerName ?? Speaker.DisplayName();
}

public sealed record Note
{
    public const string Untitled = "New note";

    [JsonPropertyName("id")] public Guid Id { get; init; }
    [JsonPropertyName("folder_id")] public Guid? FolderId { get; init; }
    [JsonPropertyName("title")] public string Title { get; init; } = Untitled;
    /// <summary>What the user typed themselves during the meeting (plain text).</summary>
    [JsonPropertyName("user_notes")] public string UserNotes { get; init; } = "";
    /// <summary>AI-generated Markdown built from the user's notes + transcript. null until generated.</summary>
    [JsonPropertyName("enhanced_notes")] public string? EnhancedNotes { get; init; }
    [JsonPropertyName("calendar_event_id")] public string? CalendarEventId { get; init; }
    [JsonPropertyName("started_at")] public DateTimeOffset? StartedAt { get; init; }
    [JsonPropertyName("ended_at")] public DateTimeOffset? EndedAt { get; init; }
    [JsonPropertyName("created_at")] public DateTimeOffset CreatedAt { get; init; }
    [JsonPropertyName("updated_at")] public DateTimeOffset UpdatedAt { get; init; }

    [JsonIgnore]
    public string DisplayTitle => string.IsNullOrWhiteSpace(Title) ? Untitled : Title.Trim();

    [JsonIgnore]
    public bool HasEnhancedNotes => !string.IsNullOrWhiteSpace(EnhancedNotes);

    /// <summary>The date a note is filed under in lists: when the meeting started, else when created.</summary>
    [JsonIgnore]
    public DateTimeOffset ListDate => StartedAt ?? CreatedAt;

    public static Note NewLocal(string title = Untitled, Guid? folderId = null)
    {
        var now = DateTimeOffset.UtcNow;
        return new Note { Id = Guid.NewGuid(), FolderId = folderId, Title = title, CreatedAt = now, UpdatedAt = now };
    }
}

/// <summary>
/// What the user told us about themselves (Settings → Account → About you). Given to the AI so notes
/// say "Asha (Product Manager)" instead of "Me", and use company context.
/// </summary>
public sealed record UserProfile(string Name = "", string JobTitle = "", string Company = "", string CompanyAbout = "")
{
    /// <summary>One short paragraph for prompts, or null when nothing is filled in.</summary>
    public string? PromptContext
    {
        get
        {
            var who = Name.Trim();
            var role = string.Join(" at ", new[] { JobTitle.Trim(), Company.Trim() }.Where(s => s.Length > 0));
            if (role.Length > 0) who = who.Length == 0 ? role : $"{who}, {role}";
            var lines = new List<string>();
            if (who.Length > 0) lines.Add($"\"Me\" in the transcript is {who}.");
            var about = CompanyAbout.Trim();
            if (about.Length > 0) lines.Add($"About their company: {about}");
            return lines.Count == 0 ? null : string.Join("\n", lines);
        }
    }
}
