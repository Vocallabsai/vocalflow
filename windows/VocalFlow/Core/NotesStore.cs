using System.IO;
using System.Diagnostics;
using System.Globalization;

namespace VocalFlow.Core;

/// <summary>
/// The single source of truth for notes in the UI. Notes are stored only on this PC
/// (<see cref="LocalNotesDatabase"/>); <see cref="PandaNotesSync"/> sends just the AI notes to the
/// account. Port of the macOS NotesStore. Events may fire on any thread.
/// </summary>
public sealed class NotesStore
{
    private readonly LocalNotesDatabase? _database;
    private readonly object _lock = new();
    private List<Note> _notes = new();

    /// <summary>The list changed (load, add, edit, delete).</summary>
    public event Action? NotesChanged;
    /// <summary>A note was saved (the account sync listens).</summary>
    public event Action<Note>? NoteSaved;
    /// <summary>Notes were deleted (the account sync listens).</summary>
    public event Action<IReadOnlyList<Guid>>? NotesDeleted;

    /// <summary>Problems the user should know about (e.g. the database couldn't be opened).</summary>
    public string? LastError { get; private set; }

    public NotesStore(LocalNotesDatabase? database)
    {
        _database = database;
        if (database == null)
            LastError = "Couldn't open the notes database on this PC. Notes will only last until AgentPanda quits.";
    }

    /// <summary>Opens the default database, or keeps notes in memory if it can't.</summary>
    public static NotesStore OpenDefault()
    {
        try
        {
            return new NotesStore(new LocalNotesDatabase(LocalNotesDatabase.DefaultPath()));
        }
        catch (Exception e)
        {
            Debug.WriteLine($"[notes] couldn't open the database: {e.Message}");
            return new NotesStore(null);
        }
    }

    /// <summary>Newest first.</summary>
    public IReadOnlyList<Note> Notes
    {
        get { lock (_lock) return _notes.ToList(); }
    }

    public Note? Note(Guid id)
    {
        lock (_lock) return _notes.FirstOrDefault(n => n.Id == id);
    }

    public void Load()
    {
        if (_database == null) return;
        try
        {
            var loaded = _database.AllNotes().OrderByDescending(n => n.ListDate).ToList();
            lock (_lock) _notes = loaded;
        }
        catch (Exception e)
        {
            Report(e, "read notes from this PC");
        }
        NotesChanged?.Invoke();
    }

    // MARK: - Notes

    public Note CreateNote(string title = Core.Note.Untitled)
    {
        var note = Core.Note.NewLocal(title);
        InsertOrReplace(note);
        Persist(note);
        NotesChanged?.Invoke();
        return note;
    }

    /// <summary>Apply an edit (saved to this PC right away).</summary>
    public Note Save(Note note)
    {
        var edited = note with { UpdatedAt = DateTimeOffset.UtcNow };
        InsertOrReplace(edited);
        Persist(edited);
        NoteSaved?.Invoke(edited);
        NotesChanged?.Invoke();
        return edited;
    }

    public void DeleteNote(Guid id)
    {
        lock (_lock) _notes.RemoveAll(n => n.Id == id);
        NotesDeleted?.Invoke(new[] { id });
        try { _database?.DeleteNote(id); }
        catch (Exception e) { Report(e, "delete the note"); }
        NotesChanged?.Invoke();
    }

    // MARK: - Transcript

    public List<TranscriptSegment> Segments(Guid noteId)
    {
        try { return _database?.Segments(noteId) ?? new(); }
        catch (Exception e)
        {
            Report(e, "read the transcript");
            return new();
        }
    }

    /// <summary>Store finalized transcript lines. False only if the write failed, so the caller keeps them and retries.</summary>
    public bool InsertSegments(IReadOnlyList<TranscriptSegment> segments)
    {
        if (segments.Count == 0 || _database == null) return true;
        try
        {
            _database.InsertSegments(segments);
            return true;
        }
        catch (Exception e)
        {
            Report(e, "save the transcript on this PC");
            return false;
        }
    }

    // MARK: - Export

    /// <summary>The note as Markdown: title, date, AI notes, the user's notes and the transcript.</summary>
    public static string Markdown(Note note, IEnumerable<TranscriptSegment> segments)
    {
        var parts = new List<string>
        {
            $"# {note.DisplayTitle}",
            $"_{note.ListDate.ToLocalTime().ToString("dddd, d MMMM yyyy, h:mm tt", CultureInfo.InvariantCulture)}_",
        };
        if (note.HasEnhancedNotes) parts.Add("## Notes\n\n" + note.EnhancedNotes);
        var mine = note.UserNotes.Trim();
        if (mine.Length > 0) parts.Add("## My notes\n\n" + mine);
        var transcript = string.Join("\n\n", NoteEnhancer.Turns(segments)
            .Select(t => $"**{t.Label}** [{NoteEnhancer.Timestamp(t.StartMs)}]: {t.Text}"));
        if (transcript.Length > 0) parts.Add("## Transcript\n\n" + transcript);
        return string.Join("\n\n", parts) + "\n";
    }

    // MARK: - Helpers

    private void InsertOrReplace(Note note)
    {
        lock (_lock)
        {
            var index = _notes.FindIndex(n => n.Id == note.Id);
            if (index >= 0) _notes[index] = note;
            else _notes.Insert(0, note);
        }
    }

    private void Persist(Note note)
    {
        try { _database?.SaveNote(note); }
        catch (Exception e) { Report(e, "save the note on this PC"); }
    }

    private void Report(Exception e, string context)
    {
        Debug.WriteLine($"[notes] failed to {context}: {e.Message}");
        LastError = $"Couldn't {context}: {e.Message}";
    }
}
