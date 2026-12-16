import Foundation

/// Puts real names on the other side of a Google Meet call.
///
/// Two independent signals, neither enough alone:
/// - **Voices** — Deepgram's diarization on the system-audio stream groups lines by voice
///   ("Speaker 1", "Speaker 2"), but doesn't know names.
/// - **Meet** — the Zibi browser extension reports when Meet shows each participant speaking
///   (and, if captions are on, Meet's caption text with the speaker's name), but that indicator
///   flickers, lags the audio, and lights up for "mm-hm"s while someone else talks.
///
/// So a voice gets the name Meet showed most while that voice was talking, over the whole meeting:
/// one wrong moment doesn't rename a line. Meet's lag is measured instead of assumed. A line keeps
/// "Speaker N" when the evidence is thin. Pure (no clock, no I/O), so it's tested in isolation.
enum SpeakerNamer {
    /// One transcript line from the system-audio stream. Times are seconds since 1970.
    struct Line: Equatable {
        let id: UUID
        /// Deepgram's speaker for the line, unique for the meeting (it restarts per connection, so
        /// callers include the connection, e.g. "1:0"). nil when Deepgram gave none.
        let voice: String?
        let start: TimeInterval
        let end: TimeInterval
        let text: String
    }

    /// Meet showed `name` speaking from `start` to `end`.
    struct Span: Equatable {
        let name: String
        let start: TimeInterval
        let end: TimeInterval
    }

    /// A line of Meet's own captions, attributed by Meet.
    struct Caption: Equatable {
        let name: String
        let text: String
        let start: TimeInterval
        let end: TimeInterval
    }

    /// How far Meet's indicator may run behind (or ahead of) the audio; searched in 0.1 s steps.
    static let lagRange: ClosedRange<Double> = -1.5...1.5
    /// A voice needs about this many seconds of matching evidence before it's named.
    static let minimumVoiceEvidence = 1.0
    /// …and its best name must have at least this share of its evidence.
    static let minimumVoiceShare = 0.55

    /// Names for the lines it can name, by line id. Lines left out keep their "Speaker N" label.
    /// `remoteNames`: everyone Meet listed on the other side during the recording (not the user).
    static func names(for lines: [Line], spans: [Span], captions: [Caption],
                      remoteNames: [String]) -> [UUID: String] {
        guard !lines.isEmpty else { return [:] }
        // A one-to-one call: whoever is on the other side said every line from there.
        let others = Set(remoteNames.map(clean).filter { !$0.isEmpty })
        if others.count == 1, let only = others.first {
            return Dictionary(uniqueKeysWithValues: lines.map { ($0.id, only) })
        }

        let lag = estimateLag(lines: lines, spans: spans)
        let shifted = spans.map { Span(name: clean($0.name), start: $0.start - lag, end: $0.end - lag) }
            .filter { !$0.name.isEmpty }
        let evidence = lines.map { lineEvidence($0, spans: shifted, captions: captions) }

        // Add up each voice's evidence over the whole meeting.
        var byVoice: [String: [String: Double]] = [:]
        for (line, scores) in zip(lines, evidence) {
            guard let voice = line.voice else { continue }
            let weight = max(0.5, line.end - line.start)
            for (name, score) in scores { byVoice[voice, default: [:]][name, default: 0] += score * weight }
        }
        var voiceNames: [String: String] = [:]
        for (voice, scores) in byVoice {
            guard let best = top(scores) else { continue }
            let total = scores.values.reduce(0, +)
            if best.score >= minimumVoiceEvidence && best.score / total >= minimumVoiceShare {
                voiceNames[voice] = best.name
            }
        }

        var result: [UUID: String] = [:]
        for (line, scores) in zip(lines, evidence) {
            let own = top(scores)
            let total = scores.values.reduce(0, +)
            let ownIsClear = own.map { $0.score >= 0.8 && $0.score / total >= 0.8 } ?? false
            if let voice = line.voice, let name = voiceNames[voice] {
                // Trust the voice, unless this line plainly belongs to someone else and nothing
                // points at the voice's name (Deepgram put two people in one voice).
                if let own, ownIsClear, own.name != name, (scores[name] ?? 0) < 0.05,
                   line.end - line.start >= 1.5 {
                    result[line.id] = own.name
                } else {
                    result[line.id] = name
                }
            } else if let own, own.score >= 0.5, own.score / total >= 0.7 {
                result[line.id] = own.name
            }
        }
        return result
    }

    // MARK: - Evidence

    /// Name → how strongly this line points at them: the share of the line Meet showed them
    /// speaking (0…1), plus up to 1.5 when a caption from them repeats the line's words.
    static func lineEvidence(_ line: Line, spans: [Span], captions: [Caption]) -> [String: Double] {
        var scores: [String: Double] = [:]
        let duration = max(0.3, line.end - line.start)
        for span in spans {
            let shared = overlap(line.start, line.end, span.start, span.end)
            if shared > 0 { scores[span.name, default: 0] += shared / duration }
        }
        for (name, score) in scores { scores[name] = min(1, score) }

        let words = Set(normalizedWords(line.text))
        if !words.isEmpty {
            for caption in captions where caption.end >= line.start - 2 && caption.start <= line.end + 4 {
                let name = clean(caption.name)
                guard !name.isEmpty else { continue }
                let heard = Set(normalizedWords(caption.text))
                let ratio = Double(words.intersection(heard).count) / Double(words.count)
                if ratio >= 0.4 { scores[name] = max(scores[name] ?? 0, 0) + 1.5 * ratio }
            }
        }
        return scores
    }

