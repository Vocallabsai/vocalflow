using VocalFlow.Core;
using Xunit;

namespace VocalFlow.CoreTests;

/// <summary>Port of the Mac's NoteEnhancerTests / NamedTurnsTests.</summary>
public class NoteEnhancerTests
{
    private readonly Guid _noteId = Guid.NewGuid();

    private TranscriptSegment Seg(Speaker speaker, string text, int start, int end, string? name = null)
        => new(Guid.NewGuid(), _noteId, speaker, text, start, end, name);

    [Fact]
    public void ConsecutiveSameSpeakerSegmentsMergeIntoOneTurn()
    {
        var turns = NoteEnhancer.Turns(new[]
        {
            Seg(Speaker.Them, "Hi team.", 0, 900),
            Seg(Speaker.Them, "Quick update.", 1_200, 2_000),
            Seg(Speaker.Me, "Go ahead.", 2_100, 2_600),
        });
        Assert.Equal(2, turns.Count);
        Assert.Equal(new NoteEnhancer.Turn(Speaker.Them, 0, "Hi team. Quick update."), turns[0]);
        Assert.Equal(Speaker.Me, turns[1].Speaker);
    }

    [Fact]
    public void LongPauseStartsANewTurnForSameSpeaker()
        => Assert.Equal(2, NoteEnhancer.Turns(new[] { Seg(Speaker.Me, "First.", 0, 1_000), Seg(Speaker.Me, "Much later.", 10_000, 11_000) }).Count);

    [Fact]
    public void OutOfOrderSegmentsAreSortedAndBlankOnesDropped()
    {
        var turns = NoteEnhancer.Turns(new[]
        {
            Seg(Speaker.Me, "second", 5_000, 6_000),
            Seg(Speaker.Them, "   ", 1_000, 2_000),
            Seg(Speaker.Them, "first", 0, 1_000),
        });
        Assert.Equal(new[] { "first", "second" }, turns.Select(t => t.Text));
    }

    [Fact]
    public void DifferentVoicesOnTheOtherSideAreSeparateTurns()
    {
        var turns = NoteEnhancer.Turns(new[]
        {
            Seg(Speaker.Them, "Hi all.", 0, 800, "Speaker 1"), Seg(Speaker.Them, "Let's start.", 1_000, 1_800, "Speaker 1"),
            Seg(Speaker.Them, "Sounds good.", 2_000, 2_800, "Speaker 2"), Seg(Speaker.Them, "Agreed.", 3_000, 3_800),
        });
        Assert.Equal(new[] { "Speaker 1", "Speaker 2", "Them" }, turns.Select(t => t.Label));
        Assert.Equal("Hi all. Let's start.", turns[0].Text);
    }

    [Fact]
    public void TranscriptTextFormatsTimestampsAndSpeakers()
    {
        var text = NoteEnhancer.TranscriptText(new[]
        {
            Seg(Speaker.Them, "Launch is Friday.", 65_000, 67_000),
            Seg(Speaker.Me, "Great.", 3_725_000, 3_726_000),
        });
        Assert.Equal("[01:05] Them: Launch is Friday.\n[1:02:05] Me: Great.", text);
    }

    [Fact]
    public void VeryLongTranscriptKeepsBeginningAndEnd()
    {
        var longText = string.Concat(Enumerable.Repeat("word ", 30_000));
        var text = NoteEnhancer.TranscriptText(new[] { Seg(Speaker.Them, "START " + longText + " END", 0, 1_000) });
        Assert.True(text.Length < NoteEnhancer.MaxTranscriptCharacters + 100);
        Assert.Contains("START", text);
        Assert.EndsWith("END", text);
        Assert.Contains("omitted", text);
    }

    [Fact]
    public void ParseExtractsTitleLine()
    {
        var result = NoteEnhancer.Parse("TITLE: Beta launch sync\nTeam agreed on Friday.\n\n### Launch\n- Friday");
        Assert.Equal("Beta launch sync", result.Title);
        Assert.Equal("Team agreed on Friday.\n\n### Launch\n- Friday", result.Markdown);
    }

    [Fact]
    public void ParseToleratesMarkdownWrappedTitle()
    {
        Assert.Equal("Pricing review", NoteEnhancer.Parse("**TITLE:** Pricing review\nBody").Title);
        Assert.Equal("Pricing review", NoteEnhancer.Parse("# Title: Pricing review\nBody").Title);
    }

