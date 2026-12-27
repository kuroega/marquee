import CryptoKit
import Foundation

/// A subtitle file kept on this device.
struct DownloadedSubtitle: Identifiable, Equatable, Sendable {
    let url: URL
    /// The video it was downloaded for; nil for a file saved before that was
    /// recorded, until its video plays again.
    let videoPath: String?
    let size: Int
    let savedAt: Date

    var id: String { url.path }
    var title: String { url.lastPathComponent }
    var videoName: String? { videoPath.map { ($0 as NSString).lastPathComponent } }
}

/// Subtitles downloaded for a video, so they are offered again the next time
/// it plays. They live in Caches (tvOS has no other place for files), so the
/// system may remove them when storage runs low.
struct DownloadedSubtitleStore: Sendable {
    /// Holds the video's path; folders are named by a hash. Hidden, so it is
    /// never listed as a subtitle.
    private static let videoPathFileName = ".video-path"

    private let directory: URL

    init(directory: URL = URL.cachesDirectory.appendingPathComponent("Subtitles", isDirectory: true)) {
        self.directory = directory
    }

    /// The video's subtitle files, last downloaded first.
    func files(for identity: PlaybackProgressIdentity) -> [URL] {
        let folder = folder(for: identity)
        let subtitles = subtitles(in: folder)
        if let first = subtitles.first, first.videoPath == nil { recordVideoPath(identity.virtualPath, in: folder) }
        return subtitles.map(\.url)
    }

    /// Every video's subtitle files, last downloaded first.
    func all() -> [DownloadedSubtitle] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return Self.newestFirst(folders.flatMap(subtitles(in:)))
    }

    @discardableResult
    func save(_ file: SubtitleFile, for identity: PlaybackProgressIdentity) throws -> URL {
        let folder = folder(for: identity)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Self.safeName(file.name))
        try file.data.write(to: url, options: .atomic)
        recordVideoPath(identity.virtualPath, in: folder)
        return url
    }

    /// Deletes one file, and its video's folder with the last one.
    func remove(_ url: URL) throws {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw CocoaError(.fileNoSuchFile)
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // The system may have cleared it already.
        }
        if subtitles(in: folder).isEmpty { try? FileManager.default.removeItem(at: folder) }
    }

    func removeAll() throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch CocoaError.fileNoSuchFile {}
    }

    private func subtitles(in folder: URL) -> [DownloadedSubtitle] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        guard !files.isEmpty else { return [] }
        let videoPath = try? String(contentsOf: folder.appendingPathComponent(Self.videoPathFileName), encoding: .utf8)
        return Self.newestFirst(files.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return DownloadedSubtitle(url: url, videoPath: videoPath, size: values.fileSize ?? 0, savedAt: values.contentModificationDate ?? .distantPast)
        })
    }

    private static func newestFirst(_ subtitles: [DownloadedSubtitle]) -> [DownloadedSubtitle] {
        subtitles.sorted { $0.savedAt != $1.savedAt ? $0.savedAt > $1.savedAt : $0.id < $1.id }
    }

    /// Only names the video in lists, so failing to write it is harmless.
    private func recordVideoPath(_ path: String, in folder: URL) {
        try? Data(path.utf8).write(to: folder.appendingPathComponent(Self.videoPathFileName), options: .atomic)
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
