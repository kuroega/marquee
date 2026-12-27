import XCTest
@testable import AListTV

@MainActor
final class OnlineSubtitleSearchTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "OnlineSubtitleSearchTests.\(UUID().uuidString)")!
    }

    func testDefaultLanguagesFollowTheSystem() {
        XCTAssertEqual(SubtitleLanguage.defaults(preferred: ["zh-Hant-TW", "zh-Hans-CN", "en-US"]), ["zh-tw", "zh-cn", "en"])
        XCTAssertEqual(SubtitleLanguage.defaults(preferred: ["pt-BR", "nb-NO"]), ["pt-br", "no"])
        XCTAssertEqual(SubtitleLanguage.defaults(preferred: ["tlh"]), ["en"])
    }

    func testLanguageChoicePersistsAndNeverEmpties() {
        SubtitleLanguageStore(defaults: defaults).save(["en"])
        let search = makeSearch(FakeSubtitles())
        search.toggleLanguage("en")
        XCTAssertEqual(search.languages, ["en"])
        search.toggleLanguage("ja")
        search.toggleLanguage("en")
        XCTAssertEqual(SubtitleLanguageStore(defaults: defaults).load(), ["ja"])
    }

    func testSearchesOnOpenAndKeepsOneServicesResultsWhenTheOtherFails() async {
        SubtitleLanguageStore(defaults: defaults).save(["ja", "en"])
        let search = makeSearch(FakeSubtitles(failing: .assrt), keys: [.openSubtitles: "a", .assrt: "b"])
        search.prepare(videoPath: "/TV/Dark/Dark.S01E03.mkv")
        await search.waitForSearch()
        XCTAssertEqual(search.query, "Dark S01E03")
        XCTAssertEqual(search.results.map(\.language), ["Japanese", "English"], "results follow the order languages were chosen in")
        XCTAssertEqual(search.message, OnlineSubtitleError.invalidKey(.assrt).errorDescription)
        XCTAssertEqual(search.state, .loaded)
    }

    /// Sizes and line counts of real Assrt uploads for a 34-minute episode.
    func testTellsPartialFilesFromFullOnes() {
        let episode: TimeInterval = 33 * 60 + 49
        func partial(_ size: String, bilingual: Bool = false, duration: TimeInterval = episode) -> Bool {
            SubtitleCompleteness.looksIncomplete(bytes: OnlineSubtitleClient.byteCount(of: size)!, isBilingual: bilingual, duration: duration)
        }
        XCTAssertTrue(partial("7KB"))
        XCTAssertTrue(partial("4KB"))
        XCTAssertTrue(partial("10KB", bilingual: true))
        XCTAssertFalse(partial("40KB"))
        XCTAssertFalse(partial("62KB", bilingual: true))
        XCTAssertFalse(partial("7KB", duration: 0), "the length isn't known yet")
        XCTAssertTrue(SubtitleCompleteness.looksIncomplete(lines: 71, duration: episode))
        XCTAssertFalse(SubtitleCompleteness.looksIncomplete(lines: 474, duration: episode))
        XCTAssertEqual(OnlineSubtitleClient.byteCount(of: "1.5MB"), 1_572_864)
        XCTAssertNil(OnlineSubtitleClient.byteCount(of: "unknown"))
    }

    func testPartialFilesGoLastAndSaySo() async {
        SubtitleLanguageStore(defaults: defaults).save(["en", "ja"])
        var small = FakeSubtitles.result(1, "English")
        small.bytes = 7_000
        var full = FakeSubtitles.result(2, "Japanese")
        full.bytes = 40_000
        let search = makeSearch(FakeSubtitles(results: [small, full]), keys: [.openSubtitles: "a"])
        search.prepare(videoPath: "/TV/Dark/Dark.S01E03.mkv", duration: 2_029)
        await search.waitForSearch()
        XCTAssertEqual(search.results.map(\.language), ["Japanese", "English"])
        XCTAssertEqual(search.results.map(\.looksIncomplete), [false, true])
        XCTAssertTrue(search.results[1].detail.hasPrefix("May be incomplete"))
        XCTAssertFalse(search.onlyIncompleteResults)
    }

    func testTypedKeyWinsOverTheBuiltInOneUntilRemoved() throws {
        let store = InMemoryCredentialStore()
        let keys = SubtitleServiceKeys(store: { _ in store }, builtIn: [.assrt: "built-in"])
        XCTAssertEqual(keys.key(for: .assrt), "built-in")
        try keys.save(" typed ", for: .assrt)
        XCTAssertEqual(keys.key(for: .assrt), "typed")
        try keys.save("", for: .assrt)
        XCTAssertEqual(keys.key(for: .assrt), "built-in")
    }

    func testUsesTheServersKeysUntilOneIsTypedHere() async {
        let gateway = FakeGateway(services: [.openSubtitles])
        let search = OnlineSubtitleSearch(
            provider: FakeSubtitles(),
            keys: SubtitleServiceKeys(store: { [store = InMemoryCredentialStore()] _ in store }, builtIn: [.openSubtitles: "built-in"]),
            gateway: gateway,
            languageStore: SubtitleLanguageStore(defaults: defaults)
        )
        search.prepare(videoPath: "/Movies/Dark.mkv")
        await search.waitForSearch()
        XCTAssertEqual(search.keySources, [.openSubtitles: .server])
        XCTAssertEqual(search.results.count, 2, "searches as soon as the server's keys are known")
        search.saveKey("mine", for: .openSubtitles)
        XCTAssertEqual(search.keySources[.openSubtitles], .device)
        search.saveKey("", for: .openSubtitles)
        XCTAssertEqual(search.keySources[.openSubtitles], .server)
    }

    func testServersWithoutTheSubtitleAPILeaveTheDevicesKeysInUse() async {
        let search = OnlineSubtitleSearch(
            provider: FakeSubtitles(),
            keys: SubtitleServiceKeys(store: { _ in InMemoryCredentialStore() }, builtIn: [.openSubtitles: "a"]),
            gateway: FakeGateway(services: nil),
            languageStore: SubtitleLanguageStore(defaults: defaults)
        )
        search.prepare(videoPath: "/Movies/Dark.mkv")
        await search.waitForSearch()
        XCTAssertEqual(search.keySources, [.openSubtitles: .builtIn])
        XCTAssertEqual(search.results.count, 2)
        XCTAssertFalse(search.isCheckingServer)
    }

    func testRejectsADownloadWithoutReadableSubtitles() async {
        let search = makeSearch(FakeSubtitles(body: "<html>expired</html>"), keys: [.openSubtitles: "a"])
        let file = await search.download(FakeSubtitles.result(1, "English"))
        XCTAssertNil(file)
        XCTAssertEqual(search.message, OnlineSubtitleError.unsupportedFile.errorDescription)
        XCTAssertNil(search.downloadingID)
    }

    func testStoreSanitizesNamesAndListsNewestFirst() throws {
        XCTAssertEqual(DownloadedSubtitleStore.safeName("../../etc/a:b.srt"), "a-b.srt")
        XCTAssertEqual(DownloadedSubtitleStore.safeName("..\\..\\x.ass"), "x.ass")
        XCTAssertLessThanOrEqual(DownloadedSubtitleStore.safeName(String(repeating: "字", count: 200) + ".srt").utf8.count, 255)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadedSubtitleStore(directory: directory)
        let video = PlaybackProgressIdentity(baseURL: "https://a", username: "u", virtualPath: "/a.mkv")
        let first = try store.save(SubtitleFile(name: "one.srt", data: Data("1".utf8)), for: video)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: first.path)
        try store.save(SubtitleFile(name: "two.srt", data: Data("2".utf8)), for: video)
        XCTAssertEqual(store.files(for: video).map(\.lastPathComponent), ["two.srt", "one.srt"])
        XCTAssertTrue(store.files(for: PlaybackProgressIdentity(baseURL: "https://a", username: "u", virtualPath: "/b.mkv")).isEmpty)
    }

    func testStoreListsAndRemovesEveryVideosFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadedSubtitleStore(directory: directory)
        XCTAssertTrue(store.all().isEmpty)
        try store.removeAll()
        func video(_ path: String) -> PlaybackProgressIdentity { PlaybackProgressIdentity(baseURL: "https://a", username: "u", virtualPath: path) }

        let old = try store.save(SubtitleFile(name: "old.srt", data: Data("12345".utf8)), for: video("/Shows/a.mkv"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.path)
        let new = try store.save(SubtitleFile(name: "new.ass", data: Data("1".utf8)), for: video("/b.mkv"))
        XCTAssertEqual(store.all().map(\.title), ["new.ass", "old.srt"])
        XCTAssertEqual(store.all().map(\.videoName), ["b.mkv", "a.mkv"])
        XCTAssertEqual(store.all().map(\.size), [1, 5])

        // Files saved before the video was recorded get it when it next plays.
        try FileManager.default.removeItem(at: old.deletingLastPathComponent().appendingPathComponent(".video-path"))
        XCTAssertNil(store.all().last?.videoPath)
        XCTAssertEqual(store.files(for: video("/Shows/a.mkv")).count, 1)
        XCTAssertEqual(store.all().last?.videoPath, "/Shows/a.mkv")

        try store.remove(new)
        XCTAssertEqual(store.all().map(\.title), ["old.srt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.deletingLastPathComponent().path), "no empty folder stays behind")
        XCTAssertNoThrow(try store.remove(new), "the system may have cleared it first")

        let outside = directory.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).srt")
        try Data("1".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        XCTAssertThrowsError(try store.remove(outside))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))

        try store.removeAll()
        XCTAssertTrue(store.all().isEmpty)
    }

    private func makeSearch(_ provider: FakeSubtitles, keys: [OnlineSubtitleService: String] = [:]) -> OnlineSubtitleSearch {
        OnlineSubtitleSearch(
            provider: provider,
            keys: SubtitleServiceKeys(store: { _ in InMemoryCredentialStore() }, builtIn: keys),
            languageStore: SubtitleLanguageStore(defaults: defaults)
        )
    }
}

