import Foundation

/// Carries changed entries to the other devices and back; CloudKit in the
/// app, a fake in tests.
@MainActor
protocol WatchHistoryTransport: AnyObject {
    func enqueueSaves(_ keys: [WatchHistoryKey])
    func fetchChanges()
    func sendChanges()
}

/// Keeps the signed-in account's watch history (resume points, watched
/// marks, recent items and player choices) in step with the user's other
/// devices.
///
/// The local stores stay the source the app reads. This keeps a mirror of
/// every synced entry and, per entry, the baseline: what the local stores
/// held for it after the last sync. A local value that differs from its
/// baseline is a change made on this device and is merged into the mirror;
/// merged entries are then written back to the local stores. Each part of an
/// entry merges on its own, newest change winning, so the order changes
/// arrive in never matters. The library index and TMDB matches are not
/// synced: each device scans and matches on its own.
@MainActor
final class WatchHistorySync {
    struct Account: Equatable, Sendable {
        let baseURL: String
        let username: String
    }

    /// What is kept on disk between launches.
    struct State: Codable, Equatable {
        var entries: [WatchHistoryKey: WatchHistoryEntry] = [:]
        /// What the local stores held for each entry after the last sync,
        /// with every part stamped by its local time.
        var baselines: [WatchHistoryKey: WatchHistoryEntry] = [:]
        /// Where each entry was last written locally, so a path keeps its key.
        var localPaths: [WatchHistoryKey: String] = [:]
        /// The last CloudKit record seen for each entry (its system fields),
        /// so saves carry the right change tag.
        var systemFields: [WatchHistoryKey: Data] = [:]
    }

    weak var transport: (any WatchHistoryTransport)?
    /// Called after merged changes from other devices reached the local stores.
    var onRemoteChange: (() -> Void)?
    /// The current library index, for finding moved files.
    var libraryIndex: () -> WatchHistoryLibraryIndex = { .empty }

    private(set) var state: State
    private(set) var account: Account?
    private let progressStore: PlaybackProgressStore
    private let recentItemsStore: RecentItemsStore
    private let engineStore: PlaybackEngineStore
    private let defaults: UserDefaults
    private let fileURL: URL?
    private let now: () -> Date
    private let throttle: Duration
    private var keysByRecordName: [String: WatchHistoryKey] = [:]
    private var pendingReconcile: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    /// True while this writes merged entries, so its own writes are not
    /// taken for local changes.
    private var isWritingLocally = false

