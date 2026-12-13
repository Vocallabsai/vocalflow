using System.Globalization;
using System.Text;

namespace VocalFlow.Core;

/// <summary>
/// Removes echo from a meeting's "Me" stream (port of the Mac's EchoFilter.swift). When the call plays
/// through the speakers, the mic hears the other side too, so their words show up twice: once from system
/// audio ("Them") and once from the mic, labelled as the user. A "Me" line that mostly repeats what the
/// other side said at the same moment is that echo. Without a "Them" stream nothing is ever an echo, so the
/// mic stays the only record of the other side.
/// </summary>
public static class EchoFilter
{
    /// <summary>How far apart in time a mic line and the other side's lines may be and still be compared.</summary>
    public const int WindowMs = 3_000;
    /// <summary>Share of the mic line's words that must appear in the other side's lines.</summary>
    public const double Threshold = 0.6;
    /// <summary>Shorter mic lines count as echo only when they match exactly: the user may say the same short word.</summary>
    public const int MinimumWords = 3;

    /// <summary>Lowercased words, letters and digits only ("Don't" → "dont"). Keeps combining marks (Devanagari matras).</summary>
    public static IReadOnlyList<string> Words(string text)
    {
        var words = new List<string>();
        var current = new StringBuilder();
        void Close()
        {
            if (current.Length > 0) words.Add(current.ToString());
            current.Clear();
        }
        foreach (var c in text.ToLowerInvariant())
        {
            var category = char.GetUnicodeCategory(c);
            if (char.IsLetterOrDigit(c) || category is UnicodeCategory.NonSpacingMark
                    or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark)
                current.Append(c);
            else if (c is '\'' or '’')
                continue; // inside a word: "don't" → "dont"
            else
                Close();
        }
        Close();
        return words;
    }

    /// <summary>Whether <paramref name="line"/> (a "Me" line) repeats what the other side said around the same time.</summary>
    public static bool IsEcho(TranscriptSegment line, IEnumerable<TranscriptSegment> otherSide)
    {
        if (line.Speaker != Speaker.Me) return false;
        var nearby = otherSide.Where(s => s.Speaker == Speaker.Them
                                          && s.StartMs <= line.EndMs + WindowMs
                                          && s.EndMs >= line.StartMs - WindowMs).ToList();
        if (nearby.Count == 0) return false;

        var mine = Words(line.Text);
        if (mine.Count == 0) return false;
        if (mine.Count < MinimumWords)
            return nearby.Any(s => Words(s.Text).SequenceEqual(mine)); // short line: exact repeat only

        // Count-based: each of their words can match one of mine.
        var theirs = new Dictionary<string, int>();
        foreach (var word in nearby.SelectMany(s => Words(s.Text)))
            theirs[word] = theirs.GetValueOrDefault(word) + 1;
        var matched = 0;
        foreach (var word in mine)
        {
            if (theirs.GetValueOrDefault(word) <= 0) continue;
            theirs[word]--;
            matched++;
        }
        return (double)matched / mine.Count >= Threshold;
    }
}