    [Fact]
    public void ParseWithoutTitleKeepsEverything()
    {
        var result = NoteEnhancer.Parse("### Topic\n- point");
        Assert.Null(result.Title);
        Assert.Equal("### Topic\n- point", result.Markdown);
    }

    [Fact]
    public void PromptIncludesNotesTranscriptProfileAndSkipsDefaultTitle()
    {
        var messages = NoteEnhancer.BuildMessages(Note.Untitled, "pricing?",
            new[] { Seg(Speaker.Them, "Price is 10 dollars.", 0, 1_000) },
            new UserProfile("Asha", "Product Manager", "Acme"));
        Assert.Equal(2, messages.Count);
        Assert.Equal("system", messages[0].Role);
        Assert.StartsWith("You are an expert meeting note-taker.", messages[0].Content);
        var user = messages[1].Content;
        Assert.DoesNotContain("Meeting title", user);
        Assert.Contains("About me:\n\"Me\" in the transcript is Asha, Product Manager at Acme.", user);
        Assert.Contains("My notes:\npricing?", user);
        Assert.Contains("[00:00] Them: Price is 10 dollars.", user);
    }

    [Fact]
    public async Task EnhanceAsksPandasServer()
    {
        var server = new StubServer();
        server.Responses[""] = (200, """{"choices":[{"message":{"content":"TITLE: Weekly sync\n### Launch\n- Friday"}}]}""");
        var backend = new PandaBackend(new Uri("https://api.test"));
        backend.Configure(() => Task.FromResult<string?>("tok"));
        var note = Note.NewLocal() with { UserNotes = "launch?" };
        var result = await NoteEnhancer.EnhanceAsync(note, Array.Empty<TranscriptSegment>(), new UserProfile(), new LlmService(backend, server));
        Assert.Equal("Weekly sync", result.Title);
        Assert.Equal("### Launch\n- Friday", result.Markdown);
        Assert.Equal(0.2, server.Calls.Single().Body["temperature"]!.GetValue<double>());
    }
}

/// <summary>Port of the Mac's MarkdownBlockTests, plus the inline styles the Windows renderer uses.</summary>
public class MarkdownTests
{
    [Fact]
    public void ParsesEnhancerOutputShapes()
    {
        var blocks = MarkdownBlock.Parse("Summary line.\n\n### Launch\n- Beta ships **Friday**\n  - pricing deck pending\n1. First step\n- [ ] Rahul: send deck\n- [x] Book room");
        Assert.Equal(new[]
        {
            new MarkdownBlock(MarkdownBlockKind.Paragraph, "Summary line."),
            MarkdownBlock.Spacer,
            new MarkdownBlock(MarkdownBlockKind.Heading, "Launch", Level: 3),
            new MarkdownBlock(MarkdownBlockKind.Bullet, "Beta ships **Friday**"),
            new MarkdownBlock(MarkdownBlockKind.Bullet, "pricing deck pending", Indent: 1),
            new MarkdownBlock(MarkdownBlockKind.Numbered, "First step", Number: "1"),
            new MarkdownBlock(MarkdownBlockKind.Task, "Rahul: send deck"),
            new MarkdownBlock(MarkdownBlockKind.Task, "Book room", Done: true),
        }, blocks);
    }

    [Fact]
    public void CollapsesRepeatedBlankLinesAndTrimsEdges()
        => Assert.Equal(new[] { new MarkdownBlock(MarkdownBlockKind.Paragraph, "A"), MarkdownBlock.Spacer, new MarkdownBlock(MarkdownBlockKind.Paragraph, "B") },
                        MarkdownBlock.Parse("\n\nA\n\n\n\nB\n\n"));

    [Fact]
    public void HashWithoutTextIsAParagraph()
        => Assert.Equal(new[] { new MarkdownBlock(MarkdownBlockKind.Paragraph, "#") }, MarkdownBlock.Parse("#"));