struct FakeSubtitles: OnlineSubtitleProviding {
    var failing: OnlineSubtitleService?
    var results = [FakeSubtitles.result(1, "English"), FakeSubtitles.result(2, "Japanese")]
    var body = "1\n00:00:01,000 --> 00:00:02,000\nHello"

    static func result(_ id: Int, _ language: String) -> OnlineSubtitle {
        OnlineSubtitle(reference: .openSubtitles(fileID: id), title: "Online \(id).srt", language: language, format: "SRT", downloads: nil)
    }

    func search(_ query: OnlineSubtitleQuery, service: OnlineSubtitleService, access: SubtitleServiceAccess) async throws -> [OnlineSubtitle] {
        if service == failing { throw OnlineSubtitleError.invalidKey(service) }
        return service == .openSubtitles ? results : []
    }

    func download(_ subtitle: OnlineSubtitle, access: SubtitleServiceAccess) async throws -> SubtitleFile {
        SubtitleFile(name: subtitle.title, data: Data(body.utf8))
    }
}

struct FakeGateway: SubtitleGateway {
    /// nil for a server that lacks the subtitle API.
    let services: [OnlineSubtitleService]?

    func subtitleServices() async throws -> [OnlineSubtitleService] {
        guard let services else { throw AListAPIError.invalidResponse }
        return services
    }

    func callSubtitleService(_ service: OnlineSubtitleService, path: String, percentEncodedQuery: String?, body: Data?) async throws -> SubtitleServiceReply {
        throw AListAPIError.invalidResponse
    }
}