    init(
        progressStore: PlaybackProgressStore,
        recentItemsStore: RecentItemsStore,
        engineStore: PlaybackEngineStore,
        defaults: UserDefaults,
        fileURL: URL?,
        throttle: Duration = .seconds(15),
        now: @escaping () -> Date = { Date() }
    ) {
        self.progressStore = progressStore
        self.recentItemsStore = recentItemsStore
        self.engineStore = engineStore
        self.defaults = defaults
        self.fileURL = fileURL
        self.throttle = throttle
        self.now = now
        let saved = fileURL.flatMap(Self.load)
        state = saved ?? State()
        restoredState = saved != nil
        rebuildRecordNames()
        observer = NotificationCenter.default.addObserver(
            forName: WatchHistoryChange.notification, object: defaults, queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.localStoresDidChange() }
            } else {
                Task { @MainActor in self?.localStoresDidChange() }
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// The file the mirror is kept in, per app. tvOS gives apps no lasting
    /// storage outside Caches, which the system may purge; losing the mirror
    /// only means sending and fetching everything again, since merging keeps
    /// the newest of each part.
    static func defaultFileURL() -> URL? {
#if os(tvOS)
        let directory = FileManager.SearchPathDirectory.cachesDirectory
#else
        let directory = FileManager.SearchPathDirectory.applicationSupportDirectory
#endif
        guard let base = FileManager.default.urls(for: directory, in: .userDomainMask).first else { return nil }
        let folder = base
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Marquee", isDirectory: true)
            .appendingPathComponent("WatchHistorySync", isDirectory: true)
        return folder.appendingPathComponent("mirror.json")
    }

    /// False when no mirror was found on disk at launch (first run, or purged).
    let restoredState: Bool

    // MARK: Session

    /// Starts syncing `account`'s history: sends what changed here while
    /// signed out and writes what arrived from other devices.
    func activate(_ account: Account) {
        guard account != self.account else { return }
        flush()
        self.account = account
        sync()
        transport?.fetchChanges()
    }

    func deactivate() {
        flush()
        account = nil
    }

    /// Sends pending local changes now, e.g. when the app goes to the background.
    func flush() {
        pendingReconcile?.cancel()
        pendingReconcile = nil
        guard account != nil else { return }
        let changed = reconcile()
        if !changed.isEmpty { save() }
        enqueue(changed)
        transport?.sendChanges()
    }

    /// The library index changed, so entries can point at where files are now.
    func libraryIndexDidChange() {
        guard account != nil else { return }
        sync()
    }

    // MARK: Transport

    func entry(forRecordName recordName: String) -> WatchHistoryEntry? {
        keysByRecordName[recordName].flatMap { state.entries[$0] }
    }

    func systemFields(forRecordName recordName: String) -> Data? {
        keysByRecordName[recordName].flatMap { state.systemFields[$0] }
    }

    func didSave(recordName: String, systemFields: Data?) {
        guard let key = keysByRecordName[recordName] else { return }
        state.systemFields[key] = systemFields
        save()
    }

    /// Merges entries from other devices (or the server's copy after a
    /// conflicting save). Entries this device holds newer parts of are sent
    /// back.
    func receive(_ records: [(entry: WatchHistoryEntry, systemFields: Data?)]) {
        guard !records.isEmpty else { return }
        var changedHere = reconcile()
        for (remote, fields) in records {
            if let fields { state.systemFields[remote.key] = fields }
            var entry = state.entries[remote.key] ?? remote
            entry.merge(remote)
            state.entries[remote.key] = entry
            if entry != remote { changedHere.append(remote.key) }
        }
        rebuildRecordNames()
        writeMergedEntries()
        save()
        enqueue(changedHere)
    }

    /// The iCloud account changed or its data was deleted: forget what the
    /// server held and send everything this device has again.
    func resetCloudState() {
        state.entries = [:]
        state.baselines = [:]
        state.systemFields = [:]
        rebuildRecordNames()
        save()
        guard account != nil else { return }
        sync()
    }

    /// Every entry, for sending all of them again (a recreated zone).
    var allKeys: [WatchHistoryKey] { Array(state.entries.keys) }

    // MARK: Sync

    private func localStoresDidChange() {
        guard !isWritingLocally, account != nil, pendingReconcile == nil else { return }
        pendingReconcile = Task { [weak self, throttle] in
            try? await Task.sleep(for: throttle)
            guard !Task.isCancelled, let self else { return }
            self.pendingReconcile = nil
            let changed = self.reconcile()
            if !changed.isEmpty {
                self.save()
                self.enqueue(changed)
            }
        }
    }

    /// Takes local changes into the mirror, then writes the merged result back.
    private func sync() {
        let changed = reconcile()
        writeMergedEntries()
        save()
        enqueue(changed)
    }

    private func enqueue(_ keys: [WatchHistoryKey]) {
        guard !keys.isEmpty else { return }
        transport?.enqueueSaves(Array(Set(keys)).sorted())
    }

    /// Merges what changed in the local stores since the last sync into the
    /// mirror. Returns the keys whose entries changed.
    @discardableResult
    func reconcile() -> [WatchHistoryKey] {
        guard let account else { return [] }
        let local = localSnapshot(account: account)
        let stamp = now()
        // Clearing a value here must win over the value it clears, even when
        // that value carries a time from a device whose clock runs ahead.
        func removal(after changedAt: Date?) -> Date {
            changedAt.map { max(stamp, $0.addingTimeInterval(0.001)) } ?? stamp
        }
        var changed: [WatchHistoryKey] = []
        let baselineKeys = state.baselines.values.filter { $0.username == account.username }.map(\.key)
        for key in Set(local.keys).union(baselineKeys) {
            let current = local[key]
            let baseline = state.baselines[key]
            guard let skeleton = current ?? baseline ?? state.entries[key] else { continue }
            var delta = WatchHistoryEntry(key: key, username: account.username, name: skeleton.name, size: skeleton.size, path: skeleton.path)
            var differs = false
            if current?.progress != baseline?.progress {
                delta.progress = current?.progress ?? WatchHistoryStamp(value: nil, changedAt: removal(after: state.entries[key]?.progress?.changedAt))
                differs = true
            }
            if current?.watched != baseline?.watched {
                delta.watched = current?.watched ?? WatchHistoryStamp(value: nil, changedAt: removal(after: state.entries[key]?.watched?.changedAt))
                differs = true
            }
            if current?.opened != baseline?.opened {
                delta.opened = current?.opened ?? WatchHistoryStamp(value: nil, changedAt: removal(after: state.entries[key]?.opened?.changedAt))
                differs = true
            }
            if current?.engine != baseline?.engine {
                delta.engine = current?.engine ?? WatchHistoryStamp(value: nil, changedAt: removal(after: state.entries[key]?.engine?.changedAt))
                differs = true
            }
            state.baselines[key] = current
            guard differs else { continue }
            if var entry = state.entries[key] {
                if entry.merge(delta) {
                    state.entries[key] = entry
                    changed.append(key)
                }
            } else {
                state.entries[key] = delta
                changed.append(key)
            }
        }
        if !changed.isEmpty { rebuildRecordNames() }
        return changed
    }

    /// Writes the mirror's entries for the signed-in account to the local
    /// stores, each at the path its file has on this device, and makes that
    /// the new baseline.
    private func writeMergedEntries() {
        guard let account else { return }
        let index = libraryIndex()
        var progress: [String: PlaybackProgressRecord] = [:]
        var watched: [String: WatchedRecord] = [:]
        var recents: [String: RecentItem] = [:]
        var engines: [String: PlaybackEngineStore.Record] = [:]
        let recentsAccount = RecentItemsAccount(baseURL: account.baseURL, username: account.username)

        for entry in state.entries.values where entry.username == account.username && !entry.isEmpty {
            let path = entry.size.flatMap { index.path(name: entry.name, size: $0) }
                ?? state.localPaths[entry.key]
                ?? entry.path
            state.localPaths[entry.key] = path
            let identity = PlaybackProgressIdentity(baseURL: account.baseURL, username: account.username, virtualPath: path)
            if let stamp = entry.progress, let value = stamp.value, progress[path].map({ $0.updatedAt < stamp.changedAt }) ?? true {
                progress[path] = PlaybackProgressRecord(identity: identity, position: value.position, duration: value.duration, updatedAt: stamp.changedAt)
            }
            if let stamp = entry.watched, stamp.value == true, watched[path].map({ $0.watchedAt < stamp.changedAt }) ?? true {
                watched[path] = WatchedRecord(identity: identity, watchedAt: stamp.changedAt)
            }
            if let stamp = entry.opened, let value = stamp.value, recents[path].map({ $0.openedAt < stamp.changedAt }) ?? true {
                let object = AListObject(
                    virtualPath: path, name: (path as NSString).lastPathComponent, size: entry.size ?? 0, isDirectory: false,
                    modified: value.modified, created: value.created, type: value.type, thumbnail: value.thumbnail
                )
                recents[path] = RecentItem(account: recentsAccount, object: object, openedAt: stamp.changedAt)
            }
            if let stamp = entry.engine, let raw = stamp.value, let engine = PlaybackEngine(rawValue: raw),
               engines[path].map({ $0.updatedAt < stamp.changedAt }) ?? true {
                engines[path] = PlaybackEngineStore.Record(identity: identity, engine: engine, updatedAt: stamp.changedAt)
            }
        }

        let before = localSnapshot(account: account)
        isWritingLocally = true
        progressStore.replaceHistory(
            baseURL: account.baseURL, username: account.username,
            progress: Array(progress.values), watched: Array(watched.values)
        )
        recentItemsStore.replaceItems(Array(recents.values), account: recentsAccount)
        engineStore.replaceRecords(Array(engines.values), baseURL: account.baseURL, username: account.username)
        isWritingLocally = false

        let after = localSnapshot(account: account)
        for key in Set(state.baselines.filter({ $0.value.username == account.username }).keys).subtracting(after.keys) {
            state.baselines[key] = nil
        }
        for (key, entry) in after { state.baselines[key] = entry }
        if after != before { onRemoteChange?() }
    }

    /// The local stores' history for `account`, one entry per file, with
    /// every part stamped by its local time.
    func localSnapshot(account: Account) -> [WatchHistoryKey: WatchHistoryEntry] {
        let index = libraryIndex()
        let mine = { (identity: PlaybackProgressIdentity) in
            identity.baseURL == account.baseURL && identity.username == account.username
        }
        let recentsAccount = RecentItemsAccount(baseURL: account.baseURL, username: account.username)
        let recentItems = recentItemsStore.items(for: recentsAccount)
        var recentSizes: [String: Int64] = [:]
        for item in recentItems where item.object.size > 0 {
            if let path = item.object.virtualPath { recentSizes[path] = item.object.size }
        }
        var keysByPath: [String: WatchHistoryKey] = [:]
        for (key, path) in state.localPaths where state.entries[key]?.username == account.username {
            // Prefer a name-and-size key when two keys share a path.
            if let existing = keysByPath[path], existing.rawValue.hasPrefix("f1") { continue }
            keysByPath[path] = key
        }

        var result: [WatchHistoryKey: WatchHistoryEntry] = [:]
        func entry(at path: String, update: (inout WatchHistoryEntry) -> Void) {
            let name = (path as NSString).lastPathComponent
            let key: WatchHistoryKey
            let size: Int64?
            if let known = keysByPath[path] {
                key = known
                size = state.entries[known]?.size ?? index.size(at: path) ?? recentSizes[path]
            } else if let found = index.size(at: path) ?? recentSizes[path] {
                key = .file(username: account.username, name: name, size: found)
                size = found
            } else {
                key = .path(username: account.username, path: path)
                size = nil
            }
            keysByPath[path] = key
            var value = result[key] ?? WatchHistoryEntry(key: key, username: account.username, name: name, size: size, path: path)
            update(&value)
            result[key] = value
            state.localPaths[key] = path
        }

        for record in progressStore.allRecords() where mine(record.identity) {
            entry(at: record.identity.virtualPath) {
                $0.progress = WatchHistoryStamp(value: .init(position: record.position, duration: record.duration), changedAt: record.updatedAt)
            }
        }
        for record in progressStore.watchedRecords() where mine(record.identity) {
            entry(at: record.identity.virtualPath) { $0.watched = WatchHistoryStamp(value: true, changedAt: record.watchedAt) }
        }
        for item in recentItems {
            guard let path = item.object.virtualPath else { continue }
            let object = item.object
            entry(at: path) {
                $0.opened = WatchHistoryStamp(
                    value: .init(modified: object.modified, created: object.created, type: object.type, thumbnail: object.thumbnail),
                    changedAt: item.openedAt
                )
            }
        }
        for record in engineStore.allRecords() where mine(record.identity) {
            entry(at: record.identity.virtualPath) { $0.engine = WatchHistoryStamp(value: record.engine.rawValue, changedAt: record.updatedAt) }
        }
        return result
    }

    // MARK: Storage

    private func rebuildRecordNames() {
        keysByRecordName = Dictionary(state.entries.keys.map { ($0.recordName, $0) }, uniquingKeysWith: { lhs, _ in lhs })
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func load(from url: URL) -> State? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }
}