    [Fact]
    public void InlineStyles()
    {
        var runs = MarkdownInline.Parse("Ship **Friday** with *care*, run `make` and see [docs](https://x.test).");
        Assert.Equal(new[]
        {
            new InlineRun("Ship "),
            new InlineRun("Friday", InlineStyle.Bold),
            new InlineRun(" with "),
            new InlineRun("care", InlineStyle.Italic),
            new InlineRun(", run "),
            new InlineRun("make", InlineStyle.Code),
            new InlineRun(" and see "),
            new InlineRun("docs", InlineStyle.Link, "https://x.test"),
            new InlineRun("."),
        }, runs);
        Assert.Equal(new[] { new InlineRun("2 * 3 = 6") }, MarkdownInline.Parse("2 * 3 = 6"));
        Assert.Equal(new[] { new InlineRun("snake_case_name") }, MarkdownInline.Parse("snake_case_name"));
    }
}

public class LocalNotesDatabaseTests : IDisposable
{
    private readonly string _path = Path.Combine(Path.GetTempPath(), $"panda-{Guid.NewGuid()}.sqlite");

    public void Dispose()
    {
        foreach (var suffix in new[] { "", "-wal", "-shm" })
            try { File.Delete(_path + suffix); } catch { /* best effort */ }
    }

    [Fact]
    public void NotesAndTranscriptRoundTrip()
    {
        var note = Note.NewLocal("Weekly sync") with
        {
            EnhancedNotes = "### Launch\n- Friday",
            StartedAt = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000),
        };
        var noteId = note.Id;
        using (var db = new LocalNotesDatabase(_path))
        {
            db.SaveNote(note);
            db.InsertSegments(new[]
            {
                new TranscriptSegment(Guid.NewGuid(), noteId, Speaker.Them, "Hey.", 1_000, 1_800),
                new TranscriptSegment(Guid.NewGuid(), noteId, Speaker.Them, "Hello.", 0, 800, "Speaker 2"),
            });
        }
        // Opening it again (the speaker_name migration runs once) keeps everything.
        using var reopened = new LocalNotesDatabase(_path);
        var stored = Assert.Single(reopened.AllNotes());
        Assert.Equal(note, stored);
        var segments = reopened.Segments(noteId);
        Assert.Equal(new[] { "Speaker 2", null }, segments.Select(s => s.SpeakerName));
        Assert.Equal(new[] { "Speaker 2", "Them" }, segments.Select(s => s.Label));

        reopened.DeleteNote(noteId);
        Assert.Empty(reopened.AllNotes());
        Assert.Empty(reopened.Segments(noteId));
    }

    [Fact]
    public void StoreRaisesEventsForTheSync()
    {
        using var db = new LocalNotesDatabase(_path);
        var store = new NotesStore(db);
        var saved = new List<Note>();
        var deleted = new List<Guid>();
        store.NoteSaved += saved.Add;
        store.NotesDeleted += ids => deleted.AddRange(ids);

        var note = store.CreateNote();
        store.Save(note with { Title = "Renamed" });
        Assert.Equal("Renamed", Assert.Single(saved).Title);
        Assert.True(store.InsertSegments(new[] { new TranscriptSegment(Guid.NewGuid(), note.Id, Speaker.Me, "hi", 0, 500) }));
        Assert.Single(store.Segments(note.Id));
        Assert.Contains("**Me** [00:00]: hi", NotesStore.Markdown(store.Note(note.Id)!, store.Segments(note.Id)));

        store.DeleteNote(note.Id);
        Assert.Equal(new[] { note.Id }, deleted);
        Assert.Empty(store.Notes);
    }
}

/// <summary>Port of the Mac's PandaNotesSyncTests, against a stubbed Hasura (no live calls).</summary>
public class PandaNotesSyncTests
{
    private readonly StubServer _server = new();
    private readonly MemorySettings _settings = new();
    private readonly AccountManager _account;
    private readonly Dictionary<Guid, Note> _notes = new();
    private bool _enabled = true;

    public PandaNotesSyncTests()
    {
        var auth = new SubspaceAuthService(new Uri("https://auth.test/v1/graphql"), _server);
        _account = new AccountManager(auth, new MemorySecrets());
        _account.CompleteSignIn(TestTokens.Session(TimeSpan.FromHours(1), token: "tok-A", userId: "user-A"));
        _server.Responses["UpsertPandaNote"] = (200, """{"data":{"insert_karlo_panda_notes_one":{"id":"x"}}}""");
        _server.Responses["SoftDeletePandaNote"] = (200, """{"data":{"update_karlo_panda_notes":{"affected_rows":1}}}""");
    }

    private PandaNotesSync MakeSync() => new(_account, _settings, () => _enabled, id => _notes.GetValueOrDefault(id),
        new Uri("https://db.test/v1/graphql"), _server, debounce: TimeSpan.Zero);

