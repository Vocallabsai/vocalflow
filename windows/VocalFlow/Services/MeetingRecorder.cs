using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Windows.Threading;
using VocalFlow.Core;

namespace VocalFlow.Services;

/// <summary>
/// Records a meeting into a note: mic → "Me" stream, system audio (WASAPI loopback) → "Them" stream
/// with Deepgram diarization ("Speaker 1", "Speaker 2"…), each through its own connection to AgentPanda's
/// server. Final lines are appended to the note's transcript and saved every few seconds; on stop the
/// transcript is flushed and AI notes are written. Port of the macOS MeetingRecorder. Used from the UI
/// thread; property changes are raised there.
/// </summary>
public sealed class MeetingRecorder : INotifyPropertyChanged
{
    public enum RecorderState { Idle, Recording, Stopping }

    private readonly AppState _appState;
    private readonly NotesStore _store;
    private readonly AudioEngine _micEngine = new();
    private SystemAudioCapture? _systemCapture;
    private MeetingTranscriber? _meStream;
    private MeetingTranscriber? _themStream;
    private List<TranscriptSegment> _unsaved = new();
    /// <summary>
    /// When each unsaved "Me" line arrived. They wait <see cref="EchoHold"/> before being saved, so an
    /// other-side line that arrives a little later can still show them to be echo (<see cref="EchoFilter"/>).
    /// </summary>
    private readonly Dictionary<Guid, DateTime> _meArrivals = new();
    private static readonly TimeSpan EchoHold = TimeSpan.FromSeconds(6);
    private int _echoLinesRemoved;
    private DispatcherTimer? _flushTimer;
    /// <summary>Added to this session's times so a resumed recording continues after the note's existing transcript.</summary>
    private int _sessionOffsetMs;
    private readonly HashSet<Guid> _enhancing = new();

    public MeetingRecorder(AppState appState, NotesStore store)
    {
        _appState = appState;
        _store = store;
    }

    // MARK: - Observable state

    private RecorderState _state = RecorderState.Idle;
    public RecorderState State { get => _state; private set => Set(ref _state, value); }

    public bool IsRecording => State == RecorderState.Recording;

    private Guid? _activeNoteId;
    public Guid? ActiveNoteId { get => _activeNoteId; private set => Set(ref _activeNoteId, value); }

    private List<TranscriptSegment> _segments = new();
    /// <summary>Full transcript of the active note (previous sessions + this one), in time order.</summary>
    public IReadOnlyList<TranscriptSegment> Segments => _segments;

    private string _interimMe = "";
    public string InterimMe { get => _interimMe; private set => Set(ref _interimMe, value); }

    private string _interimThem = "";
    public string InterimThem { get => _interimThem; private set => Set(ref _interimThem, value); }

    private DateTimeOffset? _recordingStartedAt;
    public DateTimeOffset? RecordingStartedAt { get => _recordingStartedAt; private set => Set(ref _recordingStartedAt, value); }

    private string? _lastError;
    public string? LastError { get => _lastError; set => Set(ref _lastError, value); }

    /// <summary>Notes whose AI notes are being written (drives "Writing your notes…").</summary>
    public bool IsEnhancing(Guid noteId) => _enhancing.Contains(noteId);

    public bool CanEnhance(Guid noteId)
        => _appState.IsLlmConfigured && !_enhancing.Contains(noteId) && !(IsRecording && ActiveNoteId == noteId);

    // MARK: - Start / stop

