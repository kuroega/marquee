import Foundation

/// The player the viewer picked for one video. A file without a choice plays
/// on the automatic one: AVPlayer for a Dolby Vision stream, otherwise mpv
/// (`PlaybackEngine.standard`), or VLC where mpv isn't available.
struct PlaybackEngineStore {
    struct Record: Codable, Equatable, Sendable {
        let identity: PlaybackProgressIdentity
        var engine: PlaybackEngine
        var updatedAt: Date
    }

    static let defaultsKey = "com.alist.tv.playback-engine-v1"
    static let recordLimit = 1_000
    private let defaults: UserDefaults
    private let now: () -> Date

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    func engine(for identity: PlaybackProgressIdentity) -> PlaybackEngine? {
        records().first { $0.identity == identity }?.engine
    }

    /// Saving nil forgets the choice, so the file plays on the automatic player.
    func save(_ engine: PlaybackEngine?, for identity: PlaybackProgressIdentity) {
        var all = records()
        all.removeAll { $0.identity == identity }
        if let engine {
            all.insert(Record(identity: identity, engine: engine, updatedAt: now()), at: 0)
            if all.count > Self.recordLimit { all.removeSubrange(Self.recordLimit...) }
        }
        write(all)
    }

    /// Every saved choice, newest first.
    func allRecords() -> [Record] {
        records()
    }

    /// Replaces one account's choices with the given ones, leaving other
    /// accounts' alone. iCloud sync writes what it merged this way.
    func replaceRecords(_ updated: [Record], baseURL: String, username: String) {
        let current = records()
        var all = current.filter { $0.identity.baseURL != baseURL || $0.identity.username != username } + updated
        all.sort { $0.updatedAt > $1.updatedAt }
        if all.count > Self.recordLimit { all.removeSubrange(Self.recordLimit...) }
        guard all != current else { return }
        write(all)
    }

    private func write(_ all: [Record]) {
        guard let data = try? PropertyListEncoder().encode(all) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
        WatchHistoryChange.post(defaults)
    }

    private func records() -> [Record] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let decoded = try? PropertyListDecoder().decode([Record].self, from: data) else {
            return []
        }
        return decoded
    }
}