    private Note MakeNote(string? ai = "## Decisions\n- **Launch** moves to Friday", string title = "Weekly sync")
    {
        var start = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
        var note = new Note
        {
            Id = Guid.NewGuid(), Title = title, UserNotes = "my own typing", EnhancedNotes = ai,
            CalendarEventId = "cal-1", StartedAt = start, EndedAt = start.AddSeconds(1440), CreatedAt = start, UpdatedAt = start,
        };
        _notes[note.Id] = note;
        return note;
    }

    [Fact]
    public async Task AINotesAreUpsertedWithTheUsersToken()
    {
        var sync = MakeSync();
        var note = MakeNote();
        sync.NoteSaved(note);
        await sync.WaitForScheduledFlushAsync();

        var call = Assert.Single(_server.CallsTo("UpsertPandaNote"));
        Assert.Equal("https://db.test/v1/graphql", call.Url.ToString());
        Assert.Equal("Bearer tok-A", call.Header("Authorization"));
        var row = call.Variables["object"]!.AsObject();
        Assert.Equal(note.Id.ToString().ToLowerInvariant(), row["id"]!.GetValue<string>());
        Assert.Equal("Weekly sync", row["title"]!.GetValue<string>());
        Assert.Equal("## Decisions\n- **Launch** moves to Friday", row["body_md"]!.GetValue<string>());
        Assert.Equal("Weekly sync\nDecisions\nLaunch moves to Friday", row["body_text"]!.GetValue<string>());
        Assert.Equal(1440, row["duration_seconds"]!.GetValue<int>());
        Assert.Equal("2027-01-15T08:00:00.000Z", row["meeting_started_at"]!.GetValue<string>());
        Assert.Equal("2027-01-15T08:24:00.000Z", row["meeting_ended_at"]!.GetValue<string>());
        Assert.True(row.ContainsKey("deleted_at") && row["deleted_at"] == null);
        // Only the AI notes leave the PC: no user_id (Hasura sets it), no typed notes, no calendar id.
        Assert.Equal(new[] { "body_md", "body_text", "deleted_at", "duration_seconds", "id", "meeting_ended_at",
                             "meeting_started_at", "title", "updated_at" }, row.Select(kv => kv.Key).OrderBy(k => k));
        Assert.DoesNotContain("my own typing", row.ToJsonString());
        Assert.DoesNotContain("cal-1", row.ToJsonString());
        Assert.Contains("on_conflict", call.Body["query"]!.GetValue<string>());
        Assert.Contains("constraint: karlo_panda_notes_pkey", call.Body["query"]!.GetValue<string>());
    }

    [Fact]
    public async Task AnUnchangedSaveSendsNothing()
    {
        var sync = MakeSync();
        var note = MakeNote();
        sync.NoteSaved(note);
        await sync.WaitForScheduledFlushAsync();
        sync.NoteSaved(note);
        await sync.WaitForScheduledFlushAsync();
        Assert.Single(_server.CallsTo("UpsertPandaNote"));

        var edited = note with { EnhancedNotes = "## Decisions\n- Launch moves to Monday" };
        _notes[note.Id] = edited;
        sync.NoteSaved(edited);
        await sync.WaitForScheduledFlushAsync();
        Assert.Equal(2, _server.CallsTo("UpsertPandaNote").Count);
    }

    [Fact]
    public async Task NotesWithoutAINotesStayLocal()
    {
        var sync = MakeSync();
        sync.NoteSaved(MakeNote(ai: null));
        sync.NoteSaved(MakeNote(ai: "   "));
        await sync.WaitForScheduledFlushAsync();
        Assert.Empty(_server.CallsTo("UpsertPandaNote"));
    }

    [Fact]
    public async Task AFailedUploadStaysQueuedAndIsRetried()
    {
        // Before the table existed: Hasura doesn't know the field.
        _server.Responses["UpsertPandaNote"] = (200, """{"errors":[{"message":"field 'insert_karlo_panda_notes_one' not found"}]}""");
        var sync = MakeSync();
        sync.NoteSaved(MakeNote());
        await sync.WaitForScheduledFlushAsync();
        Assert.Single(_server.CallsTo("UpsertPandaNote"));

        // The table exists now: the queued note goes out on the next flush.
        _server.Responses["UpsertPandaNote"] = (200, """{"data":{"insert_karlo_panda_notes_one":{"id":"x"}}}""");
        await sync.FlushAsync();
        Assert.Equal(2, _server.CallsTo("UpsertPandaNote").Count);
        await sync.FlushAsync();
        Assert.Equal(2, _server.CallsTo("UpsertPandaNote").Count); // nothing left to send
    }

