import Foundation

/// Spots subtitles that cover only part of a video. Services also list
/// machine-made files that stop early or skip whole scenes. Films with little
/// dialogue can look the same, so callers warn and never hide a file.
enum SubtitleCompleteness {
    /// Shorter videos, and ones whose length isn't known yet, aren't judged.
    private static let minimumDuration: TimeInterval = 600
    /// Dialogue usually runs to 10 or more lines, and 1 KB or more, a minute.
    private static let linesPerMinute = 4.0
    private static let bytesPerMinute = 300.0

    static func looksIncomplete(lines: Int, duration: TimeInterval) -> Bool {
        guard lines > 0, duration.isFinite, duration >= minimumDuration else { return false }
        return Double(lines) < linesPerMinute * duration / 60
    }

    /// Judges a file by its size alone, before it is downloaded.
    static func looksIncomplete(bytes: Int, isBilingual: Bool, duration: TimeInterval) -> Bool {
        guard bytes > 0, duration.isFinite, duration >= minimumDuration else { return false }
        return Double(bytes) < bytesPerMinute * (isBilingual ? 2 : 1) * duration / 60
    }
}
