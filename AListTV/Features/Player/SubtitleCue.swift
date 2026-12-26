import Combine
import Foundation

struct SubtitleCue: Equatable, Sendable, Identifiable {
    let id: UUID
    let start: TimeInterval
    let end: TimeInterval
    let text: String

    init(start: TimeInterval, end: TimeInterval, text: String) {
        id = UUID()
        self.start = start
        self.end = end
        self.text = text
    }
}

enum SubtitleCueParser {
    static func parse(data: Data, fileName: String) throws -> [SubtitleCue] {
        let text = decode(data)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        switch URL(fileURLWithPath: fileName).pathExtension.lowercased() {
        case "srt": return parseSRT(text)
        case "ass", "ssa": return parseASS(text)
        default: throw SubtitleCueParserError.unsupportedFormat
        }
    }

    /// Subtitle files, Chinese ones above all, are often not UTF-8.
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        let lossy = String(decoding: data, as: UTF8.self)
        // A few damaged bytes in a UTF-8 file don't make it another encoding.
        let foreign = lossy.unicodeScalars.lazy.filter { !$0.isASCII }.count
        let broken = lossy.unicodeScalars.lazy.filter { $0 == "\u{FFFD}" }.count
        if broken * 10 < foreign { return lossy }
        let candidates: [CFStringEncodings] = [.GB_18030_2000, .big5, .shiftJIS, .EUC_KR]
        let encodings = candidates.map { CFStringConvertEncodingToNSStringEncoding(CFStringEncoding($0.rawValue)) } + [String.Encoding.windowsCP1252.rawValue]
        var converted: NSString?
        let found = NSString.stringEncoding(
            for: data,
            encodingOptions: [.suggestedEncodingsKey: encodings, .useOnlySuggestedEncodingsKey: true, .allowLossyKey: false],
            convertedString: &converted,
            usedLossyConversion: nil
        )
        return found == 0 ? lossy : (converted as String?) ?? lossy
    }

    static func activeCues(in cues: [SubtitleCue], at time: TimeInterval) -> [SubtitleCue] {
        cues.filter { $0.start <= time && time < $0.end }
    }

    private static func parseSRT(_ text: String) -> [SubtitleCue] {
        text.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = lines[timingIndex].components(separatedBy: "-->")
            guard timing.count == 2, let start = srtTime(timing[0]), let end = srtTime(timing[1]), end > start else { return nil }
            let subtitle = lines.dropFirst(timingIndex + 1).joined(separator: "\n")
                .replacingOccurrences(of: #"(?i)</?(i|b|u|s|font)(\s[^>]*)?>|\{\\[^}]*\}"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return subtitle.isEmpty ? nil : SubtitleCue(start: start, end: end, text: subtitle)
        }
    }

    private static func parseASS(_ text: String) -> [SubtitleCue] {
        var inEvents = false
        return text.components(separatedBy: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.caseInsensitiveCompare("[Events]") == .orderedSame { inEvents = true; return nil }
            guard inEvents, trimmed.lowercased().hasPrefix("dialogue:") else { return nil }
            let fields = trimmed.dropFirst("Dialogue:".count).split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 10, let start = assTime(fields[1]), let end = assTime(fields[2]), end > start else { return nil }
            // Vector shapes (\p1 and up) are drawing commands, not words.
            guard fields[9].range(of: #"\{[^}]*\\p[1-9]"#, options: .regularExpression) == nil else { return nil }
            let plain = fields[9]
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return plain.isEmpty ? nil : SubtitleCue(start: start, end: end, text: plain)
        }
    }

    private static func srtTime(_ value: String) -> TimeInterval? {
        let pieces = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard pieces.count == 3, let hours = Double(pieces[0]), let minutes = Double(pieces[1]), let seconds = Double(pieces[2]) else { return nil }
        return hours * 3_600 + minutes * 60 + seconds
    }

    private static func assTime(_ value: String) -> TimeInterval? {
        let pieces = value.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard pieces.count == 3, let hours = Double(pieces[0]), let minutes = Double(pieces[1]), let seconds = Double(pieces[2]) else { return nil }
        return hours * 3_600 + minutes * 60 + seconds
    }
}

enum SubtitleCueParserError: Error { case unsupportedFormat }

@MainActor
final class SubtitleOverlayModel: ObservableObject {
    @Published private(set) var cues: [SubtitleCue] = []
    @Published private(set) var activeText: String?
    /// Positive values show each cue later than the file times it.
    private(set) var offset: TimeInterval = 0
    private var time: TimeInterval = 0

    func install(_ cues: [SubtitleCue]) { self.cues = cues }
    func clear() { cues = []; activeText = nil }
    func setOffset(_ offset: TimeInterval) {
        guard offset != self.offset else { return }
        self.offset = offset
        update(time: time)
    }
    func update(time: TimeInterval) {
        self.time = time
        let text = SubtitleCueParser.activeCues(in: cues, at: time - offset).map(\.text).joined(separator: "\n")
        activeText = text.isEmpty ? nil : text
    }
}