    [Fact]
    public async Task ARowThatIsntThisAccountsIsAFailure()
    {
        _server.Responses["UpsertPandaNote"] = (200, """{"data":{"insert_karlo_panda_notes_one":null}}""");
        var sync = MakeSync();
        sync.NoteSaved(MakeNote());
        await sync.WaitForScheduledFlushAsync();
        await sync.FlushAsync();
        Assert.Equal(2, _server.CallsTo("UpsertPandaNote").Count); // still queued
    }

    [Fact]
    public async Task TheQueueSurvivesARestart()
    {
        _server.Responses["UpsertPandaNote"] = (503, "{}");
        var first = MakeSync();
        first.NoteSaved(MakeNote());
        await first.WaitForScheduledFlushAsync();

        _server.Responses["UpsertPandaNote"] = (200, """{"data":{"insert_karlo_panda_notes_one":{"id":"x"}}}""");
        var relaunched = MakeSync(); // same settings, same account
        await relaunched.FlushAsync();
        Assert.Equal(2, _server.CallsTo("UpsertPandaNote").Count);
    }

    [Fact]
    public async Task DeletingASentNoteSoftDeletesIt()
    {
        var sync = MakeSync();
        var sent = MakeNote();
        sync.NoteSaved(sent);
        await sync.WaitForScheduledFlushAsync();

        var neverSent = MakeNote(ai: null);
        _notes.Remove(sent.Id);
        _notes.Remove(neverSent.Id);
        sync.NotesDeleted(new[] { sent.Id, neverSent.Id });
        await sync.WaitForScheduledFlushAsync();

        var delete = Assert.Single(_server.CallsTo("SoftDeletePandaNote"));
        Assert.Equal(sent.Id.ToString().ToLowerInvariant(), delete.Variables["id"]!.GetValue<string>());
        Assert.EndsWith("Z", delete.Variables["now"]!.GetValue<string>());
    }

    [Fact]
    public async Task TurnedOffSendsNoNotesButStillDeletes()
    {
        var sync = MakeSync();
        var sent = MakeNote();
        sync.NoteSaved(sent);
        await sync.WaitForScheduledFlushAsync();

        _enabled = false;
        sync.NoteSaved(MakeNote());
        await sync.WaitForScheduledFlushAsync();
        Assert.Single(_server.CallsTo("UpsertPandaNote"));

        sync.NotesDeleted(new[] { sent.Id });
        await sync.WaitForScheduledFlushAsync();
        Assert.Single(_server.CallsTo("SoftDeletePandaNote"));
    }

    [Fact]
    public async Task SigningOutDropsTheQueue()
    {
        _server.Responses["UpsertPandaNote"] = (503, "{}");
        var sync = MakeSync();
        sync.NoteSaved(MakeNote());
        await sync.WaitForScheduledFlushAsync();
        Assert.Single(_server.CallsTo("UpsertPandaNote"));

        _account.SignOut();
        // Someone else signs in on this PC: the first account's queue must not go to them.
        _server.Responses["UpsertPandaNote"] = (200, """{"data":{"insert_karlo_panda_notes_one":{"id":"x"}}}""");
        _account.CompleteSignIn(TestTokens.Session(TimeSpan.FromHours(1), token: "tok-B", userId: "user-B", phone: "+919999999999"));
        await sync.FlushAsync();
        await Task.Delay(100);
        Assert.Single(_server.CallsTo("UpsertPandaNote"));
        Assert.Equal("user-B", _settings.GetString("zibi_notes_sync_user"));
    }

    [Fact]
    public void PlainText()
        => Assert.Equal("T\nHead\nFirst step\nDone code\nquote link",
                        PandaNotesSync.PlainText("T", "# Head\n\n1. First *step*\n- [x] Done `code`\n> quote [link](http://x)"));
}

