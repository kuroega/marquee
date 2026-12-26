import CryptoKit
import Foundation

/// Subtitles downloaded for a video, so they are offered again the next time
/// it plays. They live in Caches (tvOS has no other place for files), so the
/// system may remove them when storage runs low.
struct DownloadedSubtitleStore: Sendable {
    private let directory: URL

    init(directory: URL = URL.cachesDirectory.appendingPathComponent("Subtitles", isDirectory: true)) {
        self.directory = directory
    }

    /// The video's subtitle files, last downloaded first.
    func files(for identity: PlaybackProgressIdentity) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(for: identity), includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return files.map { ($0, date($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    @discardableResult
    func save(_ file: SubtitleFile, for identity: PlaybackProgressIdentity) throws -> URL {
        let folder = folder(for: identity)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Self.safeName(file.name))
        try file.data.write(to: url, options: .atomic)
        return url
    }

    private func folder(for identity: PlaybackProgressIdentity) -> URL {
        let key = [identity.baseURL, identity.username, identity.virtualPath].joined(separator: "\n")
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest, isDirectory: true)
    }

    /// Names come from the service: one path component, within the file
    /// system's 255-byte limit, and never hidden.
    static func safeName(_ name: String) -> String {
        let last = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        let ext = (last as NSString).pathExtension
        var stem = (last as NSString).deletingPathExtension
        stem = String(stem.drop { $0 == "." || $0 == "/" }).replacingOccurrences(of: ":", with: "-")
        while stem.utf8.count > 200 { stem.removeLast() }
        if stem.isEmpty { stem = "Subtitle" }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }
}
