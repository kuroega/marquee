import CryptoKit
import Foundation

/// Posted on the store's `UserDefaults` whenever a resume point, watched
/// mark, recent item or player choice is written, so iCloud sync can pick up
/// the change.
enum WatchHistoryChange {
    static let notification = Notification.Name("com.alist.tv.watch-history-did-change")

    static func post(_ defaults: UserDefaults) {
        NotificationCenter.default.post(name: notification, object: defaults)
    }
}

/// Names the file a synced history entry belongs to, apart from the server
/// address (LAN or Tailscale) and from the folder the file sits in: a video
/// moved on the server keeps its name and byte size, so its history follows
/// it. A file whose size this device never learned falls back to its path.
struct WatchHistoryKey: Hashable, Codable, Comparable, Sendable {
    let rawValue: String

    private static let separator = "\u{1F}"

    static func file(username: String, name: String, size: Int64) -> WatchHistoryKey {
        WatchHistoryKey(rawValue: ["f1", username, String(size), name.precomposedStringWithCanonicalMapping].joined(separator: separator))
    }

    static func path(username: String, path: String) -> WatchHistoryKey {
        WatchHistoryKey(rawValue: ["p1", username, AListPath.normalize(path).precomposedStringWithCanonicalMapping].joined(separator: separator))
    }

    /// The CloudKit record name: a fixed-length digest, since record names
    /// are limited to 255 ASCII characters and file names are not.
    var recordName: String {
        SHA256.hash(data: Data(rawValue.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func < (lhs: WatchHistoryKey, rhs: WatchHistoryKey) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A value and when it last changed. A nil value records that it was
/// cleared, so the clearing wins over older values from other devices.
struct WatchHistoryStamp<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var value: Value?
    var changedAt: Date
}

/// One file's synced history: its resume point, watched mark, last open and
/// player choice. Each part merges on its own, newest change winning, so a
/// resume point from the Mac never undoes a watched mark set on the TV.
struct WatchHistoryEntry: Codable, Equatable, Sendable {
    struct Progress: Codable, Equatable, Sendable {
        var position: TimeInterval
        var duration: TimeInterval
    }

    /// What Recents needs to show the file again; the open time is the stamp.
    struct Opened: Codable, Equatable, Sendable {
        var modified: String?
        var created: String?
        var type: Int?
        var thumbnail: String?
    }

    let key: WatchHistoryKey
    let username: String
    var name: String
    var size: Int64?
    /// Where the file was when last changed; a hint, since devices look the
    /// file up by name and size in their own library index first.
    var path: String
    /// Progress stamps carry the record's own update time.
    var progress: WatchHistoryStamp<Progress>?
    /// A true value's stamp is when it was watched.
    var watched: WatchHistoryStamp<Bool>?
    /// A set value's stamp is when it was opened.
    var opened: WatchHistoryStamp<Opened>?
    /// `PlaybackEngine` raw value; a set value's stamp is when it was chosen.
    var engine: WatchHistoryStamp<String>?

    init(key: WatchHistoryKey, username: String, name: String, size: Int64?, path: String) {
        self.key = key
        self.username = username
        self.name = name
        self.size = size
        self.path = path
    }

    var latestChange: Date {
        [progress?.changedAt, watched?.changedAt, opened?.changedAt, engine?.changedAt].compactMap { $0 }.max() ?? .distantPast
    }

    /// True when nothing in the entry is set any more.
    var isEmpty: Bool {
        progress?.value == nil && watched?.value != true && opened?.value == nil && engine?.value == nil
    }

    /// Takes each part from `other` when it changed later. Returns whether
    /// anything in `self` changed.
    @discardableResult
    mutating func merge(_ other: WatchHistoryEntry) -> Bool {
        guard other.key == key else { return false }
        let before = self
        if other.latestChange > latestChange {
            path = other.path
            name = other.name
        }
        if size == nil { size = other.size }
        progress = Self.newer(progress, other.progress)
        watched = Self.newer(watched, other.watched)
        opened = Self.newer(opened, other.opened)
        engine = Self.newer(engine, other.engine)
        return self != before
    }

    private static func newer<Value>(_ lhs: WatchHistoryStamp<Value>?, _ rhs: WatchHistoryStamp<Value>?) -> WatchHistoryStamp<Value>? {
        guard let rhs else { return lhs }
        guard let lhs else { return rhs }
        return rhs.changedAt > lhs.changedAt ? rhs : lhs
    }
}

/// The library index's files by path and by name and size, for pointing a
/// synced entry at where the file is on this device.
struct WatchHistoryLibraryIndex: Sendable {
    private struct NameSize: Hashable {
        let name: String
        let size: Int64
    }

    private var sizes: [String: Int64] = [:]
    private var paths: [NameSize: [String]] = [:]
    private var pathsBySize: [Int64: [String]] = [:]

    static let empty = WatchHistoryLibraryIndex(files: [])

    init(files: [(path: String, name: String, size: Int64)]) {
        for file in files where file.size > 0 {
            sizes[file.path] = file.size
            paths[NameSize(name: file.name.precomposedStringWithCanonicalMapping, size: file.size), default: []].append(file.path)
            pathsBySize[file.size, default: []].append(file.path)
        }
    }

    func size(at path: String) -> Int64? { sizes[path] }

    /// The one indexed file with this name and size, or, when it was renamed,
    /// the one with this size alone.
    func path(name: String, size: Int64) -> String? {
        if let exact = paths[NameSize(name: name.precomposedStringWithCanonicalMapping, size: size)] {
            return exact.count == 1 ? exact[0] : nil
        }
        if let sized = pathsBySize[size], sized.count == 1 { return sized[0] }
        return nil
    }
}