public class MeetingTranscriberTests
{
    [Fact]
    public void MostWordsWin()
    {
        Assert.Equal(1, MeetingTranscriber.MainSpeaker(new int?[] { 1, 1, 0, 1 }));
        Assert.Equal(2, MeetingTranscriber.MainSpeaker(new int?[] { 2, 3 })); // a tie goes to the lower number
        Assert.Null(MeetingTranscriber.MainSpeaker(new int?[] { null, null }));
        Assert.Null(MeetingTranscriber.MainSpeaker(Array.Empty<int?>()));
    }

    [Fact]
    public void TheOtherSideAsksForDiarization()
    {
        var listen = new PandaBackend(new Uri("https://api.test")).ListenUri;
        var them = MeetingTranscriber.BuildUri(listen, new MeetingTranscriber.Options("nova-3-general", "en-US", new[] { "AgentPanda" }, Diarize: true));
        Assert.Equal("wss://api.test/panda/listen?encoding=linear16&sample_rate=16000&channels=1&model=nova-3-general&language=en-US" +
                     "&punctuate=true&smart_format=true&interim_results=true&endpointing=500&diarize=true&keyterm=AgentPanda", them.ToString());
        var me = MeetingTranscriber.BuildUri(listen, new MeetingTranscriber.Options("nova-2", "hi", new[] { "AgentPanda" }));
        Assert.DoesNotContain("diarize", me.Query);
        Assert.DoesNotContain("keyterm", me.Query); // keyterms only on Nova-3 + English
    }

    private static MeetingTranscriber Stream(FakeListenServer server)
    {
        var backend = new PandaBackend(server.BaseUri);
        backend.Configure(() => Task.FromResult<string?>("token"));
        backend.SetSignedIn(true);
        return new MeetingTranscriber("them", new MeetingTranscriber.Options("nova-3", "en", Array.Empty<string>()), backend);
    }

    private static async Task WaitUntil(Func<bool> condition, TimeSpan timeout)
    {
        var deadline = DateTime.UtcNow + timeout;
        while (!condition() && DateTime.UtcNow < deadline) await Task.Delay(50);
    }

    // The server answers 401 when its sign-in check can't reach the auth backend for a moment.
    // That must not cost a meeting its transcript (it used to stop the stream for good).
    [Fact]
    public async Task ARefusedSignInCheckIsRetriedAndTheMeetingKeepsItsWords()
    {
        using var server = new FakeListenServer { RejectHandshakes = 2 };
        var stream = Stream(server);
        var lines = new System.Collections.Concurrent.ConcurrentQueue<string>();
        var errors = new System.Collections.Concurrent.ConcurrentQueue<string>();
        stream.OnFinal = (text, _, _, _) => lines.Enqueue(text);
        stream.OnError = errors.Enqueue;
        stream.Start(DateTimeOffset.Now);
        stream.Send(new byte[3200]); // said while the server was refusing: kept and sent once it opens

        await WaitUntil(() => server.Handshakes >= 3, TimeSpan.FromSeconds(15));
        await Task.Delay(300);
        await stream.FinishAsync(); // CloseStream → the fake answers "bytes N"

        Assert.Equal(3, server.Handshakes);
        Assert.Contains("bytes 3200", lines);
        Assert.DoesNotContain(errors, e => e.Contains("sign in"));
    }

    [Fact]
    public async Task APersistentRefusalStopsAndAsksToSignIn()
    {
        using var server = new FakeListenServer { RejectHandshakes = 100 };
        var stream = Stream(server);
        var told = new TaskCompletionSource();
        stream.OnError = e => { if (e.Contains("sign in")) told.TrySetResult(); };
        stream.Start(DateTimeOffset.Now);

        var first = await Task.WhenAny(told.Task, Task.Delay(TimeSpan.FromSeconds(20)));
        stream.Cancel();
        Assert.Same(told.Task, first);
        Assert.Equal(1 + MeetingTranscriber.MaxAuthRetries, server.Handshakes);
    }
}

public class PcmTests
{
    [Fact]
    public void ResamplesFortyEightKilohertzToSixteen()
    {
        var resampler = new LinearResampler(48_000);
        var pcm = resampler.Process(new float[4_800]); // 0.1 s
        Assert.InRange(pcm.Length, 3_190, 3_200);       // ≈ 1,600 samples × 2 bytes
    }

