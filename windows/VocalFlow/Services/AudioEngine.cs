using NAudio.CoreAudioApi;
using NAudio.Wave;
using VocalFlow.Core;

namespace VocalFlow.Services;

/// <summary>
/// Captures microphone audio via WASAPI and converts it to Deepgram's required format:
/// 16 kHz, mono, linear PCM, 16-bit signed little-endian. Mirrors the macOS AudioEngine, which
/// used AVAudioEngine + AVAudioConverter. Resampling is a stateful linear interpolator so it
/// stays continuous across capture callbacks.
/// </summary>
public sealed class AudioEngine
{
    private WasapiCapture? _capture;
    private LinearResampler? _resampler;
    private volatile bool _isCapturing;
    private Action<byte[]>? _callback;

    /// <summary>Lists active audio capture endpoints. The returned Id is the WASAPI endpoint id.</summary>
    public static IReadOnlyList<AudioInputDevice> AvailableInputDevices()
    {
        var list = new List<AudioInputDevice>();
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active))
            {
                list.Add(new AudioInputDevice(device.ID, device.FriendlyName));
                device.Dispose();
            }
        }
        catch { /* return what we have */ }
        return list;
    }

    /// <summary>
    /// Start capture. <paramref name="callback"/> receives PCM16 mono 16 kHz byte buffers.
    /// Pass a non-empty <paramref name="deviceUid"/> to pin a specific mic; empty = system default.
    /// </summary>
    public void StartCapture(string? deviceUid, Action<byte[]> callback)
    {
        var device = ResolveDevice(deviceUid);
        var capture = new WasapiCapture(device) { ShareMode = AudioClientShareMode.Shared };

        _callback = callback;
        _resampler = new LinearResampler(capture.WaveFormat.SampleRate);
        capture.DataAvailable += OnDataAvailable;
        capture.RecordingStopped += (_, _) =>
        {
            capture.Dispose();
            device.Dispose();
        };

        _capture = capture;
        _isCapturing = true;
        capture.StartRecording();
    }

    private static MMDevice ResolveDevice(string? deviceUid)
    {
        var enumerator = new MMDeviceEnumerator();
        try
        {
            if (!string.IsNullOrEmpty(deviceUid))
            {
                try
                {
                    var dev = enumerator.GetDevice(deviceUid);
                    if (dev != null && dev.State == DeviceState.Active) return dev;
                    dev?.Dispose();
                }
                catch { /* fall through to default */ }
            }
            return enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Console);
        }
        finally { enumerator.Dispose(); }
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs e)
    {
        if (!_isCapturing || _callback == null || _resampler == null || _capture == null) return;

        var fmt = _capture.WaveFormat;
        bool isFloat = fmt.Encoding == WaveFormatEncoding.IeeeFloat ||
                       (fmt.Encoding == WaveFormatEncoding.Extensible && fmt.BitsPerSample == 32);
        var mono = PcmConverter.ToMonoFloat(e.Buffer, e.BytesRecorded, fmt.Channels, fmt.BitsPerSample, isFloat);
        if (mono.Length == 0) return;

        var pcm = _resampler.Process(mono);
        if (pcm.Length > 0) _callback(pcm);
    }

    public void StopCapture()
    {
        _isCapturing = false;
        try { _capture?.StopRecording(); } catch { }
        _capture = null;
        _resampler = null;
        _callback = null;
    }
}
