import Foundation

struct SubtitleCue: Identifiable, Equatable, Sendable {
    let id: Int
    let startTime: Double
    let endTime: Double
    let text: String
}

enum SubtitleParser {
    /// Parses external `.srt` or `.vtt` subtitle file contents into sorted `SubtitleCue` items.
    static func parse(content: String) -> [SubtitleCue] {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{FEFF}", with: "")

        let lines = normalized.components(separatedBy: "\n")
        var cues: [SubtitleCue] = []
        var index = 0
        var cueID = 0

        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)

            // Skip empty lines, WEBVTT header, NOTE/STYLE blocks
            if line.isEmpty || line.hasPrefix("WEBVTT") {
                index += 1
                continue
            }

            if line.hasPrefix("NOTE") || line.hasPrefix("STYLE") {
                index += 1
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                }
                continue
            }

            // Look for timestamp arrow line either on current line or next line (if current line is cue index)
            var timingLine: String?
            if line.contains("-->") {
                timingLine = line
                index += 1
            } else if index + 1 < lines.count && lines[index + 1].contains("-->") {
                timingLine = lines[index + 1].trimmingCharacters(in: .whitespaces)
                index += 2
            } else {
                index += 1
                continue
            }

            guard let validTimingLine = timingLine,
                  let (start, end) = parseTimingLine(validTimingLine) else {
                continue
            }

            var textLines: [String] = []
            while index < lines.count {
                let rawTextLine = lines[index]
                if rawTextLine.trimmingCharacters(in: .whitespaces).isEmpty {
                    break
                }
                let cleaned = cleanSubtitleTags(rawTextLine)
                if !cleaned.isEmpty {
                    textLines.append(cleaned)
                }
                index += 1
            }

            if !textLines.isEmpty {
                cueID += 1
                cues.append(
                    SubtitleCue(
                        id: cueID,
                        startTime: start,
                        endTime: end,
                        text: textLines.joined(separator: "\n")
                    )
                )
            }
        }

        return cues.sorted { $0.startTime < $1.startTime }
    }

    static func load(from url: URL) throws -> [SubtitleCue] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data = try Data(contentsOf: url)
        let decoded = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return parse(content: decoded)
    }

    static func activeCueText(in cues: [SubtitleCue], at playbackTime: Double, delayOffset: Double) -> String? {
        guard !cues.isEmpty else { return nil }
        // Positive delayOffset delays subtitle appearance, so we subtract delayOffset from playbackTime.
        let effectiveTime = playbackTime - delayOffset

        // Binary search for candidate cue
        var low = 0
        var high = cues.count - 1
        var matchIndex: Int?

        while low <= high {
            let mid = (low + high) / 2
            let cue = cues[mid]
            if effectiveTime < cue.startTime {
                high = mid - 1
            } else if effectiveTime > cue.endTime {
                low = mid + 1
            } else {
                matchIndex = mid
                break
            }
        }

        guard let found = matchIndex else { return nil }

        // Collect overlapping cues if dual lines share overlapping intervals
        var activeTexts: [String] = []
        var scan = found
        while scan > 0 && cues[scan - 1].endTime >= effectiveTime {
            scan -= 1
        }
        while scan < cues.count && cues[scan].startTime <= effectiveTime {
            if effectiveTime >= cues[scan].startTime && effectiveTime <= cues[scan].endTime {
                activeTexts.append(cues[scan].text)
            }
            scan += 1
        }

        return activeTexts.isEmpty ? nil : activeTexts.joined(separator: "\n")
    }

    private static func parseTimingLine(_ line: String) -> (Double, Double)? {
        let components = line.components(separatedBy: "-->")
        guard components.count == 2 else { return nil }

        let startToken = components[0].trimmingCharacters(in: .whitespaces)
        // Strip optional VTT positioning attributes after end timestamp (e.g. "00:01:05.000 line:90%")
        let endRaw = components[1].trimmingCharacters(in: .whitespaces)
        let endToken = endRaw.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? endRaw

        guard let start = parseTimestamp(startToken),
              let end = parseTimestamp(endToken),
              end >= start else {
            return nil
        }
        return (start, end)
    }

    private static func parseTimestamp(_ token: String) -> Double? {
        let normalized = token.replacingOccurrences(of: ",", with: ".")
        let segments = normalized.split(separator: ":")
        switch segments.count {
        case 3:
            guard let hours = Double(segments[0]),
                  let minutes = Double(segments[1]),
                  let seconds = Double(segments[2]) else { return nil }
            return hours * 3600.0 + minutes * 60.0 + seconds
        case 2:
            guard let minutes = Double(segments[0]),
                  let seconds = Double(segments[1]) else { return nil }
            return minutes * 60.0 + seconds
        default:
            return nil
        }
    }

    private static func cleanSubtitleTags(_ raw: String) -> String {
        // Strip standard HTML/VTT tags (<i/>, <b>, <c.yellow>, etc.) and ASS override tags ({\an8})
        let withoutHTML = raw.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )
        let withoutASS = withoutHTML.replacingOccurrences(
            of: "\\{\\\\[^}]+\\}",
            with: "",
            options: .regularExpression
        )
        return withoutASS.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
