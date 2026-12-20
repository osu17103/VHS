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

            // Skip empty lines, WEBVTT header, NOTE/STYLE/REGION blocks
            if line.isEmpty || line == "WEBVTT" || line.hasPrefix("WEBVTT ") || line.hasPrefix("WEBVTT\t") {
                index += 1
                continue
            }

            if isVTTMetadataBlockHeader(line) {
                index += 1
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                }
                continue
            }

            // Look for timestamp arrow line either on current line or next line (if current line is cue index/identifier)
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
                let trimmedLine = rawTextLine.trimmingCharacters(in: .whitespaces)
                if trimmedLine.isEmpty {
                    break
                }
                // Handle compact SRT/VTT files where cues omit a blank separator line
                if trimmedLine.contains("-->"), parseTimingLine(trimmedLine) != nil {
                    break
                }
                if index + 1 < lines.count,
                   !textLines.isEmpty,
                   lines[index + 1].contains("-->"),
                   parseTimingLine(lines[index + 1].trimmingCharacters(in: .whitespaces)) != nil,
                   Int(trimmedLine) != nil {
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
        let decoded = decodeSubtitleData(data)
        return parse(content: decoded)
    }

    private static func decodeSubtitleData(_ data: Data) -> String {
        // Explicit BOM checks first so Latin-1 / Windows-1252 files aren't misread as UTF-16
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let utf8 = String(data: data.dropFirst(3), encoding: .utf8) {
            return utf8
        }
        if data.starts(with: [0xFE, 0xFF]),
           let utf16BE = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
            return utf16BE
        }
        if data.starts(with: [0xFF, 0xFE]),
           let utf16LE = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
            return utf16LE
        }

        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let cp1252 = String(data: data, encoding: .windowsCP1252) {
            return cp1252
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }
        return String(data: data, encoding: .utf16) ?? ""
    }

    /// Formats `SubtitleCue` items as standard SubRip (`.srt`) file contents.
    static func serializeSRT(cues: [SubtitleCue]) -> String {
        let sorted = cues.sorted { $0.startTime < $1.startTime }
        var blocks: [String] = []
        blocks.reserveCapacity(sorted.count)

        for cue in sorted {
            let sanitizedLines = cue.text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !sanitizedLines.isEmpty else { continue }

            let rawStart = cue.startTime.isFinite ? cue.startTime : 0
            let rawEnd = cue.endTime.isFinite ? cue.endTime : rawStart + 0.25
            let start = max(0, rawStart)
            let end = max(start + 0.25, rawEnd)
            let sequenceIndex = blocks.count + 1
            let block = """
            \(sequenceIndex)
            \(formatSRTTimestamp(start)) --> \(formatSRTTimestamp(end))
            \(sanitizedLines.joined(separator: "\n"))
            """
            blocks.append(block)
        }

        return blocks.joined(separator: "\n\n") + (blocks.isEmpty ? "" : "\n")
    }

    private static func formatSRTTimestamp(_ seconds: Double) -> String {
        let clamped = min(max(0, seconds.isFinite ? seconds : 0), 359_999.999)
        let totalMillis = Int((clamped * 1000.0).rounded())
        let hours = totalMillis / 3_600_000
        let minutes = (totalMillis % 3_600_000) / 60_000
        let secs = (totalMillis % 60_000) / 1000
        let millis = totalMillis % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, millis)
    }

    static func activeCueText(in cues: [SubtitleCue], at playbackTime: Double, delayOffset: Double) -> String? {
        guard !cues.isEmpty, playbackTime.isFinite, delayOffset.isFinite else { return nil }
        // Positive delayOffset delays subtitle appearance, so we subtract delayOffset from playbackTime.
        let effectiveTime = playbackTime - delayOffset

        // Upper-bound binary search: find first index with cue.startTime > effectiveTime.
        var low = 0
        var high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].startTime <= effectiveTime {
                low = mid + 1
            } else {
                high = mid
            }
        }

        // All potentially active cues are at indices < low.
        // Use half-open [startTime, endTime) so adjacent cues sharing a boundary timestamp don't double-render.
        guard low > 0 else { return nil }
        var activeTexts: [String] = []
        let minScanIndex = max(0, low - 64)
        for idx in stride(from: low - 1, through: minScanIndex, by: -1) {
            let cue = cues[idx]
            if effectiveTime >= cue.startTime && effectiveTime < cue.endTime {
                activeTexts.append(cue.text)
            }
        }

        guard !activeTexts.isEmpty else { return nil }
        return activeTexts.reversed().joined(separator: "\n")
    }

    private static func isVTTMetadataBlockHeader(_ trimmedLine: String) -> Bool {
        if trimmedLine == "NOTE" || trimmedLine.hasPrefix("NOTE ") || trimmedLine.hasPrefix("NOTE\t") {
            return true
        }
        if trimmedLine == "STYLE" || trimmedLine == "REGION" {
            return true
        }
        return false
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
        let segments = normalized.split(separator: ":", omittingEmptySubsequences: false)
        switch segments.count {
        case 3:
            guard let hours = Double(segments[0]),
                  let minutes = Double(segments[1]),
                  let seconds = Double(segments[2]),
                  hours.isFinite, minutes.isFinite, seconds.isFinite,
                  hours >= 0, minutes >= 0, seconds >= 0 else { return nil }
            return hours * 3600.0 + minutes * 60.0 + seconds
        case 2:
            guard let minutes = Double(segments[0]),
                  let seconds = Double(segments[1]),
                  minutes.isFinite, seconds.isFinite,
                  minutes >= 0, seconds >= 0 else { return nil }
            return minutes * 60.0 + seconds
        default:
            return nil
        }
    }

    private static func cleanSubtitleTags(_ raw: String) -> String {
        // Strip real HTML/VTT tags (e.g. <i>, </b>, <c.yellow>, <v Speaker>, <00:01:02.000>) without eating "a < b && c > d"
        let withoutHTML = raw.replacingOccurrences(
            of: "</?[a-zA-Z][^>]*>|<[0-9]{1,2}:[0-9]{2}[^>]*>",
            with: "",
            options: .regularExpression
        )
        let withoutASS = withoutHTML.replacingOccurrences(
            of: "\\{\\\\[^}]+\\}",
            with: "",
            options: .regularExpression
        )
        // Decode named entities (with &amp; LAST to avoid double-decoding &amp;lt;) + numeric entities
        let namedDecoded = withoutASS
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&lrm;", with: "\u{200E}")
            .replacingOccurrences(of: "&rlm;", with: "\u{200F}")

        let numericDecoded = decodeNumericEntities(in: namedDecoded)
        let finalDecoded = numericDecoded.replacingOccurrences(of: "&amp;", with: "&")
        return finalDecoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeNumericEntities(in string: String) -> String {
        guard string.contains("&#"),
              let regex = try? NSRegularExpression(pattern: "&#(?:([0-9]+)|[xX]([0-9a-fA-F]+));") else {
            return string
        }
        let nsString = string as NSString
        let matches = regex.matches(in: string, range: NSRange(location: 0, length: nsString.length))
        guard !matches.isEmpty else { return string }

        var result = string
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result) else { continue }
            var scalarValue: UInt32?
            if match.range(at: 1).location != NSNotFound,
               let decRange = Range(match.range(at: 1), in: result) {
                scalarValue = UInt32(result[decRange], radix: 10)
            } else if match.range(at: 2).location != NSNotFound,
                      let hexRange = Range(match.range(at: 2), in: result) {
                scalarValue = UInt32(result[hexRange], radix: 16)
            }
            if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                result.replaceSubrange(fullRange, with: String(scalar))
            }
        }
        return result
    }
}
