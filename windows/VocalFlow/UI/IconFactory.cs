using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Windows.Media.Imaging;
using VocalFlow.Core;

namespace VocalFlow.UI;

/// <summary>
/// The bee icon (Assets/agentpanda.ico, packed from the Mac app's icon by scripts/make-ico.py) for windows
/// and the tray. Tray states draw a small badge on the bee: red dot = recording, honey dots =
/// transcribing, warning triangle = error.
/// </summary>
public static class IconFactory
{
    private static readonly Uri IconUri = new("pack://application:,,,/Assets/agentpanda.ico", UriKind.Absolute);
    private static readonly Dictionary<string, Icon> Cache = new();
    private static System.Windows.Media.ImageSource? _appImage;

    /// <summary>The bee as a window icon (WPF picks the right size from the .ico for title bar and taskbar).</summary>
    public static System.Windows.Media.ImageSource AppImage()
    {
        if (_appImage != null) return _appImage;
        var frame = BitmapFrame.Create(IconUri);
        frame.Freeze();
        return _appImage = frame;
    }

    /// <summary>The tray icon for a recording state (<paramref name="meeting"/>: a meeting is being recorded).</summary>
    public static Icon ForState(RecordingStateKind kind, bool hasError, bool meeting = false)
    {
        string key = hasError || kind == RecordingStateKind.Error ? "error"
            : kind == RecordingStateKind.Idle && meeting ? "meeting" : kind.ToString();
        if (Cache.TryGetValue(key, out var cached)) return cached;

        const int size = 32;
        using var bmp = new Bitmap(size, size);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.Clear(Color.Transparent);
            using (var bee = LoadBitmap(size)) g.DrawImage(bee, 0, 0, size, size);

            if (key == "error") DrawWarning(g, size);
            else if (kind == RecordingStateKind.Transcribing) DrawDots(g, size);
            else if (kind == RecordingStateKind.Recording || key == "meeting") DrawRecordingDot(g, size);
        }
        var icon = Icon.FromHandle(bmp.GetHicon());
        Cache[key] = icon;
        return icon;
    }

    private static Bitmap LoadBitmap(int size)
    {
        var resource = System.Windows.Application.GetResourceStream(IconUri)
                       ?? throw new FileNotFoundException("Assets/agentpanda.ico is missing from the build.");
        using var stream = resource.Stream;
        using var icon = new Icon(stream, size, size);
        return icon.ToBitmap();
    }

    private static void DrawRecordingDot(Graphics g, int size)
    {
        float d = size * 0.38f, x = size - d - 0.5f, y = size - d - 0.5f;
        using var ring = new SolidBrush(Color.FromArgb(0x12, 0x10, 0x0B));
        using var dot = new SolidBrush(Color.FromArgb(255, 80, 80));
        g.FillEllipse(ring, x - 1.5f, y - 1.5f, d + 3, d + 3);
        g.FillEllipse(dot, x, y, d, d);
    }

    private static void DrawDots(Graphics g, int size)
    {
        using var back = new SolidBrush(Color.FromArgb(230, 0x12, 0x10, 0x0B));
        using var honey = new SolidBrush(Color.FromArgb(0xFF, 0xB8, 0x00));
        g.FillRectangle(back, 0, size * 0.68f, size, size * 0.32f);
        float r = size * 0.07f, y = size * 0.84f - r;
        foreach (var cx in new[] { size * 0.3f, size * 0.5f, size * 0.7f })
            g.FillEllipse(honey, cx - r, y, 2 * r, 2 * r);
    }

    private static void DrawWarning(Graphics g, int size)
    {
        using var brush = new SolidBrush(Color.FromArgb(255, 180, 0));
        using var dark = new SolidBrush(Color.FromArgb(0x1B, 0x16, 0x0C));
        var pts = new[]
        {
            new PointF(size * 0.72f, size * 0.42f),
            new PointF(size * 1.0f, size * 0.98f),
            new PointF(size * 0.44f, size * 0.98f),
        };
        g.FillPolygon(brush, pts);
        using var font = new Font(FontFamily.GenericSansSerif, size * 0.3f, FontStyle.Bold, GraphicsUnit.Pixel);
        using var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
        g.DrawString("!", font, dark, new RectangleF(size * 0.44f, size * 0.52f, size * 0.56f, size * 0.46f), sf);
    }
}
