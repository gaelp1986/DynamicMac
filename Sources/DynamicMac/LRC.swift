import Foundation

struct LyricLine: Equatable {
    /// Seconds from the start of the song.
    let time: TimeInterval
    /// Empty for an instrumental gap.
    let text: String
}

/// Synced lyrics in the LRC format: "[01:23.45]Words", possibly with several timestamps on a line,
/// "[offset:+250]" tags and word timings like "<01:23.80>". Anything else is skipped rather than trusted.
enum LRC {
    /// Far more than any real song, so a hostile or broken file can't make the island do much work.
    static let maxLines = 2000
    static let maxCharacters = 200

    static func parse(_ source: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        var offset: TimeInterval = 0
        for raw in source.split(whereSeparator: \.isNewline) {
            var rest = raw.drop { $0 == " " || $0 == "\t" }
            var times: [TimeInterval] = []
            // Leading tags: timestamps, or metadata such as [ar:...] and [offset:...].
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = timestamp(tag) {
                    times.append(time)
                } else if tag.lowercased().hasPrefix("offset:"), let ms = milliseconds(tag.dropFirst(7)) {
                    offset = ms / 1000
                }
                rest = rest[rest.index(after: close)...]
            }
            guard !times.isEmpty else { continue }
            let text = clean(rest)
            for time in times where lines.count < maxLines { lines.append(LyricLine(time: time, text: text)) }
            if lines.count >= maxLines { break }
        }
        // A positive offset shows the words earlier. The sort keeps file order for lines with the same time.
        return lines.enumerated()
            .map { (index: $0.offset, line: LyricLine(time: max(0, $0.element.time - offset), text: $0.element.text)) }
            .sorted { ($0.line.time, $0.index) < ($1.line.time, $1.index) }
            .map(\.line)
    }

    /// "mm:ss", "mm:ss.xx", "mm:ss:xx" or "h:mm:ss.xx". Digits only, so "nan", "-1" or "1e9" never get through.
    static func timestamp(_ tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        var hours = 0.0, minutesPart = parts[0], secondsPart = parts[1], fraction: Substring = ""
        if parts.count == 3 {
            if parts[2].contains(".") {
                guard let h = whole(parts[0]) else { return nil }
                hours = h
                minutesPart = parts[1]
                secondsPart = parts[2]
            } else {
                fraction = parts[2] // mm:ss:xx, a common variant of mm:ss.xx
            }
        }
        if fraction.isEmpty, let dot = secondsPart.firstIndex(of: ".") {
            fraction = secondsPart[secondsPart.index(after: dot)...]
            secondsPart = secondsPart[..<dot]
        }
        guard let minutes = whole(minutesPart), let seconds = whole(secondsPart), seconds < 60,
              fraction.count <= 3, fraction.allSatisfy(\.isASCIIDigit) else { return nil }
        let fractional = (Double(String(fraction)) ?? 0) / pow(10, Double(fraction.count))
        let time = hours * 3600 + minutes * 60 + seconds + fractional
        return time <= 36_000 ? time : nil
    }

    private static func whole<S: StringProtocol>(_ s: S) -> Double? {
        guard (1...3).contains(s.count), s.allSatisfy(\.isASCIIDigit) else { return nil }
        return Double(String(s))
    }

    private static func milliseconds<S: StringProtocol>(_ s: S) -> Double? {
        var digits = Substring(s.trimmingCharacters(in: .whitespaces))
        let negative = digits.first == "-"
        if digits.first == "-" || digits.first == "+" { digits = digits.dropFirst() }
        guard (1...6).contains(digits.count), digits.allSatisfy(\.isASCIIDigit), let value = Double(String(digits)) else { return nil }
        return negative ? -value : value
    }

    /// Drops word timings and control characters, and caps the length.
    private static func clean(_ text: Substring) -> String {
        var out = ""
        var inWordTime = false
        for c in text {
            if c == "<" { inWordTime = true; continue }
            if inWordTime { if c == ">" { inWordTime = false }; continue }
            guard !c.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { continue }
            out.append(c)
            if out.count >= maxCharacters { break }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Which line is showing at `position`, and how long until the next one if the song is playing.
    /// The service sets one timer for that wait instead of ticking.
    static func plan(_ lines: [LyricLine], at position: TimeInterval, playing: Bool) -> (index: Int?, wait: TimeInterval?) {
        // The last line that has started: binary search, since songs can be long.
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= position { low = mid + 1 } else { high = mid }
        }
        let index = low > 0 ? low - 1 : nil
        guard playing, low < lines.count else { return (index, nil) }
        // A floor, so rounding can never make the timer fire in a tight loop.
        return (index, max(0.05, lines[low].time - position))
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