    public void Start(Guid noteId)
    {
        if (State != RecorderState.Idle) return;
        if (!PandaBackend.Shared.IsSignedIn)
        {
            LastError = "Sign in to AgentPanda to record meetings.";
            return;
        }
        if (_store.Note(noteId) is not { } note) return;

        LastError = null;
        State = RecorderState.Recording;
        ActiveNoteId = noteId;
        _appState.IsMeetingActive = true;
        InterimMe = "";
        InterimThem = "";

        var existing = _store.Segments(noteId);
        _segments = existing;
        _sessionOffsetMs = existing.Count == 0 ? 0 : existing.Max(s => s.EndMs) + 1_000;
        _unsaved = new();
        _meArrivals.Clear();
        _echoLinesRemoved = 0;
        OnPropertyChanged(nameof(Segments));

        var sessionStart = DateTimeOffset.UtcNow;
        RecordingStartedAt = sessionStart;
        _store.Save(note with { StartedAt = note.StartedAt ?? sessionStart, EndedAt = null });

        var options = new MeetingTranscriber.Options(_appState.SelectedModel, _appState.SelectedLanguage,
                                                     _appState.FocusWordTerms);
        var me = MakeStream("me", Speaker.Me, options, noteId);
        me.Start(sessionStart);
        _meStream = me;
        try
        {
            _micEngine.StartCapture(_appState.SelectedAudioDeviceUid, buffer => me.Send(buffer));
        }
        catch (Exception e)
        {
            LastError = $"Microphone failed: {e.Message}";
            Debug.WriteLine($"[meeting] mic capture failed: {e.Message}");
        }

        if (_appState.CaptureSystemAudio)
        {
            // Many people on one stream: Deepgram tells their voices apart.
            var them = MakeStream("them", Speaker.Them, options with { Diarize = true }, noteId);
            them.Start(sessionStart);
            _themStream = them;
            var capture = new SystemAudioCapture();
            try
            {
                capture.Start(buffer => them.Send(buffer));
                _systemCapture = capture;
            }
            catch (Exception e)
            {
                them.Cancel();
                _themStream = null;
                LastError = $"Couldn't capture system audio. Only your mic is being transcribed. ({e.Message})";
            }
        }

        _flushTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(8) };
        _flushTimer.Tick += (_, _) => Flush();
        _flushTimer.Start();
        Debug.WriteLine($"[meeting] recording started for note {noteId}");
    }

    public async Task StopAsync()
    {
        if (State != RecorderState.Recording || ActiveNoteId is not { } noteId) return;
        State = RecorderState.Stopping;
        _flushTimer?.Stop();
        _flushTimer = null;

        _micEngine.StopCapture();
        _systemCapture?.Stop();
        _systemCapture = null;

        // Let both streams deliver their last finals before flushing.
        var streams = new[] { _meStream, _themStream }.Where(s => s != null).Select(s => s!.FinishAsync());
        await Task.WhenAll(streams);
        _meStream = null;
        _themStream = null;
        InterimMe = "";
        InterimThem = "";

        RemoveEchoes();
        Flush(includingRecentMe: true);
        if (_store.Note(noteId) is { } note) _store.Save(note with { EndedAt = DateTimeOffset.UtcNow });

        State = RecorderState.Idle;
        ActiveNoteId = null;
        RecordingStartedAt = null;
        _appState.IsMeetingActive = false;
        Debug.WriteLine($"[meeting] recording stopped; {_segments.Count} transcript lines, {_echoLinesRemoved} echo lines from the speakers removed");

        if (_appState.IsLlmConfigured && _appState.AutoGenerateNotes) await EnhanceAsync(noteId);
    }

    // MARK: - AI notes

    /// <summary>
    /// Writes AI notes from the note's own notes + transcript. Overwrites earlier AI notes; renames the
    /// note if it still has the default title.
    /// </summary>
    public async Task EnhanceAsync(Guid noteId)
    {
        if (!_appState.IsLlmConfigured)
        {
            LastError = "Sign in to AgentPanda to generate notes.";
            return;
        }
        if (_enhancing.Contains(noteId) || _store.Note(noteId) is not { } note) return;
        _enhancing.Add(noteId);
        OnPropertyChanged(nameof(IsEnhancing));
        try
        {
            IReadOnlyList<TranscriptSegment> transcript = ActiveNoteId == noteId ? _segments.ToList() : _store.Segments(noteId);
            if (transcript.Count == 0 && string.IsNullOrWhiteSpace(note.UserNotes))
            {
                LastError = "Nothing to summarize yet. Record a meeting or type some notes first.";
                return;
            }
            var result = await NoteEnhancer.EnhanceAsync(note, transcript, _appState.UserProfile, _appState.LlmService);
            // Re-read: the user may have edited the note while the AI was writing.
            if (_store.Note(noteId) is not { } latest) return;
            latest = latest with { EnhancedNotes = result.Markdown };
            if (result.Title != null && (string.IsNullOrWhiteSpace(latest.Title) || latest.Title == Note.Untitled))
                latest = latest with { Title = result.Title };
            _store.Save(latest);
        }
        catch (ApiException e)
        {
            LastError = $"Couldn't generate notes: {e.UserMessage}";
        }
        catch (Exception e)
        {
            LastError = $"Couldn't generate notes: {e.Message}";
        }
        finally
        {
            _enhancing.Remove(noteId);
            OnPropertyChanged(nameof(IsEnhancing));
        }
    }

    // MARK: - Internals

    private MeetingTranscriber MakeStream(string label, Speaker speaker, MeetingTranscriber.Options options, Guid noteId)
    {
        var stream = new MeetingTranscriber(label, options);
        stream.OnInterim = text => AppState.OnUi(() =>
        {
            if (speaker == Speaker.Me) InterimMe = text;
            else InterimThem = text;
        });
        stream.OnFinal = (text, start, end, voice) => AppState.OnUi(() =>
        {
            if (ActiveNoteId != noteId) return;
            var segment = new TranscriptSegment(
                Guid.NewGuid(), noteId, speaker, text,
                _sessionOffsetMs + (int)(start * 1000),
                _sessionOffsetMs + (int)(end * 1000),
                speaker == Speaker.Them && voice is { } v ? $"Speaker {v + 1}" : null);
            // The mic heard the other side through the speakers: that's them, not the user.
            if (speaker == Speaker.Me && EchoFilter.IsEcho(segment, _segments))
            {
                _echoLinesRemoved++;
                return;
            }
            // Keep the list ordered: the two streams' finals can arrive slightly out of order.
            var index = _segments.FindLastIndex(s => s.StartMs <= segment.StartMs);
            _segments.Insert(index + 1, segment);
            _unsaved.Add(segment);
            if (speaker == Speaker.Me) _meArrivals[segment.Id] = DateTime.UtcNow;
            else RemoveEchoes(); // an other-side line can arrive after the mic's echo of it
            OnPropertyChanged(nameof(Segments));
        });
        stream.OnError = message => AppState.OnUi(() => LastError = message);
        return stream;
    }

    /// <summary>Drops unsaved "Me" lines that turn out to repeat the other side (<see cref="EchoFilter"/>).</summary>
    private void RemoveEchoes()
    {
        var echoes = _unsaved.Where(s => s.Speaker == Speaker.Me && EchoFilter.IsEcho(s, _segments))
                             .Select(s => s.Id).ToHashSet();
        if (echoes.Count == 0) return;
        _segments.RemoveAll(s => echoes.Contains(s.Id));
        _unsaved.RemoveAll(s => echoes.Contains(s.Id));
        foreach (var id in echoes) _meArrivals.Remove(id);
        _echoLinesRemoved += echoes.Count;
        OnPropertyChanged(nameof(Segments));
    }

    /// <summary>Saves finished lines. Recent "Me" lines wait a few seconds unless the recording is over.</summary>
    private void Flush(bool includingRecentMe = false)
    {
        var cutoff = DateTime.UtcNow - EchoHold;
        var batch = _unsaved.Where(s => includingRecentMe || s.Speaker != Speaker.Me
                                        || !_meArrivals.TryGetValue(s.Id, out var arrived) || arrived <= cutoff).ToList();
        if (batch.Count == 0) return;
        var ids = batch.Select(s => s.Id).ToHashSet();
        _unsaved.RemoveAll(s => ids.Contains(s.Id));
        foreach (var id in ids) _meArrivals.Remove(id);
        // On failure, put them back (ahead of anything new) and retry on the next tick.
        if (!_store.InsertSegments(batch)) _unsaved.InsertRange(0, batch);
    }

    // MARK: - INotifyPropertyChanged

    public event PropertyChangedEventHandler? PropertyChanged;

    private void OnPropertyChanged([CallerMemberName] string? name = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    private void Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        OnPropertyChanged(name);
    }
}
