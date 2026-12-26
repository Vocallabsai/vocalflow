using System.Diagnostics;
using System.Globalization;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace VocalFlow.Core;

/// <summary>
/// Sends each meeting's AI notes to the signed-in account's <c>karlo_panda_notes</c> table on the
/// Subspace Hasura (the database Oplo/Karlo uses), so Oplo's MCP can read a day's meeting notes.
/// Port of the macOS PandaNotesSync.
///
/// - Only the title, meeting time and AI notes (Markdown) leave the PC: never the transcript, the
///   user's own typed notes or audio.
/// - Writes only to <c>karlo_panda_notes</c>, only with the user's own login token (Hasura sets
///   <c>user_id</c> from it). No admin secret, no other table.
/// - One row per AgentPanda note (<c>id</c> = the note's id): (re)generating or editing the AI notes updates
///   that row; deleting the note soft-deletes it (<c>deleted_at</c>).
/// - Work that fails (offline, or the table missing) stays queued and is retried at launch, on
///   resume, on sign-in and after the next change. Signing out or switching accounts drops the
///   queue so one person's notes never go to another's account.
/// </summary>
public sealed class PandaNotesSync
{
    public static readonly Uri DefaultEndpoint = new("https://db.subspace.money/v1/graphql");
    public const string Table = "karlo_panda_notes";

    private enum Op { Upsert, Delete }

    private static class Key
    {
        public const string Pending = "zibi_notes_sync_pending";           // {note id: "upsert" | "delete"}
        public const string Fingerprints = "zibi_notes_sync_fingerprints"; // {note id: hash of what was last sent}
        public const string Owner = "zibi_notes_sync_user";                // the account the two above belong to
    }

    private static readonly HttpClient SharedHttp = new() { Timeout = Timeout.InfiniteTimeSpan };

    private readonly AccountManager _account;
    private readonly Uri _endpoint;
    private readonly HttpClient _http;
    private readonly IKeyValueStore _settings;
    /// <summary>The "Send AI notes to your account" setting. Deletes go out even when it's off.</summary>
    private readonly Func<bool> _isEnabled;
    private readonly Func<Guid, Note?> _loadNote;
    private readonly TimeSpan _debounce;

    private readonly object _lock = new();
    private bool _flushing;
    private CancellationTokenSource? _scheduledCts;
    private Task _scheduled = Task.CompletedTask;

    public PandaNotesSync(AccountManager account, IKeyValueStore settings, Func<bool> isEnabled, Func<Guid, Note?> loadNote,
                         Uri? endpoint = null, HttpMessageHandler? handler = null, TimeSpan? debounce = null)
    {
        _account = account;
        _settings = settings;
        _isEnabled = isEnabled;
        _loadNote = loadNote;
        _endpoint = endpoint ?? DefaultEndpoint;
        _http = handler == null ? SharedHttp : new HttpClient(handler, disposeHandler: false) { Timeout = Timeout.InfiniteTimeSpan };
        _debounce = debounce ?? TimeSpan.FromSeconds(3);

        Adopt(account.Session);
        account.SessionChanged += session =>
        {
            Adopt(session);
            if (session != null) _ = FlushAsync();
        };
    }

    // MARK: - Events from NotesStore

    /// <summary>A note was saved: queue an upload when its AI notes (or title / times) changed since the last one sent.</summary>
    public void NoteSaved(Note note)
    {
        if (!_isEnabled() || !HasAINotes(note)) return;
        lock (_lock)
        {
            var pending = ReadPending();
            if (!pending.ContainsKey(note.Id) && ReadFingerprints().GetValueOrDefault(note.Id) == Fingerprint(note)) return;
            SetPending(note.Id, Op.Upsert);
        }
        ScheduleFlush(_debounce);
    }

    /// <summary>Notes were deleted on this PC: soft-delete the ones that were sent.</summary>
    public void NotesDeleted(IReadOnlyList<Guid> ids)
    {
        lock (_lock)
        {
            var sent = ReadFingerprints();
            // Never sent: nothing to remove.
            foreach (var id in ids) SetPending(id, sent.ContainsKey(id) ? Op.Delete : null);
        }
        ScheduleFlush(TimeSpan.Zero);
    }

    // MARK: - Sending

