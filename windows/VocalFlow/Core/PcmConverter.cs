namespace VocalFlow.Core;

/// <summary>
/// Turns captured audio into what AgentPanda's server wants: 16 kHz mono 16-bit little-endian PCM. Pure,
/// shared by the mic (<c>AudioEngine</c>) and system audio (<c>SystemAudioCapture</c>).
/// </summary>
public static class PcmConverter
{
    public const int TargetSampleRate = 16_000;

    /// <summary>Convert an interleaved capture buffer to mono float samples in [-1, 1].</summary>
    public static float[] ToMonoFloat(byte[] buffer, int bytesRecorded, int channels, int bitsPerSample, bool isFloat)
    {
        channels = Math.Max(1, channels);
        int bytesPerSample = bitsPerSample / 8;
        if (bytesPerSample == 0) return Array.Empty<float>();

        int frames = bytesRecorded / bytesPerSample / channels;
        var mono = new float[frames];
        for (int frame = 0; frame < frames; frame++)
        {
            float sum = 0f;
            for (int ch = 0; ch < channels; ch++)
            {
                int idx = (frame * channels + ch) * bytesPerSample;
                sum += bytesPerSample switch
                {
                    4 when isFloat => BitConverter.ToSingle(buffer, idx),
                    2 => BitConverter.ToInt16(buffer, idx) / 32768f,
                    4 => BitConverter.ToInt32(buffer, idx) / 2147483648f,
                    3 => (buffer[idx] | (buffer[idx + 1] << 8) | ((sbyte)buffer[idx + 2] << 16)) / 8388608f,
                    _ => 0f,
                };
            }
            mono[frame] = sum / channels;
        }
        return mono;
    }

    /// <summary>The loudest sample of a PCM16 buffer, 0…1 (the setup's microphone check).</summary>
    public static double Peak(byte[] pcm16)
    {
        int peak = 0;
        for (int i = 0; i + 1 < pcm16.Length; i += 2)
            peak = Math.Max(peak, Math.Abs((int)BitConverter.ToInt16(pcm16, i)));
        return peak / 32768.0;
    }
}

/// <summary>Stateful linear-interpolation resampler to 16-bit PCM (continuous across blocks).</summary>
public sealed class LinearResampler
{
    private readonly double _step;   // source samples advanced per output sample
    private double _nextT;           // absolute source coordinate of the next output sample
    private float _prev;             // sample at absolute index (_base - 1)
    private long _base;              // absolute index of the first sample of the current block

    public LinearResampler(int sourceRate, int targetRate = PcmConverter.TargetSampleRate)
    {
        _step = (double)sourceRate / targetRate;
    }

    public byte[] Process(float[] s)
    {
        int n = s.Length;
        if (n == 0) return Array.Empty<byte>();

        var outSamples = new List<short>(n + 4);
        while (Math.Floor(_nextT) <= _base + n - 2)
        {
            long i = (long)Math.Floor(_nextT);
            double f = _nextT - i;
            float left = i < _base ? _prev : s[i - _base];
            float right = s[i + 1 - _base];
            float v = left + (right - left) * (float)f;

            int q = (int)Math.Round(v * 32767f);
            outSamples.Add((short)Math.Clamp(q, short.MinValue, short.MaxValue));
            _nextT += _step;
        }

        _prev = s[n - 1];
        _base += n;

        var bytes = new byte[outSamples.Count * 2];
        for (int k = 0; k < outSamples.Count; k++)
        {
            bytes[k * 2] = (byte)(outSamples[k] & 0xFF);
            bytes[k * 2 + 1] = (byte)((outSamples[k] >> 8) & 0xFF);
        }
        return bytes;
    }
}

/// <summary>
/// Keeps a 16 kHz PCM16 stream in step with the clock. Windows' loopback capture delivers nothing
/// while nothing is playing, but Deepgram times words by the audio it has received: without the
/// silence, every quiet stretch would pull the "Them" timeline earlier than the mic's. Pure: the
/// caller passes the time.
/// </summary>
public sealed class SilenceFiller
{
    private const int BytesPerSecond = PcmConverter.TargetSampleRate * 2;
    /// <summary>Fill only gaps longer than this (real audio arrives in ~10–30 ms packets).</summary>
    private static readonly TimeSpan MinGap = TimeSpan.FromMilliseconds(200);

    private DateTimeOffset _start;
    private long _sentBytes;
    private bool _started;

    public void Start(DateTimeOffset now)
    {
        _start = now;
        _sentBytes = 0;
        _started = true;
    }

    /// <summary>Real audio arrived: returns it, preceded by silence for any gap since the last audio.</summary>
    public byte[] Feed(byte[] pcm, DateTimeOffset now)
    {
        if (!_started) Start(now);
        var gap = GapBytes(now, pcm.Length);
        _sentBytes += gap + pcm.Length;
        if (gap == 0) return pcm;
        var output = new byte[gap + pcm.Length];
        Buffer.BlockCopy(pcm, 0, output, (int)gap, pcm.Length);
        return output;
    }

    /// <summary>Called on a timer: silence to send when audio has stopped arriving, else empty.</summary>
    public byte[] Tick(DateTimeOffset now)
    {
        if (!_started) return Array.Empty<byte>();
        var gap = GapBytes(now - MinGap / 2, 0);
        if (gap == 0) return Array.Empty<byte>();
        _sentBytes += gap;
        return new byte[gap];
    }

    /// <summary>Bytes of silence that put the stream back on the clock, given <paramref name="incoming"/> bytes about to be sent.</summary>
    private long GapBytes(DateTimeOffset now, int incoming)
    {
        var expected = (long)((now - _start).TotalSeconds * BytesPerSecond);
        var behind = expected - _sentBytes - incoming;
        if (behind < (long)(MinGap.TotalSeconds * BytesPerSecond)) return 0;
        return behind & ~1L; // whole samples
    }
}
