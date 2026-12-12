using System.Diagnostics;
using System.Windows;
using System.Windows.Documents;
using System.Windows.Media;
using VocalFlow.Core;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using FontFamily = System.Windows.Media.FontFamily;

namespace VocalFlow.UI;

/// <summary>
/// Renders the AI notes' Markdown subset (headings, bullets, tasks, numbered items, paragraphs; bold,
/// italics, code, links) and the transcript into selectable FlowDocuments for a read-only RichTextBox.
/// Parsing is the pure <see cref="MarkdownBlock"/> / <see cref="MarkdownInline"/> (port of the macOS MarkdownView).
/// </summary>
public static class MarkdownRenderer
{
    private static Brush Res(string key) => (Brush)Application.Current.FindResource(key);

    private static FlowDocument NewDocument() => new()
    {
        PagePadding = new Thickness(0),
        FontFamily = (FontFamily)Application.Current.FindResource("AppFont"),
        FontSize = 14,
        Foreground = Res("TextPrimaryBrush"),
        Background = Brushes.Transparent,
        LineHeight = 21,
    };

    public static FlowDocument Notes(string markdown)
    {
        var doc = NewDocument();
        foreach (var block in MarkdownBlock.Parse(markdown))
        {
            var p = new Paragraph { Margin = new Thickness(0, 2, 0, 2) };
            switch (block.Kind)
            {
                case MarkdownBlockKind.Heading:
                    p.FontSize = block.Level <= 1 ? 22 : block.Level == 2 ? 18 : 15.5;
                    p.FontWeight = FontWeights.SemiBold;
                    p.Margin = new Thickness(0, 12, 0, 4);
                    AddInlines(p, block.Text);
                    break;
                case MarkdownBlockKind.Bullet:
                    Hanging(p, block.Indent, "•", Res("AccentHoverBrush"));
                    AddInlines(p, block.Text);
                    break;
                case MarkdownBlockKind.Task:
                    Hanging(p, block.Indent, block.Done ? "☑" : "☐", Res(block.Done ? "SuccessBrush" : "TextSecondaryBrush"));
                    AddInlines(p, block.Text);
                    break;
                case MarkdownBlockKind.Numbered:
                    Hanging(p, block.Indent, block.Number + ".", Res("TextSecondaryBrush"));
                    AddInlines(p, block.Text);
                    break;
                case MarkdownBlockKind.Paragraph:
                    AddInlines(p, block.Text);
                    break;
                case MarkdownBlockKind.Spacer:
                    p.FontSize = 4;
                    p.LineHeight = 4;
                    break;
            }
            doc.Blocks.Add(p);
        }
        return doc;
    }

    /// <summary>The transcript as turns: "Speaker 2  [01:05]" then what they said.</summary>
    public static FlowDocument Transcript(IEnumerable<NoteEnhancer.Turn> turns)
    {
        var doc = NewDocument();
        foreach (var turn in turns)
        {
            var p = new Paragraph { Margin = new Thickness(0, 0, 0, 12) };
            p.Inlines.Add(new Run(turn.Label)
            {
                FontWeight = FontWeights.SemiBold,
                Foreground = Res(turn.Speaker == Speaker.Me ? "AccentBrush" : "TextPrimaryBrush"),
            });
            p.Inlines.Add(new Run("   " + NoteEnhancer.Timestamp(turn.StartMs))
            {
                FontSize = 11.5,
                Foreground = Res("TextSecondaryBrush"),
            });
            p.Inlines.Add(new LineBreak());
            p.Inlines.Add(new Run(turn.Text));
            doc.Blocks.Add(p);
        }
        return doc;
    }

    private static void Hanging(Paragraph p, int indent, string marker, Brush markerBrush)
    {
        p.Margin = new Thickness(20 + indent * 18, 1, 0, 1);
        p.TextIndent = -16;
        p.Inlines.Add(new Run(marker + " ") { Foreground = markerBrush });
    }

    private static void AddInlines(Paragraph p, string text)
    {
        foreach (var run in MarkdownInline.Parse(text))
        {
            Inline inline;
            if (run.Style.HasFlag(InlineStyle.Link) && Uri.TryCreate(run.Url, UriKind.Absolute, out var uri) &&
                (uri.Scheme == Uri.UriSchemeHttps || uri.Scheme == Uri.UriSchemeHttp))
            {
                var link = new Hyperlink(new Run(run.Text)) { NavigateUri = uri, Foreground = Res("AccentHoverBrush") };
                link.RequestNavigate += (_, e) =>
                {
                    try { Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true }); } catch { }
                    e.Handled = true;
                };
                inline = link;
            }
            else
            {
                inline = new Run(run.Text);
            }
            if (run.Style.HasFlag(InlineStyle.Bold)) inline.FontWeight = FontWeights.SemiBold;
            if (run.Style.HasFlag(InlineStyle.Italic)) inline.FontStyle = FontStyles.Italic;
            if (run.Style.HasFlag(InlineStyle.Code))
            {
                inline.FontFamily = new FontFamily("Consolas");
                inline.Background = Res("ControlBgBrush");
            }
            p.Inlines.Add(inline);
        }
    }
}