    /// The shift (seconds) that best lines Meet's indicator up with the audio: positive when the
    /// indicator runs late. 0 without enough overlap to tell.
    static func estimateLag(lines: [Line], spans: [Span]) -> Double {
        guard !spans.isEmpty else { return 0 }
        var bestLag = 0.0
        var bestScore = score(lag: 0, lines: lines, spans: spans)
        for step in Int(lagRange.lowerBound * 10)...Int(lagRange.upperBound * 10) where step != 0 {
            let lag = Double(step) / 10
            let s = score(lag: lag, lines: lines, spans: spans)
            // Prefer the smaller shift unless a bigger one clearly fits better.
            if s > bestScore * 1.05 || (s >= bestScore && abs(lag) < abs(bestLag)) {
                bestScore = s
                bestLag = lag
            }
        }
        return bestScore > 0 ? bestLag : 0
    }

    /// How well the indicator fits the voices at this lag: for each voice, the seconds of its
    /// lines covered by the single participant who covers most of them. Summed over voices, so a
    /// shift that makes each voice line up with one person scores best.
    private static func score(lag: Double, lines: [Line], spans: [Span]) -> Double {
        var byVoice: [String: [String: Double]] = [:]
        for line in lines {
            let voice = line.voice ?? "line:\(line.id)"
            for span in spans {
                let shared = overlap(line.start, line.end, span.start - lag, span.end - lag)
                if shared > 0 { byVoice[voice, default: [:]][span.name, default: 0] += shared }
            }
        }
        return byVoice.values.reduce(0) { $0 + ($1.values.max() ?? 0) }
    }

    // MARK: - Helpers

    private static func top(_ scores: [String: Double]) -> (name: String, score: Double)? {
        // Ties go to the alphabetically first name, so results don't depend on hash order.
        scores.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }
            .map { ($0.key, $0.value) }
    }

    private static func overlap(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Double {
        max(0, min(a1, b1) - max(a0, b0))
    }

    /// "Riya Sharma (You)," → "Riya Sharma".
    /// Which of Meet's names is the user, when the extension couldn't say: in two real calls
    /// (2026-12-16) Meet's page had no "(You)" or self marker, the user counted as someone else,
    /// and the other side's lines went to the user's name. In order:
    /// 1. the Settings → Profile name, when Meet lists it (any case: "SNEHA MISHRA");
    /// 2. the name whose speaking indicator covers the user's own mic lines (`mine`): at least three
    ///    of them and a third of them, and a share of them at least 0.2 above its share of the other
    ///    side's lines (`theirs`; an indicator that also flickers at echo still counts). The
    ///    clearest such name wins; ties give nil.
    static func userName(listed: [String], profileName: String, spans: [Span],
                         mine: [ClosedRange<TimeInterval>], theirs: [ClosedRange<TimeInterval>],
                         slack: TimeInterval = 1) -> String? {
        let profile = clean(profileName)
        if !profile.isEmpty, let match = listed.first(where: { clean($0).caseInsensitiveCompare(profile) == .orderedSame }) {
            return match
        }
        func hits(_ name: String, _ lines: [ClosedRange<TimeInterval>]) -> Int {
            let own = spans.filter { $0.name == name }
            var count = 0
            for line in lines {
                let low: TimeInterval = line.lowerBound - slack
                let high: TimeInterval = line.upperBound + slack
                if own.contains(where: { $0.start <= high && $0.end >= low }) { count += 1 }
            }
            return count
        }
        struct Score { let name: String; let hits: Int; let lead: Double }
        var scores: [Score] = []
        for name in Set(spans.map(\.name)) where !name.isEmpty {
            let own = hits(name, mine)
            let share = Double(own) / Double(max(1, mine.count))
            let otherShare = Double(hits(name, theirs)) / Double(max(1, theirs.count))
            let score = Score(name: name, hits: own, lead: share - otherShare)
            if score.hits >= 3, Double(score.hits) >= Double(mine.count) / 3, score.lead >= 0.2 { scores.append(score) }
        }
        guard let best = scores.max(by: { $0.lead < $1.lead }),
              scores.filter({ $0.lead == best.lead }).count == 1 else { return nil }
        return best.name
    }

    static func clean(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: #"\s*\((you|You|YOU)\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        return undoubled(cleaned)
    }

    /// Meet's name element holds the name twice, so extension 0.1.0 sent "Riya SharmaRiya Sharma"
    /// (seen in a real call, 2026-12-16). Keeps one copy: of a name written twice back to back, or
    /// twice with a space when it has more than one word ("Ali Ali" stays).
    static func undoubled(_ name: String) -> String {
        let characters = Array(name)
        if characters.count >= 4, characters.count % 2 == 0,
           characters[..<(characters.count / 2)] == characters[(characters.count / 2)...] {
            return String(characters[..<(characters.count / 2)])
        }
        let words = name.split(separator: " ", omittingEmptySubsequences: false)
        if words.count >= 4, words.count % 2 == 0, words[..<(words.count / 2)] == words[(words.count / 2)...] {
            return words[..<(words.count / 2)].joined(separator: " ")
        }
        return name
    }

    /// Lowercased words without accents or punctuation, for comparing a line with a caption.
    static func normalizedWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }
}
