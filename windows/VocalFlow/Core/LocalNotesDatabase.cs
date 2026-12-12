using System.IO;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace VocalFlow.Core;

/// <summary>
/// On-PC storage for every note and transcript line: the source of truth the UI reads from. Lives at
/// %APPDATA%\VocalFlow\notes.sqlite. Same schema as the macOS LocalNotesDatabase (notes as JSON rows,
/// transcript lines as columns, a folders table kept for parity).
/// </summary>
public sealed class LocalNotesDatabase : IDisposable
{
    private readonly SqliteConnection _db;
    private readonly object _lock = new();

    /// <summary>%APPDATA%\VocalFlow\notes.sqlite</summary>
    public static string DefaultPath()
    {
        var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VocalFlow");
        Directory.CreateDirectory(folder);
        return Path.Combine(folder, "notes.sqlite");
    }

    public LocalNotesDatabase(string path)
    {
        _db = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = path,
            Mode = SqliteOpenMode.ReadWriteCreate,
            Pooling = false,
        }.ToString());
        _db.Open();
        Exec("PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 3000;");
        // `version` / `dirty` / `deleted` / `synced` are unused, kept so the schema matches the Mac's.
        Exec("""
            CREATE TABLE IF NOT EXISTS notes (
              id       TEXT PRIMARY KEY,
              json     TEXT NOT NULL,
              version  INTEGER NOT NULL DEFAULT 1,
              dirty    INTEGER NOT NULL DEFAULT 1,
              deleted  INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS segments (
              id        TEXT PRIMARY KEY,
              note_id   TEXT NOT NULL,
              speaker   TEXT NOT NULL,
              text      TEXT NOT NULL,
              start_ms  INTEGER NOT NULL,
              end_ms    INTEGER NOT NULL,
              synced    INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS segments_by_note ON segments (note_id, start_ms);
            CREATE TABLE IF NOT EXISTS folders (
              id      TEXT PRIMARY KEY,
              json    TEXT NOT NULL,
              dirty   INTEGER NOT NULL DEFAULT 1,
              deleted INTEGER NOT NULL DEFAULT 0
            );
            """);
        // Who said each line (diarization), added later: older files get the column.
        var columns = Query("PRAGMA table_info(segments)", r => r.GetString(1));
        if (!columns.Contains("speaker_name")) Exec("ALTER TABLE segments ADD COLUMN speaker_name TEXT");
    }

    public void Dispose()
    {
        lock (_lock) _db.Dispose();
    }

    // MARK: - Notes

    public List<Note> AllNotes()
        => Query("SELECT json FROM notes WHERE deleted = 0", r => DecodeNote(r.GetString(0)))
            .Where(n => n != null).Select(n => n!).ToList();

    public void SaveNote(Note note)
        => Run("""
            INSERT INTO notes (id, json) VALUES ($id, $json)
            ON CONFLICT(id) DO UPDATE SET json = excluded.json
            """, ("$id", Key(note.Id)), ("$json", JsonSerializer.Serialize(note)));

    /// <summary>Delete the note and its transcript.</summary>
    public void DeleteNote(Guid id)
    {
        lock (_lock)
        {
            using var tx = _db.BeginTransaction();
            RunLocked(tx, "DELETE FROM segments WHERE note_id = $id", ("$id", Key(id)));
            RunLocked(tx, "DELETE FROM notes WHERE id = $id", ("$id", Key(id)));
            tx.Commit();
        }
    }

    // MARK: - Transcript segments

    public List<TranscriptSegment> Segments(Guid noteId)
        => Query("""
            SELECT id, note_id, speaker, text, start_ms, end_ms, speaker_name FROM segments
            WHERE note_id = $note ORDER BY start_ms
            """, r => new TranscriptSegment(
                Guid.Parse(r.GetString(0)), Guid.Parse(r.GetString(1)),
                SpeakerExtensions.FromRawValue(r.GetString(2)) ?? throw new InvalidDataException("corrupt transcript row"),
                r.GetString(3), (int)r.GetInt64(4), (int)r.GetInt64(5),
                r.IsDBNull(6) ? null : r.GetString(6)),
            ("$note", Key(noteId)));

    /// <summary>Idempotent: lines already stored are ignored.</summary>
    public void InsertSegments(IEnumerable<TranscriptSegment> segments)
    {
        lock (_lock)
        {
            using var tx = _db.BeginTransaction();
            foreach (var s in segments)
            {
                RunLocked(tx, """
                    INSERT OR IGNORE INTO segments (id, note_id, speaker, text, start_ms, end_ms, speaker_name)
                    VALUES ($id, $note, $speaker, $text, $start, $end, $name)
                    """,
                    ("$id", Key(s.Id)), ("$note", Key(s.NoteId)), ("$speaker", s.Speaker.RawValue()),
                    ("$text", s.Text), ("$start", s.StartMs), ("$end", s.EndMs), ("$name", s.SpeakerName));
            }
            tx.Commit();
        }
    }

    // MARK: - Helpers

    /// <summary>GUIDs are stored lowercased so lookups never depend on string case.</summary>
    private static string Key(Guid id) => id.ToString("D").ToLowerInvariant();

    private static Note? DecodeNote(string json)
    {
        try { return JsonSerializer.Deserialize<Note>(json); }
        catch (JsonException) { return null; }
    }

    private void Exec(string sql)
    {
        lock (_lock)
        {
            using var cmd = _db.CreateCommand();
            cmd.CommandText = sql;
            cmd.ExecuteNonQuery();
        }
    }

    private void Run(string sql, params (string Name, object? Value)[] parameters)
    {
        lock (_lock) RunLocked(null, sql, parameters);
    }

    private void RunLocked(SqliteTransaction? tx, string sql, params (string Name, object? Value)[] parameters)
    {
        using var cmd = _db.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = sql;
        foreach (var (name, value) in parameters) cmd.Parameters.AddWithValue(name, value ?? DBNull.Value);
        cmd.ExecuteNonQuery();
    }

    private List<T> Query<T>(string sql, Func<SqliteDataReader, T> map, params (string Name, object? Value)[] parameters)
    {
        lock (_lock)
        {
            using var cmd = _db.CreateCommand();
            cmd.CommandText = sql;
            foreach (var (name, value) in parameters) cmd.Parameters.AddWithValue(name, value ?? DBNull.Value);
            using var reader = cmd.ExecuteReader();
            var rows = new List<T>();
            while (reader.Read()) rows.Add(map(reader));
            return rows;
        }
    }
}
