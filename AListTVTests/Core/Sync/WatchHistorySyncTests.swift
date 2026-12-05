import XCTest
@testable import AListTV

/// Stands in for CloudKit: one shared record store that every device's
/// transport saves to and fetches from.
@MainActor
private final class FakeCloud {
    var records: [String: WatchHistoryEntry] = [:]
}

@MainActor
private final class FakeTransport: WatchHistoryTransport {
    let cloud: FakeCloud
    weak var sync: WatchHistorySync?
    private var pending = Set<WatchHistoryKey>()

    init(cloud: FakeCloud) { self.cloud = cloud }

    func enqueueSaves(_ keys: [WatchHistoryKey]) { pending.formUnion(keys) }

    func sendChanges() {
        guard let sync else { return }
        for key in pending {
            guard let entry = sync.entry(forRecordName: key.recordName) else { continue }
            // CloudKit rejects a save over a newer server copy and the
            // transport merges the two; the outcome is the merged entry.
            var stored = cloud.records[key.recordName] ?? entry
            stored.merge(entry)
            cloud.records[key.recordName] = stored
        }
        pending = []
    }

    func fetchChanges() {
        sync?.receive(cloud.records.values.map { ($0, nil) })
    }
}

/// One device: its own stores, mirror and transport.
@MainActor
private final class Device {
    let defaults: UserDefaults
    let progress: PlaybackProgressStore
    let recents: RecentItemsStore
    let engines: PlaybackEngineStore
    let sync: WatchHistorySync
    let transport: FakeTransport
    let account: WatchHistorySync.Account
    var library: [(path: String, name: String, size: Int64)] = []
    var clock = Date(timeIntervalSince1970: 1_000_000)

    init(name: String, cloud: FakeCloud, baseURL: String) {
        let suite = "WatchHistorySyncTests.\(name).\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        var now: () -> Date = { Date() }
        progress = PlaybackProgressStore(defaults: defaults, now: { now() })
        recents = RecentItemsStore(defaults: defaults, now: { now() })
        engines = PlaybackEngineStore(defaults: defaults, now: { now() })
        sync = WatchHistorySync(
            progressStore: progress, recentItemsStore: recents, engineStore: engines,
            defaults: defaults, fileURL: nil, throttle: .seconds(3600), now: { now() }
        )
        transport = FakeTransport(cloud: cloud)
        transport.sync = sync
        sync.transport = transport
        account = .init(baseURL: baseURL, username: "leo")
        now = { [unowned self] in self.clock }
        sync.libraryIndex = { [unowned self] in WatchHistoryLibraryIndex(files: self.library) }
    }

    func identity(_ path: String) -> PlaybackProgressIdentity {
        PlaybackProgressIdentity(baseURL: account.baseURL, username: account.username, virtualPath: path)
    }

    func tick(_ seconds: TimeInterval = 60) { clock.addTimeInterval(seconds) }

    /// Sends local changes, then pulls what the cloud holds.
    func roundTrip() {
        sync.flush()
        transport.fetchChanges()
        sync.flush()
    }
}

@MainActor
final class WatchHistorySyncTests: XCTestCase {
    private var cloud: FakeCloud!
    private var mac: Device!
    private var tv: Device!

    override func setUp() async throws {
        cloud = FakeCloud()
        mac = Device(name: "mac", cloud: cloud, baseURL: "http://10.0.0.2:5244")
        tv = Device(name: "tv", cloud: cloud, baseURL: "http://100.64.0.2:5244")
        mac.library = [("/Movies/Arrival.mkv", "Arrival.mkv", 4_000_000_000)]
        tv.library = [("/Movies/Arrival.mkv", "Arrival.mkv", 4_000_000_000)]
        mac.sync.activate(mac.account)
        tv.sync.activate(tv.account)
    }

    func testResumePointReachesTheOtherDeviceDespiteADifferentServerAddress() {
        mac.progress.update(identity: mac.identity("/Movies/Arrival.mkv"), position: 600, duration: 6000)
        mac.roundTrip()
        tv.roundTrip()

        let record = tv.progress.record(for: tv.identity("/Movies/Arrival.mkv"))
        XCTAssertEqual(record?.position, 600)
        XCTAssertEqual(record?.duration, 6000)
    }

    func testHistoryFollowsAFileMovedToAnotherFolder() {
        tv.library = [("/Archive/2016/Arrival.mkv", "Arrival.mkv", 4_000_000_000)]
        tv.sync.libraryIndexDidChange()
        mac.progress.update(identity: mac.identity("/Movies/Arrival.mkv"), position: 600, duration: 6000)
        mac.roundTrip()
        tv.roundTrip()

        XCTAssertNil(tv.progress.record(for: tv.identity("/Movies/Arrival.mkv")))
        XCTAssertEqual(tv.progress.record(for: tv.identity("/Archive/2016/Arrival.mkv"))?.position, 600)
    }

    func testRenamedFileIsFoundByItsSizeAlone() {
        tv.library = [("/Movies/Arrival (2016).mkv", "Arrival (2016).mkv", 4_000_000_000)]
        mac.progress.setWatched(true, identity: mac.identity("/Movies/Arrival.mkv"))
        mac.roundTrip()
        tv.roundTrip()

        XCTAssertEqual(tv.progress.watchedRecords().map(\.identity.virtualPath), ["/Movies/Arrival (2016).mkv"])
    }

