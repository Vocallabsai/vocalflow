using System.Diagnostics;
using NAudio.Wave;
using VocalFlow.Core;
using Timer = System.Threading.Timer;

namespace VocalFlow.Services;

/// <summary>
/// Captures everything the PC is playing (the other people on a Zoom/Meet/Teams call) with WASAPI
/// loopback on the default output device, and emits 16 kHz mono Int16 buffers: the format
/// <see cref="AudioEngine"/> produces for the mic. Windows port of the macOS SystemAudioCapture
/// (Core Audio process tap). Loopback sends nothing while nothing plays, so a
/// <see cref="SilenceFiller"/> keeps the stream on the clock.
/// </summary>
public sealed class SystemAudioCapture : IDisposable
{
    private readonly object _lock = new();
    private WasapiLoopbackCapture? _capture;
    private LinearResampler? _resampler;
    private SilenceFiller? _filler;
    private Timer? _ticker;
    private Action<byte[]>? _callback;

    /// <summary>Starts capturing; <paramref name="callback"/> receives PCM16 mono 16 kHz buffers on a background thread.</summary>
    public void Start(Action<byte[]> callback)
    {
        Stop();
        var capture = new WasapiLoopbackCapture();
        var filler = new SilenceFiller();
        filler.Start(DateTimeOffset.UtcNow);
        lock (_lock)
        {
            _capture = capture;
            _resampler = new LinearResampler(capture.WaveFormat.SampleRate);
            _filler = filler;
            _callback = callback;
        }
        capture.DataAvailable += OnDataAvailable;
        capture.RecordingStopped += (_, e) =>
        {
            if (e.Exception != null) Debug.WriteLine($"[system-audio] stopped: {e.Exception.Message}");
            capture.Dispose();
        };
        capture.StartRecording();
        _ticker = new Timer(_ => Tick(), null, TimeSpan.FromMilliseconds(100), TimeSpan.FromMilliseconds(100));
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs e)
    {
        byte[] output;
        Action<byte[]>? callback;
        lock (_lock)
        {
            if (_capture == null || _resampler == null || _filler == null || !ReferenceEquals(sender, _capture)) return;
            var fmt = _capture.WaveFormat;
            bool isFloat = fmt.Encoding == WaveFormatEncoding.IeeeFloat ||
                           (fmt.Encoding == WaveFormatEncoding.Extensible && fmt.BitsPerSample == 32);
            var mono = PcmConverter.ToMonoFloat(e.Buffer, e.BytesRecorded, fmt.Channels, fmt.BitsPerSample, isFloat);
            if (mono.Length == 0) return;
            var pcm = _resampler.Process(mono);
            if (pcm.Length == 0) return;
            output = _filler.Feed(pcm, DateTimeOffset.UtcNow);
            callback = _callback;
        }
        callback?.Invoke(output);
    }

    private void Tick()
    {
        byte[] silence;
        Action<byte[]>? callback;
        lock (_lock)
        {
            if (_filler == null) return;
            silence = _filler.Tick(DateTimeOffset.UtcNow);
            callback = _callback;
        }
        if (silence.Length > 0) callback?.Invoke(silence);
    }

    public void Stop()
    {
        _ticker?.Dispose();
        _ticker = null;
        WasapiLoopbackCapture? capture;
        lock (_lock)
        {
            capture = _capture;
            _capture = null;
            _resampler = null;
            _filler = null;
            _callback = null;
        }
        try { capture?.StopRecording(); } catch { /* already stopped */ }
    }

    public void Dispose() => Stop();
}
