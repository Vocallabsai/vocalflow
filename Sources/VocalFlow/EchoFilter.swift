import Foundation

/// Removes echo from a meeting's "Me" stream. When the call plays through the speakers, the mic
/// hears the other side too, so their words show up twice: once from system audio (the "Them"
/// stream) and once from the mic, labelled as the user. A "Me" line that mostly repeats what the
/// other side said at the same moment is that echo.
///
/// Their words can also land inside one of the user's own lines, when both talk in one breath:
/// `trimmed` takes those runs out and keeps the rest (a real call, 2026-12-19: "क्या? Exam हो गया
/// तेरा? एक ही exam हुआ अभी." held the other side's "हो गया तेरा?").
///
/// Pure and unit-tested (`EchoFilterTests`). Without a "Them" stream (system audio off or
/// unsupported) nothing is ever an echo, so the mic remains the only record of the other side.
/// The Windows port has `isEcho` without the containment rule and without `trimmed`.
enum EchoFilter {
    /// How far apart in time a mic line and the other side's lines may be and still be compared.
    /// Deepgram cuts each stream into lines independently, and the mic hears the speaker late.
    static let windowMs = 3_000
    /// Share of the mic line's words that must appear in the other side's lines.
    static let threshold = 0.6
    /// Shorter mic lines ("okay", "yes please") count as echo only when they match exactly: the
    /// user may well say the same short word.
    static let minimumWords = 3
    /// A mic line lying within one of their lines in time is their voice at a lower share of shared
    /// words: Deepgram often hears the same audio differently on the two streams.
    static let containedThreshold = 0.4
    /// Shared runs this long (or a whole two-word line of theirs) are cut out of a mic line.
    static let minimumRun = 3
    /// How far a shared run's place in the mic line may sit from their line, in time.
    static let runSlackMs = 1_500

    /// Lowercased words, letters and digits only ("Don't" → "dont").
    static func words(_ text: String) -> [String] {
        tokens(text).map(\.word)
    }

    /// The words of `text` with where each sits in it, for cutting some out.
    static func tokens(_ text: String) -> [(range: Range<String.Index>, word: String)] {
        func inWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "’" }
        var result: [(range: Range<String.Index>, word: String)] = []
        var start: String.Index?
        var index = text.startIndex
        func close(_ end: String.Index) {
            guard let from = start else { return }
            let word = String(text[from..<end]).lowercased().filter { $0.isLetter || $0.isNumber }
            if !word.isEmpty { result.append((from..<end, word)) }
            start = nil
        }
        while index < text.endIndex {
            if inWord(text[index]) {
                if start == nil { start = index }
            } else {
                close(index)
            }
            index = text.index(after: index)
        }
        close(text.endIndex)
        return result
    }

    /// Whether `line` (a "Me" line) repeats what the other side said around the same time.
    static func isEcho(_ line: TranscriptSegment, otherSide: [TranscriptSegment]) -> Bool {
        guard line.speaker == .me else { return false }
        let nearby = otherSide.filter {
            $0.speaker == .them
                && $0.startMs <= line.endMs + windowMs
                && $0.endMs >= line.startMs - windowMs
        }
        guard !nearby.isEmpty else { return false }

        let mine = words(line.text)
        guard !mine.isEmpty else { return false }
        if mine.count < minimumWords {
            // Short line: only an exact repeat of one of their lines is an echo.
            return nearby.contains { words($0.text) == mine }
        }

        // Count-based: each of their words can match one of mine.
        var theirs: [String: Int] = [:]
        for segment in nearby {
            for word in words(segment.text) { theirs[word, default: 0] += 1 }
        }
        var matched = 0
        for word in mine where (theirs[word] ?? 0) > 0 {
            theirs[word]! -= 1
            matched += 1
        }
        let share = Double(matched) / Double(mine.count)
        if share >= threshold { return true }
        let inside = nearby.contains { line.startMs >= $0.startMs - 500 && line.endMs <= $0.endMs + 500 }
        return inside && share >= containedThreshold
    }

    /// `line` (a "Me" line) without the runs of words it shares with what the other side said at
    /// that moment. nil when there's nothing to cut; "" when nothing of the user's is left.
    static func trimmed(_ line: TranscriptSegment, otherSide: [TranscriptSegment]) -> String? {
        guard line.speaker == .me else { return nil }
        let pieces = tokens(line.text)
        guard pieces.count >= 2 else { return nil }
        let mine = pieces.map(\.word)
        let duration = Double(max(1, line.endMs - line.startMs))
        func at(_ index: Int) -> Double { Double(line.startMs) + Double(index) / Double(mine.count) * duration }

        var cut = Set<Int>()
        for segment in otherSide where segment.speaker == .them
            && segment.startMs <= line.endMs + windowMs && segment.endMs >= line.startMs - windowMs {
            let theirs = words(segment.text)
            guard theirs.count >= 2 else { continue }
            for i in mine.indices {
                for j in theirs.indices {
                    var length = 0
                    while i + length < mine.count, j + length < theirs.count, mine[i + length] == theirs[j + length] {
                        length += 1
                    }
                    guard length >= minimumRun || (length >= 2 && length == theirs.count) else { continue }
                    // Where those words fall in the mic line must be when they said them.
                    guard at(i) <= Double(segment.endMs + runSlackMs),
                          at(i + length) >= Double(segment.startMs - runSlackMs) else { continue }
                    cut.formUnion(i..<(i + length))
                }
            }
        }
        guard !cut.isEmpty else { return nil }
        guard cut.count < pieces.count else { return "" }

        // Each kept word with what follows it up to the next word (punctuation, spaces).
        var text = String(line.text[line.text.startIndex..<pieces[0].range.lowerBound])
        for (index, piece) in pieces.enumerated() where !cut.contains(index) {
            let end = index + 1 < pieces.count ? pieces[index + 1].range.lowerBound : line.text.endIndex
            text += line.text[piece.range.lowerBound..<end]
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
