using System.Text.RegularExpressions;

namespace VocalFlow.Core;

public enum MarkdownBlockKind { Heading, Bullet, Task, Numbered, Paragraph, Spacer }

/// <summary>
/// One block of the Markdown subset the note enhancer produces: headings, bullets, task items,
/// numbered items and paragraphs. Port of the macOS MarkdownBlock. <see cref="Level"/> is the heading
/// level; <see cref="Indent"/> the list nesting (two spaces or one tab per level).
/// </summary>
public sealed record MarkdownBlock(MarkdownBlockKind Kind, string Text = "", int Level = 0, int Indent = 0,
                                   bool Done = false, string Number = "")
{
    public static readonly MarkdownBlock Spacer = new(MarkdownBlockKind.Spacer);

    public static List<MarkdownBlock> Parse(string markdown)
    {
        var blocks = new List<MarkdownBlock>();
        foreach (var rawLine in markdown.Replace("\r\n", "\n").Split('\n'))
        {
            var leading = rawLine.TakeWhile(c => c is ' ' or '\t').Sum(c => c == '\t' ? 2 : 1);
            var indent = leading / 2;
            var line = rawLine.Trim(' ', '\t');

            if (line.Length == 0)
            {
                if (blocks.Count > 0 && blocks[^1] != Spacer) blocks.Add(Spacer);
                continue;
            }
            if (line.StartsWith('#'))
            {
                var hashes = line.TakeWhile(c => c == '#').Count();
                var text = line[hashes..].Trim(' ', '\t');
                if (hashes <= 6 && text.Length > 0)
                {
                    blocks.Add(new MarkdownBlock(MarkdownBlockKind.Heading, text, Level: hashes));
                    continue;
                }
            }
            if (DropPrefix(line, "- [ ] ", "* [ ] ") is { } open)
            {
                blocks.Add(new MarkdownBlock(MarkdownBlockKind.Task, open, Indent: indent));
                continue;
            }
            if (DropPrefix(line, "- [x] ", "- [X] ", "* [x] ", "* [X] ") is { } done)
            {
                blocks.Add(new MarkdownBlock(MarkdownBlockKind.Task, done, Indent: indent, Done: true));
                continue;
            }
            if (DropPrefix(line, "- ", "* ", "• ") is { } bullet)
            {
                blocks.Add(new MarkdownBlock(MarkdownBlockKind.Bullet, bullet, Indent: indent));
                continue;
            }
            var dot = line.IndexOf('.');
            if (dot > 0 && line[..dot].All(char.IsDigit) && dot + 1 < line.Length && line[dot + 1] == ' ')
            {
                blocks.Add(new MarkdownBlock(MarkdownBlockKind.Numbered, line[(dot + 1)..].Trim(' ', '\t'),
                                             Indent: indent, Number: line[..dot]));
                continue;
            }
            blocks.Add(new MarkdownBlock(MarkdownBlockKind.Paragraph, line));
        }
        while (blocks.Count > 0 && blocks[^1] == Spacer) blocks.RemoveAt(blocks.Count - 1);
        while (blocks.Count > 0 && blocks[0] == Spacer) blocks.RemoveAt(0);
        return blocks;
    }

    private static string? DropPrefix(string line, params string[] prefixes)
    {
        foreach (var prefix in prefixes)
            if (line.StartsWith(prefix, StringComparison.Ordinal)) return line[prefix.Length..];
        return null;
    }
}

[Flags]
public enum InlineStyle { None = 0, Bold = 1, Italic = 2, Code = 4, Link = 8 }

/// <summary>A run of text inside a block, with its inline Markdown style (and the link target, if any).</summary>
public sealed record InlineRun(string Text, InlineStyle Style = InlineStyle.None, string? Url = null);

/// <summary>Inline Markdown (bold, italics, code, links) split into styled runs. Pure; unknown syntax stays as text.</summary>
public static class MarkdownInline
{
    private static readonly Regex Token = new(
        @"`(?<code>[^`]+)`" +
        @"|\[(?<ltext>[^\]]+)\]\((?<url>[^)\s]+)\)" +
        @"|\*\*(?<bold>.+?)\*\*|__(?<bold2>.+?)__" +
        @"|(?<![\w*])\*(?<ital>(?=\S).+?(?<=\S))\*(?![\w*])" +
        @"|(?<![\w_])_(?<ital2>(?=\S).+?(?<=\S))_(?![\w_])",
        RegexOptions.Compiled);

    public static List<InlineRun> Parse(string text, InlineStyle outer = InlineStyle.None)
    {
        var runs = new List<InlineRun>();
        var pos = 0;
        foreach (Match m in Token.Matches(text))
        {
            if (m.Index > pos) runs.Add(new InlineRun(text[pos..m.Index], outer));
            if (m.Groups["code"].Success)
                runs.Add(new InlineRun(m.Groups["code"].Value, outer | InlineStyle.Code));
            else if (m.Groups["ltext"].Success)
                runs.Add(new InlineRun(m.Groups["ltext"].Value, outer | InlineStyle.Link, m.Groups["url"].Value));
            else if (m.Groups["bold"].Success || m.Groups["bold2"].Success)
                runs.AddRange(Parse(m.Groups["bold"].Success ? m.Groups["bold"].Value : m.Groups["bold2"].Value, outer | InlineStyle.Bold));
            else
                runs.AddRange(Parse(m.Groups["ital"].Success ? m.Groups["ital"].Value : m.Groups["ital2"].Value, outer | InlineStyle.Italic));
            pos = m.Index + m.Length;
        }
        if (pos < text.Length) runs.Add(new InlineRun(text[pos..], outer));
        return runs;
    }
}