    /// <summary>Sends what's queued; stops at the first failure and keeps the rest for later.</summary>
    public async Task FlushAsync()
    {
        lock (_lock)
        {
            if (_flushing || !_account.IsSignedIn) return;
            _flushing = true;
        }
        try
        {
            Dictionary<Guid, Op> queue;
            lock (_lock) queue = ReadPending();
            foreach (var (id, op) in queue)
            {
                try
                {
                    if (op == Op.Upsert)
                    {
                        if (!_isEnabled()) continue;
                        if (_loadNote(id) is not { } note || !HasAINotes(note))
                        {
                            // Gone or emptied meanwhile: remove what was sent, if anything.
                            lock (_lock) SetPending(id, ReadFingerprints().ContainsKey(id) ? Op.Delete : null);
                            continue;
                        }
                        await UpsertAsync(note).ConfigureAwait(false);
                        lock (_lock)
                        {
                            SetFingerprint(id, Fingerprint(note));
                            SetPending(id, null);
                        }
                    }
                    else
                    {
                        await SoftDeleteAsync(id).ConfigureAwait(false);
                        lock (_lock)
                        {
                            SetFingerprint(id, null);
                            SetPending(id, null);
                        }
                    }
                }
                catch (Exception e)
                {
                    Debug.WriteLine($"[notes-sync] {op} {id} failed, will retry: {e.Message}");
                    return;
                }
            }
        }
        finally
        {
            lock (_lock) _flushing = false;
        }
    }

    /// <summary>Waits for a flush that's been scheduled (tests).</summary>
    public async Task WaitForScheduledFlushAsync()
    {
        Task scheduled;
        lock (_lock) scheduled = _scheduled;
        try { await scheduled.ConfigureAwait(false); }
        catch (OperationCanceledException) { }
    }

    private void ScheduleFlush(TimeSpan delay)
    {
        lock (_lock)
        {
            _scheduledCts?.Cancel();
            var cts = new CancellationTokenSource();
            _scheduledCts = cts;
            _scheduled = Task.Run(async () =>
            {
                if (delay > TimeSpan.Zero) await Task.Delay(delay, cts.Token).ConfigureAwait(false);
                if (cts.IsCancellationRequested) return;
                await FlushAsync().ConfigureAwait(false);
            });
        }
    }

    private async Task UpsertAsync(Note note)
    {
        var data = await GqlAsync("""
            mutation UpsertPandaNote($object: karlo_panda_notes_insert_input!) {
              insert_karlo_panda_notes_one(
                object: $object,
                on_conflict: {
                  constraint: karlo_panda_notes_pkey,
                  update_columns: [title, body_md, body_text, meeting_started_at, meeting_ended_at, duration_seconds, deleted_at, updated_at]
                }
              ) { id }
            }
            """, new JsonObject { ["object"] = Row(note, DateTimeOffset.UtcNow) }).ConfigureAwait(false);
        // null: the row exists but isn't this account's (Hasura's check refused it).
        if (data["insert_karlo_panda_notes_one"]?["id"] == null)
            throw new GraphQLRequestException("The note wasn't saved");
    }

    private async Task SoftDeleteAsync(Guid id)
    {
        var now = Timestamp(DateTimeOffset.UtcNow);
        await GqlAsync("""
            mutation SoftDeletePandaNote($id: uuid!, $now: timestamptz!) {
              update_karlo_panda_notes(where: {id: {_eq: $id}}, _set: {deleted_at: $now, updated_at: $now}) { affected_rows }
            }
            """, new JsonObject { ["id"] = IdString(id), ["now"] = now }).ConfigureAwait(false);
    }

    private async Task<JsonObject> GqlAsync(string query, JsonObject variables)
    {
        var token = await _account.FreshTokenAsync().ConfigureAwait(false)
                    ?? throw new GraphQLRequestException("Signed out");
        using var request = new HttpRequestMessage(HttpMethod.Post, _endpoint);
        request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");
        request.Headers.TryAddWithoutValidation("Cache-Control", "no-store");
        var body = new JsonObject { ["query"] = query, ["variables"] = variables };
        request.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");

        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        using var response = await _http.SendAsync(request, cts.Token).ConfigureAwait(false);
        var text = await response.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
        var status = (int)response.StatusCode;
        JsonObject? json = null;
        try { json = JsonNode.Parse(text) as JsonObject; } catch (JsonException) { }
        if (json?["errors"] is JsonArray { Count: > 0 } errors && SubspaceAuthService.Str(errors[0]?["message"]) is { } message)
            throw new GraphQLRequestException(message);
        if (status < 200 || status >= 300 || json?["data"] is not JsonObject data)
            throw new GraphQLRequestException($"Request failed ({status})");
        return data;
    }

    // MARK: - The row (public for tests)

    /// <summary>The columns AgentPanda writes. <c>user_id</c>, <c>created_at</c> and <c>source</c> come from Hasura / defaults.</summary>
    public static JsonObject Row(Note note, DateTimeOffset now)
    {
        var markdown = (note.EnhancedNotes ?? "").Trim();
        var title = note.Title.Trim();
        var started = note.StartedAt ?? note.CreatedAt;
        var row = new JsonObject
        {
            ["id"] = IdString(note.Id),
            ["title"] = title,
            ["body_md"] = markdown,
            ["body_text"] = PlainText(title, markdown),
            ["meeting_started_at"] = Timestamp(started),
            ["meeting_ended_at"] = note.EndedAt is { } ended ? Timestamp(ended) : null,
            ["duration_seconds"] = null,
            ["deleted_at"] = null,
            ["updated_at"] = Timestamp(now),
        };
        if (note.EndedAt is { } end && end >= started)
            row["duration_seconds"] = (int)Math.Round((end - started).TotalSeconds, MidpointRounding.AwayFromZero);
        return row;
    }