    [Fact]
    public void StereoFloatToMono()
    {
        var buffer = new byte[16];
        BitConverter.GetBytes(0.5f).CopyTo(buffer, 0);
        BitConverter.GetBytes(-0.5f).CopyTo(buffer, 4);
        BitConverter.GetBytes(1f).CopyTo(buffer, 8);
        BitConverter.GetBytes(1f).CopyTo(buffer, 12);
        Assert.Equal(new[] { 0f, 1f }, PcmConverter.ToMonoFloat(buffer, 16, channels: 2, bitsPerSample: 32, isFloat: true));
        Assert.Equal(0.5, PcmConverter.Peak(BitConverter.GetBytes((short)16_384)), 3);
    }

    [Fact]
    public void SilenceKeepsLoopbackAudioOnTheClock()
    {
        var t0 = DateTimeOffset.FromUnixTimeSeconds(1_000);
        var filler = new SilenceFiller();
        filler.Start(t0);
        // Steady audio: nothing added.
        Assert.Equal(3_200, filler.Feed(new byte[3_200], t0.AddSeconds(0.1)).Length);
        Assert.Empty(filler.Tick(t0.AddSeconds(0.2)));
        // Nothing playing for a second: the timer fills it with silence…
        var silence = filler.Tick(t0.AddSeconds(1.1));
        Assert.InRange(silence.Length, 27_000, 29_000); // ≈ 0.9 s of 16 kHz Int16, minus the 0.1 s margin
        Assert.All(silence, b => Assert.Equal(0, b));
        // …and audio arriving after a gap is preceded by the rest of it.
        var resumed = filler.Feed(new byte[3_200], t0.AddSeconds(2.0));
        Assert.InRange(resumed.Length, 3_200 + 25_000, 3_200 + 32_000);
        Assert.Equal(0, resumed.Length % 2);
    }
}

/// <summary>Port of the Mac's EchoFilterTests.</summary>
public class EchoFilterTests
{
    private readonly Guid _noteId = Guid.NewGuid();
    private TranscriptSegment Me(string text, int start, int end) => new(Guid.NewGuid(), _noteId, Speaker.Me, text, start, end, null);
    private TranscriptSegment Them(string text, int start, int end) => new(Guid.NewGuid(), _noteId, Speaker.Them, text, start, end, "Speaker 1");

    [Fact]
    public void TheMicHearingTheSpeakersIsEcho()
    {
        var theirs = new[] { Them("We will launch the beta on Friday.", 10_000, 13_000) };
        Assert.True(EchoFilter.IsEcho(Me("we'll launch the beta on friday", 10_400, 13_200), theirs));
        Assert.True(EchoFilter.IsEcho(Me("We will launch the beta on Friday.", 10_300, 13_100), theirs));
    }

    [Fact]
    public void AnEchoSplitAcrossTheirLinesIsStillEcho()
        => Assert.True(EchoFilter.IsEcho(Me("we will launch the beta on friday after the review", 10_200, 13_700),
            new[] { Them("We will launch the beta", 10_000, 11_500), Them("on Friday after the review.", 11_600, 13_500) }));

    [Fact]
    public void WhatTheUserSaysStays()
    {
        var theirs = new[] { Them("We will launch the beta on Friday.", 10_000, 13_000) };
        Assert.False(EchoFilter.IsEcho(Me("I think we should wait for the design review first", 13_500, 16_000), theirs));
        Assert.False(EchoFilter.IsEcho(Me("We will launch the beta on Friday.", 30_000, 33_000), theirs)); // long after
        Assert.False(EchoFilter.IsEcho(Me("We will launch the beta on Friday.", 10_000, 13_000), Array.Empty<TranscriptSegment>()));
        Assert.False(EchoFilter.IsEcho(Me("sorry to cut in but can we move the beta because the pricing page is not ready", 10_200, 15_000),
            new[] { Them("the beta is on Friday", 10_000, 12_000) }));
    }

    [Fact]
    public void ShortLinesNeedAnExactMatch()
    {
        Assert.True(EchoFilter.IsEcho(Me("Yes.", 5_000, 5_400), new[] { Them("yes", 4_900, 5_300) }));
        Assert.False(EchoFilter.IsEcho(Me("Okay.", 5_000, 5_400), new[] { Them("okay so the plan is", 4_800, 6_000) }));
    }

    [Fact]
    public void Words()
    {
        Assert.Equal(new[] { "dont", "launch", "on", "friday" }, EchoFilter.Words("Don't — launch, on FRIDAY!"));
        Assert.Equal(new[] { "कल", "मिलते", "हैं" }, EchoFilter.Words("कल मिलते हैं"));
    }
}