    func testWatchingOnTheTVClearsTheMacsResumePoint() {
        mac.progress.update(identity: mac.identity("/Movies/Arrival.mkv"), position: 600, duration: 6000)
        mac.roundTrip()
        tv.roundTrip()
        tv.tick()
        tv.progress.update(identity: tv.identity("/Movies/Arrival.mkv"), position: 5900, duration: 6000)
        tv.roundTrip()
        mac.roundTrip()

        XCTAssertNil(mac.progress.record(for: mac.identity("/Movies/Arrival.mkv")))
        XCTAssertEqual(mac.progress.watchedRecords().map(\.identity.virtualPath), ["/Movies/Arrival.mkv"])
    }

    func testUnmarkingWatchedSyncs() {
        mac.progress.setWatched(true, identity: mac.identity("/Movies/Arrival.mkv"))
        mac.roundTrip()
        tv.roundTrip()
        XCTAssertEqual(tv.progress.watchedRecords().count, 1)

        tv.tick()
        tv.progress.setWatched(false, identity: tv.identity("/Movies/Arrival.mkv"))
        tv.roundTrip()
        mac.roundTrip()
        XCTAssertTrue(mac.progress.watchedRecords().isEmpty)
    }

    func testRecentsAndPlayerChoiceSync() {
        let object = AListObject(virtualPath: "/Movies/Arrival.mkv", name: "Arrival.mkv", size: 4_000_000_000, isDirectory: false, type: 2)
        mac.recents.recordOpen(object, account: RecentItemsAccount(baseURL: mac.account.baseURL, username: "leo"))
        mac.engines.save(.mpv, for: mac.identity("/Movies/Arrival.mkv"))
        mac.roundTrip()
        tv.roundTrip()

        let items = tv.recents.items(for: RecentItemsAccount(baseURL: tv.account.baseURL, username: "leo"))
        XCTAssertEqual(items.map(\.object.virtualPath), ["/Movies/Arrival.mkv"])
        XCTAssertEqual(items.first?.object.size, 4_000_000_000)
        XCTAssertEqual(tv.engines.engine(for: tv.identity("/Movies/Arrival.mkv")), .mpv)
    }

    func testEachPartKeepsItsNewestChange() {
        mac.progress.update(identity: mac.identity("/Movies/Arrival.mkv"), position: 600, duration: 6000)
        tv.tick()
        tv.engines.save(.vlc, for: tv.identity("/Movies/Arrival.mkv"))
        tv.roundTrip()
        mac.roundTrip()
        tv.roundTrip()

        XCTAssertEqual(tv.progress.record(for: tv.identity("/Movies/Arrival.mkv"))?.position, 600)
        XCTAssertEqual(mac.engines.engine(for: mac.identity("/Movies/Arrival.mkv")), .vlc)
    }

    func testEntriesReceivedWhileSignedOutAreNotTakenForDeletions() {
        tv.sync.deactivate()
        mac.progress.update(identity: mac.identity("/Movies/Arrival.mkv"), position: 600, duration: 6000)
        mac.roundTrip()
        tv.transport.fetchChanges()
        tv.sync.activate(tv.account)

        XCTAssertEqual(tv.progress.record(for: tv.identity("/Movies/Arrival.mkv"))?.position, 600)
        tv.roundTrip()
        mac.roundTrip()
        XCTAssertEqual(mac.progress.record(for: mac.identity("/Movies/Arrival.mkv"))?.position, 600)
    }

    func testFilesWithoutAKnownSizeMatchByPath() {
        mac.library = []
        tv.library = []
        mac.progress.update(identity: mac.identity("/Other/clip.mp4"), position: 120, duration: 600)
        mac.roundTrip()
        tv.roundTrip()

        XCTAssertEqual(tv.progress.record(for: tv.identity("/Other/clip.mp4"))?.position, 120)
        XCTAssertTrue(cloud.records.values.allSatisfy { $0.key.rawValue.hasPrefix("p1") })
    }

    func testMergeIgnoresArrivalOrder() {
        let key = WatchHistoryKey.file(username: "leo", name: "A.mkv", size: 1)
        var older = WatchHistoryEntry(key: key, username: "leo", name: "A.mkv", size: 1, path: "/A.mkv")
        older.progress = WatchHistoryStamp(value: .init(position: 100, duration: 1000), changedAt: Date(timeIntervalSince1970: 10))
        older.watched = WatchHistoryStamp(value: true, changedAt: Date(timeIntervalSince1970: 30))
        var newer = WatchHistoryEntry(key: key, username: "leo", name: "A.mkv", size: 1, path: "/B/A.mkv")
        newer.progress = WatchHistoryStamp(value: nil, changedAt: Date(timeIntervalSince1970: 20))

        var lhs = older
        lhs.merge(newer)
        var rhs = newer
        rhs.merge(older)
        XCTAssertEqual(lhs, rhs.withPath(of: lhs))
        XCTAssertNil(lhs.progress?.value)
        XCTAssertEqual(lhs.watched?.value, true)
    }
}

private extension WatchHistoryEntry {
    func withPath(of other: WatchHistoryEntry) -> WatchHistoryEntry {
        var copy = self
        copy.path = other.path
        copy.name = other.name
        return copy
    }
}
