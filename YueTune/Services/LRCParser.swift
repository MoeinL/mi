import Foundation

/// One timed lyric line parsed from an LRC document.
struct LyricLine: Identifiable, Equatable {
    let id: UUID
    let time: TimeInterval
    let text: String

    init(id: UUID = UUID(), time: TimeInterval, text: String) {
        self.id = id
        self.time = time
        self.text = text
    }
}

/// Parses standard LRC text into sorted, timed lyric lines.
///
/// Supported syntax:
/// - `[mm:ss]`, `[mm:ss.xx]`, `[mm:ss.xxx]`, `[mm:ss:xx]`
/// - multiple time tags on one line (`[00:10.00][01:20.00] chorus`)
/// - global `[offset:500]` (milliseconds, positive shifts lyrics earlier per common LRC convention)
enum LRCParser {
    private static let timeTagPattern = #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#
    private static let offsetPattern = #"\[offset:\s*([+-]?\d+)\]"#

    static func parse(_ raw: String) -> [LyricLine] {
        guard !raw.isEmpty else { return [] }

        var globalOffset: TimeInterval = 0
        if let offsetRegex = try? NSRegularExpression(pattern: offsetPattern, options: []),
           let match = offsetRegex.firstMatch(in: raw, options: [], range: NSRange(location: 0, length: (raw as NSString).length)),
           let range = Range(match.range(at: 1), in: raw),
           let milliseconds = Double(raw[range]) {
            globalOffset = milliseconds / 1000.0
        }

        guard let tagRegex = try? NSRegularExpression(pattern: timeTagPattern, options: []) else {
            return []
        }

        var entries: [(TimeInterval, String)] = []
        for line in raw.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = tagRegex.matches(in: line, options: [], range: fullRange)
            guard !matches.isEmpty else { continue }

            let text = tagRegex.stringByReplacingMatches(in: line, options: [], range: fullRange, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            for match in matches {
                guard let minuteRange = Range(match.range(at: 1), in: line),
                      let secondRange = Range(match.range(at: 2), in: line) else { continue }
                let minutes = Double(line[minuteRange]) ?? 0
                let seconds = Double(line[secondRange]) ?? 0
                var fraction: Double = 0
                if match.range(at: 3).location != NSNotFound, let fractionRange = Range(match.range(at: 3), in: line) {
                    let fractionText = String(line[fractionRange])
                    if let value = Double(fractionText) {
                        fraction = value / pow(10, Double(fractionText.count))
                    }
                }
                var time = minutes * 60 + seconds + fraction
                time -= globalOffset
                if time < 0 { time = 0 }
                entries.append((time, text))
            }
        }

        entries.sort { $0.0 == $1.0 ? false : $0.0 < $1.0 }
        return entries.map { entry in
            LyricLine(time: entry.0, text: entry.1.isEmpty ? "♪" : entry.1)
        }
    }

    /// Returns the index of the lyric line active at the given playback time.
    static func activeIndex(in lines: [LyricLine], at time: TimeInterval) -> Int? {
        guard !lines.isEmpty else { return nil }
        var result: Int?
        for (index, line) in lines.enumerated() {
            if line.time <= time + 0.15 {
                result = index
            } else {
                break
            }
        }
        return result
    }
}
