import SwiftUI

/// The block-level Markdown subset the note enhancer produces: headings, bullets,
/// task items, numbered items and paragraphs. Inline styling (bold, italics,
/// links, code) is handled by `AttributedString(markdown:)` per line.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case bullet(indent: Int, text: String)
    case task(indent: Int, done: Bool, text: String)
    case numbered(indent: Int, number: String, text: String)
    case paragraph(String)
    case spacer

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        for rawLine in markdown.components(separatedBy: "\n") {
            let leading = rawLine.prefix(while: { $0 == " " || $0 == "\t" })
            let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.isEmpty {
                if let last = blocks.last, last != .spacer { blocks.append(.spacer) }
                continue
            }
            if line.hasPrefix("#") {
                let hashes = line.prefix(while: { $0 == "#" }).count
                let text = line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                if hashes <= 6, !text.isEmpty {
                    blocks.append(.heading(level: hashes, text: text))
                    continue
                }
            }
            if let rest = Self.dropPrefix(line, ["- [ ] ", "* [ ] "]) {
                blocks.append(.task(indent: indent, done: false, text: rest)); continue
            }
            if let rest = Self.dropPrefix(line, ["- [x] ", "- [X] ", "* [x] ", "* [X] "]) {
                blocks.append(.task(indent: indent, done: true, text: rest)); continue
            }
            if let rest = Self.dropPrefix(line, ["- ", "* ", "• "]) {
                blocks.append(.bullet(indent: indent, text: rest)); continue
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line[line.index(after: dot)...].hasPrefix(" ") {
                let number = String(line[..<dot])
                let text = line[line.index(after: dot)...].trimmingCharacters(in: .whitespaces)
                blocks.append(.numbered(indent: indent, number: number, text: text)); continue
            }
            blocks.append(.paragraph(line))
        }
        while blocks.last == .spacer { blocks.removeLast() }
        while blocks.first == .spacer { blocks.removeFirst() }
        return blocks
    }

    private static func dropPrefix(_ line: String, _ prefixes: [String]) -> String? {
        for prefix in prefixes where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        return nil
    }
}

struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(MarkdownBlock.parse(markdown).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(.system(size: level <= 1 ? 22 : level == 2 ? 18 : 15, weight: .semibold))
                .foregroundStyle(Color.vlTextPrimary)
                .padding(.top, 10)
        case .bullet(let indent, let text):
            row(indent: indent, marker: Text("•").foregroundStyle(Color.vlAccentHover), text: text)
        case .task(let indent, let done, let text):
            row(indent: indent,
                marker: Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? Color.vlSuccess : Color.vlTextSecondary),
                text: text)
        case .numbered(let indent, let number, let text):
            row(indent: indent, marker: Text("\(number).").foregroundStyle(Color.vlTextSecondary), text: text)
        case .paragraph(let text):
            Text(Self.inline(text))
                .font(.system(size: 14))
                .foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        case .spacer:
            Color.clear.frame(height: 4)
        }
    }

    private func row<Marker: View>(indent: Int, marker: Marker, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker.font(.system(size: 13)).frame(minWidth: 12, alignment: .center)
            Text(Self.inline(text))
                .font(.system(size: 14))
                .foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, CGFloat(indent) * 18)
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
