import Foundation

/// Removes echo from a meeting's "Me" stream. When the call plays through the speakers, the mic
/// hears the other side too, so their words show up twice: once from system audio (the "Them"
/// stream) and once from the mic, labelled as the user. A "Me" line that mostly repeats what the
/// other side said at the same moment is that echo.
///
/// Pure and unit-tested (`EchoFilterTests`). Without a "Them" stream (system audio off or
/// unsupported) nothing is ever an echo, so the mic remains the only record of the other side.
enum EchoFilter {
    /// How far apart in time a mic line and the other side's lines may be and still be compared.
    /// Deepgram cuts each stream into lines independently, and the mic hears the speaker late.
    static let windowMs = 3_000
    /// Share of the mic line's words that must appear in the other side's lines.
    static let threshold = 0.6
    /// Shorter mic lines ("okay", "yes please") count as echo only when they match exactly: the
    /// user may well say the same short word.
    static let minimumWords = 3

    /// Lowercased words, letters and digits only ("Don't" → "dont").
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" })
            .map { $0.filter { $0.isLetter || $0.isNumber } }
            .filter { !$0.isEmpty }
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
        return Double(matched) / Double(mine.count) >= threshold
    }
}
