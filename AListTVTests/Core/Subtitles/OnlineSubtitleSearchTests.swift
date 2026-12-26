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
    var body = "1\n00:00:01,000 --> 00:00:02,000\nHello"

    static func result(_ id: Int, _ language: String) -> OnlineSubtitle {
        OnlineSubtitle(reference: .openSubtitles(fileID: id), title: "Online \(id).srt", language: language, format: "SRT", downloads: nil)
    }

    func search(_ query: OnlineSubtitleQuery, service: OnlineSubtitleService, access: SubtitleServiceAccess) async throws -> [OnlineSubtitle] {
        if service == failing { throw OnlineSubtitleError.invalidKey(service) }
        return service == .openSubtitles ? [Self.result(1, "English"), Self.result(2, "Japanese")] : []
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