    private static readonly Regex Heading = new(@"^#{1,6}\s+");
    private static readonly Regex ListMarker = new(@"^([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?");
    private static readonly Regex Quote = new(@"^>\s?");
    private static readonly Regex Link = new(@"\[([^\]]*)\]\([^)]*\)");
    private static readonly Regex Marks = new(@"(\*\*|__|`|~~)");
    private static readonly Regex Emphasis = new(@"(?<![\w*])[*_](?=\S)(.+?)(?<=\S)[*_](?![\w*])");
    private static readonly char[] Newlines = { '\n', '\v', '\f', '\r', (char)0x85, (char)0x2028, (char)0x2029 };

    /// <summary>Title and notes without Markdown syntax, for search (like <c>karlo_notes.body_text</c>).</summary>
    public static string PlainText(string title, string markdown)
    {
        var lines = new List<string> { title };
        foreach (var raw in markdown.Split(Newlines))
        {
            var line = raw.Trim(' ', '\t');
            line = Heading.Replace(line, "");
            line = ListMarker.Replace(line, "");
            line = Quote.Replace(line, "");
            line = Link.Replace(line, "$1");
            line = Marks.Replace(line, "");
            line = Emphasis.Replace(line, "$1");
            if (line.Length > 0) lines.Add(line);
        }
        return string.Join("\n", lines.Where(l => l.Length > 0));
    }

    /// <summary>ISO 8601 in UTC with milliseconds, e.g. "2027-01-15T08:00:00.000Z".</summary>
    public static string Timestamp(DateTimeOffset date)
        => date.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture);

    public static bool HasAINotes(Note note) => !string.IsNullOrWhiteSpace(note.EnhancedNotes);

    /// <summary>What was sent, so an unchanged save sends nothing.</summary>
    public static string Fingerprint(Note note)
    {
        var parts = new[]
        {
            note.Title, note.EnhancedNotes ?? "",
            note.StartedAt?.ToUnixTimeMilliseconds().ToString(CultureInfo.InvariantCulture) ?? "",
            note.EndedAt?.ToUnixTimeMilliseconds().ToString(CultureInfo.InvariantCulture) ?? "",
        };
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(string.Join("\u001F", parts)));
        return Convert.ToHexString(digest).ToLowerInvariant();
    }

    private static string IdString(Guid id) => id.ToString("D").ToLowerInvariant();

    // MARK: - Queue state (settings, scoped to one account). Call with the lock held.

    private Dictionary<Guid, Op> ReadPending()
    {
        var result = new Dictionary<Guid, Op>();
        foreach (var (k, v) in ReadMap(Key.Pending))
        {
            if (!Guid.TryParse(k, out var id)) continue;
            if (v == "upsert") result[id] = Op.Upsert;
            else if (v == "delete") result[id] = Op.Delete;
        }
        return result;
    }

    private void SetPending(Guid id, Op? op)
    {
        var raw = ReadMap(Key.Pending);
        if (op is { } o) raw[IdString(id)] = o == Op.Upsert ? "upsert" : "delete";
        else raw.Remove(IdString(id));
        WriteMap(Key.Pending, raw);
    }

    private Dictionary<Guid, string> ReadFingerprints()
    {
        var result = new Dictionary<Guid, string>();
        foreach (var (k, v) in ReadMap(Key.Fingerprints))
            if (Guid.TryParse(k, out var id)) result[id] = v;
        return result;
    }

    private void SetFingerprint(Guid id, string? value)
    {
        var raw = ReadMap(Key.Fingerprints);
        if (value != null) raw[IdString(id)] = value;
        else raw.Remove(IdString(id));
        WriteMap(Key.Fingerprints, raw);
    }

    private Dictionary<string, string> ReadMap(string key)
    {
        var json = _settings.GetString(key);
        if (string.IsNullOrEmpty(json)) return new();
        try { return JsonSerializer.Deserialize<Dictionary<string, string>>(json) ?? new(); }
        catch (JsonException) { return new(); }
    }

    private void WriteMap(string key, Dictionary<string, string> map)
        => _settings.SetString(key, map.Count == 0 ? null : JsonSerializer.Serialize(map));

    /// <summary>Keeps the queue only for the account it was built for.</summary>
    private void Adopt(AuthSession? session)
    {
        lock (_lock)
        {
            var owner = _settings.GetString(Key.Owner);
            if (session == null)
            {
                if (owner != null) Reset();
                return;
            }
            if (owner != session.UserId)
            {
                Reset();
                _settings.SetString(Key.Owner, session.UserId);
            }
        }
    }

    private void Reset()
    {
        _scheduledCts?.Cancel();
        _settings.SetString(Key.Pending, null);
        _settings.SetString(Key.Fingerprints, null);
        _settings.SetString(Key.Owner, null);
    }
}
