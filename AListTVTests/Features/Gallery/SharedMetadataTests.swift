import XCTest
@testable import AListTV

/// A library server that also keeps metadata, like AList with `/api/media_metadata`.
private actor SharingServer: AListAPI, MetadataGateway {
    struct Stored {
        var revision: Int64
        var payload: Data
    }

    enum Support { case full, readerOnly, none, offline }

    let library = FakeLibraryServer()
    private(set) var stored: [String: Stored] = [:]
    private var support = Support.full
    private var revision: Int64 = 0

    func setSupport(_ support: Support) { self.support = support }

    func login(username: String, password: String, otpCode: String?) async throws -> LoginData { throw AListAPIError.invalidResponse }
    func currentUser() async throws -> CurrentUser { throw AListAPIError.invalidResponse }
    func get(path: String) async throws -> FileDetail { throw AListAPIError.invalidResponse }
    func rename(path: String, name: String) async throws { try await library.rename(path: path, name: name) }
    func list(path: String, page: Int, perPage: Int, refresh: Bool) async throws -> DirectoryPage {
        try await library.list(path: path, page: page, perPage: perPage, refresh: refresh)
    }

    private func check() throws {
        switch support {
        case .full, .readerOnly: return
        case .none: throw AListAPIError.invalidResponse
        case .offline: throw AListAPIError.transport(message: "offline")
        }
    }

    private func entry<Payload: Decodable & Sendable>(_ stored: Stored) -> SharedMetadataEntry<Payload> {
        SharedMetadataEntry(revision: stored.revision, payload: try? JSONDecoder().decode(Payload.self, from: stored.payload))
    }

    func sharedMetadata<Payload: Decodable & Sendable>(kind: String, language: String, known: [String: Int64], as type: Payload.Type) async throws -> SharedMetadataPage<Payload> {
        try check()
        var entries: [String: SharedMetadataEntry<Payload>] = [:]
        var missing: [String] = []
        for (key, revision) in known {
            guard let found = stored["\(kind)/\(language)/\(key)"] else { missing.append(key); continue }
            if found.revision != revision { entries[key] = entry(found) }
        }
        return SharedMetadataPage(entries: entries, missing: missing)
    }

    func saveSharedMetadata<Payload: Codable & Sendable>(kind: String, language: String, entries: [String: SharedMetadataChange<Payload>], force: Bool) async throws -> SharedMetadataReceipt<Payload> {
        try check()
        // Real revisions are the time in microseconds, which details' age relies on.
        revision = max(revision + 1, Int64(Date().timeIntervalSince1970 * 1_000_000))
        var conflicts: [String: SharedMetadataEntry<Payload>] = [:]
        for (key, change) in entries {
            let id = "\(kind)/\(language)/\(key)"
            if !force, let found = stored[id], found.revision != change.base { conflicts[key] = entry(found); continue }
            stored[id] = Stored(revision: revision, payload: try JSONEncoder().encode(change.payload))
        }
        return SharedMetadataReceipt(revision: revision, conflicts: conflicts)
    }

    func clearSharedMetadata() async throws {
        try check()
        if support == .readerOnly { throw AListAPIError.server(code: 403, message: "You are not an admin") }
        stored = [:]
    }

    func match(_ key: String) -> GalleryMatch? {
        stored["\(SharedMetadataStore.Kind.match)/en-US/\(key)"].flatMap { try? JSONDecoder().decode(GalleryMatch.self, from: $0.payload) }
    }

    func age(_ key: String, by interval: TimeInterval) { stored[key]?.revision -= Int64(interval * 1_000_000) }
    func keys(ofKind kind: String) -> [String] { stored.keys.filter { $0.hasPrefix(kind + "/") }.sorted() }
}

/// Answers TMDB requests from a table and records them.
private final class TMDBStub: URLProtocol, @unchecked Sendable {
    struct State {
        var requests: [String] = []
        var isReachable = true
        /// Results per search path and query, or whole bodies per path.
        var bodies: [String: String] = [:]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = State()
    static var state: State {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TMDBStub.self]
        return URLSession(configuration: configuration)
    }

    static func reset() {
        state = State(bodies: [
            "/3/search/movie?Interstellar": #"{"results":[{"id":157336,"title":"Interstellar","overview":"Space","poster_path":"/i.jpg","backdrop_path":"/ib.jpg","genre_ids":[878],"release_date":"2014-11-05","vote_average":8.4,"vote_count":30000}]}"#,
            "/3/search/movie?Arrival": #"{"results":[{"id":329865,"title":"Arrival","poster_path":"/a.jpg","backdrop_path":"/ab.jpg","genre_ids":[18],"release_date":"2016-11-10","vote_count":17000}]}"#,
            "/3/search/tv?Dark": #"{"results":[{"id":70523,"name":"Dark","poster_path":"/d.jpg","backdrop_path":"/db.jpg","genre_ids":[18],"first_air_date":"2017-12-01","vote_count":6000}]}"#,
            "/3/genre/movie/list": #"{"genres":[{"id":878,"name":"Science Fiction"},{"id":18,"name":"Drama"}]}"#,
            "/3/movie/157336": #"{"id":157336,"title":"Interstellar","tagline":"Go further","runtime":169,"credits":{"cast":[{"id":1,"name":"Matthew McConaughey"}],"crew":[{"id":2,"name":"Christopher Nolan","job":"Director"},{"id":3,"name":"Somebody","job":"Grip"}]},"images":{"logos":[{"file_path":"/logo.png","iso_639_1":"en","vote_average":5},{"file_path":"/other.png","iso_639_1":"en","vote_average":1}],"posters":[{"file_path":"/p.jpg"}]},"release_dates":{"results":[{"iso_3166_1":"US","release_dates":[{"certification":""},{"certification":"PG-13"}]},{"iso_3166_1":"FR","release_dates":[{"certification":""}]}]}}"#
        ])
    }

    static func count(_ fragment: String) -> Int { state.requests.filter { $0.contains(fragment) }.count }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        let query = components.queryItems?.first { $0.name == "query" }?.value
        let key = components.path + (query.map { "?" + $0 } ?? "")
        Self.state.requests.append(key)
        let state = Self.state
        guard state.isReachable else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let body = state.bodies[key] ?? (query == nil ? nil : #"{"results":[]}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class SharedMetadataTests: XCTestCase {
    private let baseURL = URL(string: "https://media.example.test")!
    private var directory: URL!
    private var suites: [String] = []
    private let interstellar = "movie|interstellar|2014"
    private let arrival = "movie|arrival|2016"
    private let dark = "show|dark"

    override func setUp() async throws {
        directory = try GalleryFixtures.temporaryDirectory()
        TMDBStub.reset()
    }

    override func tearDown() async throws {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        try? FileManager.default.removeItem(at: directory)
    }

    /// One device: its own stores and caches, signed in to `server`.
    private struct Device {
        let store: GalleryLibraryStore
        let viewModel: GalleryViewModel
    }

    private func makeDevice(_ name: String, server: SharingServer) -> Device {
        let suite = "shared-metadata-\(name)-\(UUID().uuidString)"
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        let store = GalleryLibraryStore(baseURL: baseURL, username: "alice", defaults: defaults, directory: directory.appendingPathComponent(name))
        store.setRoots(["/Movies", "/TV"])
        store.prefersEnglishMetadata = true
        return Device(store: store, viewModel: GalleryViewModel(
            api: server, store: store, progressStore: PlaybackProgressStore(defaults: defaults), recentItemsStore: RecentItemsStore(defaults: defaults),
            baseURL: baseURL, username: "alice", tmdbAPIKey: "key", tmdbSession: TMDBStub.session(),
            responseCache: TMDBResponseCache(directory: directory.appendingPathComponent(name + "-tmdb"))
        ))
    }

    private func makeServer() async -> SharingServer {
        let server = SharingServer()
        await GalleryFixtures.populate(server.library)
        return server
    }

    private func waitUntil(_ what: String = "condition", _ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0 ..< 500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    private func openAndMatch(_ device: Device, file: StaticString = #filePath, line: UInt = #line) async {
        device.viewModel.onAppear()
        await waitUntil("three matched titles", { device.viewModel.phase == .ready && device.viewModel.shelves.movies.count == 2 && device.viewModel.shelves.shows.count == 1 && device.viewModel.matchProgress == nil }, file: file, line: line)
    }

    func testASecondDeviceTakesEveryMatchFromTheServerWithoutTMDB() async throws {
        let server = await makeServer()
        let first = makeDevice("tv", server: server)
        await openAndMatch(first)
        XCTAssertGreaterThan(TMDBStub.count("/search/"), 0)
        await waitUntil("the upload") { await server.keys(ofKind: "match.v2").count == 3 }
        _ = await first.viewModel.movieDetail(157_336)
        await waitUntil("the details") { await server.keys(ofKind: "movie.v1").count == 1 }

        // Like the Apple TV on a network where TMDB's API is blocked.
        TMDBStub.state.isReachable = false
        TMDBStub.state.requests = []
        let second = makeDevice("phone", server: server)
        await openAndMatch(second)
        XCTAssertEqual(second.viewModel.shelves.movies.compactMap(\.posterPath).sorted(), ["/a.jpg", "/i.jpg"])
        await waitUntil("genres") { second.viewModel.genreName(878) == "Science Fiction" }
        let detail = await second.viewModel.movieDetail(157_336)
        XCTAssertEqual(detail?.runtime, 169)
        XCTAssertEqual(detail?.credits?.cast?.map(\.name), ["Matthew McConaughey"])
        XCTAssertEqual(detail?.credits?.crew?.map(\.name), ["Christopher Nolan"])
        XCTAssertEqual(detail?.images?.preferredLogo(language: "en-US"), "/logo.png")
        XCTAssertEqual(detail?.images?.logos?.count, 1)
        XCTAssertEqual(detail?.releaseDates?.results.map(\.iso31661), ["US"])
        XCTAssertEqual(TMDBStub.state.requests, [], "Everything came from the server")

        // They are on the device too, so the next launch shows them at once.
        await second.store.database.flush()
        let kept = await second.store.database.loadMatches(language: "en-US")
        XCTAssertEqual(kept.count, 3)
        XCTAssertTrue(kept.values.allSatisfy { $0.revision != nil })
    }

    func testMatchesFromBeforeTheServerKeptThemAreSentUpAndNotLookedUpAgain() async throws {
        let server = await makeServer()
        let device = makeDevice("tv", server: server)
        device.store.database.saveMatches([
            interstellar: GalleryMatch(tmdbID: 157_336, title: "Interstellar", genreIDs: [878], date: "2014-11-05", matchedAt: Date()),
            arrival: GalleryMatch(tmdbID: 329_865, title: "Arrival", genreIDs: [], date: "2016-11-10", matchedAt: Date()),
            dark: GalleryMatch(tmdbID: 70_523, title: "Dark", genreIDs: [], date: "2017-12-01", matchedAt: Date())
        ], language: "en-US")
        await openAndMatch(device)
        await waitUntil("the upload") { await server.keys(ofKind: "match.v2").count == 3 }
        XCTAssertEqual(TMDBStub.count("/search/"), 0)
    }

    func testAMatchPickedOnOneDeviceReachesTheOtherAndItsOpenPage() async throws {
        let server = await makeServer()
        let tv = makeDevice("tv", server: server)
        await openAndMatch(tv)
        await waitUntil("the upload") { await server.keys(ofKind: "match.v2").count == 3 }
        let phone = makeDevice("phone", server: server)
        await openAndMatch(phone)

        let old = GalleryTitle.show("show:70523")
        phone.viewModel.path = [.title(old, focusPath: "/TV/Dark/Season 1/Dark.S01E02.mkv")]
        tv.viewModel.path = [.title(old)]
        tv.viewModel.focus(old)
        let candidate = GalleryCandidate(show: TMDBShowResult(id: 999, name: "Dark (Other)", originalName: "Dark", overview: nil, posterPath: "/o.jpg", backdropPath: nil, genreIds: [], firstAirDate: "2020-01-01", voteAverage: nil, voteCount: 1, popularity: nil))
        let match = GalleryMatch(tmdbID: 999, title: "Dark (Other)", posterPath: "/o.jpg", genreIDs: [], date: "2020-01-01", matchedAt: Date())
        _ = await tv.viewModel.apply(GalleryMatchProposal(candidate: candidate, match: match, fileTitle: "Dark", year: 2020, plan: GalleryRenamePlan()), to: old, renaming: false)
        XCTAssertEqual(tv.viewModel.path, [.title(.show("show:999"))], "The open page follows its title")
        XCTAssertEqual(tv.viewModel.spotlight.content?.title, "Dark (Other)", "So does the header behind it")
        XCTAssertEqual(tv.viewModel.takeMovedTitle(), .show("show:999"), "And focus, on the way back")
        XCTAssertNil(tv.viewModel.takeMovedTitle(), "Only once")
        await waitUntil("the pick") { await server.match(self.dark)?.tmdbID == 999 }

        phone.viewModel.updateLibrary()
        await waitUntil("the pick on the phone") { phone.viewModel.shelves.shows.map(\.tmdbID) == [999] }
        XCTAssertEqual(phone.viewModel.path, [.title(.show("show:999"), focusPath: "/TV/Dark/Season 1/Dark.S01E02.mkv")])
    }

    func testRenamingWhileMatchingKeepsTheOpenPage() async throws {
        let server = await makeServer()
        let device = makeDevice("tv", server: server)
        await openAndMatch(device)
        let old = GalleryTitle.movie("movie:329865")
        let path = try XCTUnwrap(device.viewModel.paths(for: old).first)
        device.viewModel.path = [.title(old, focusPath: path)]
        let candidate = GalleryCandidate(movie: TMDBMovieResult(id: 5, title: "Other Film", originalTitle: "Other Film", overview: nil, posterPath: nil, backdropPath: nil, genreIds: [], releaseDate: "2016-01-01", voteAverage: nil, voteCount: 1, popularity: nil))
        let match = GalleryMatch(tmdbID: 5, title: "Other Film", genreIDs: [], date: "2016-01-01", matchedAt: Date())
        let folder = AListPath.parent(of: path)
        let plan = GalleryRenamer.plan(videos: device.viewModel.videos(for: old), title: "Other Film", year: 2016, folderContents: [folder: await server.library.names(in: folder)])
        let outcome = await device.viewModel.apply(GalleryMatchProposal(candidate: candidate, match: match, fileTitle: "Other Film", year: 2016, plan: plan), to: old, renaming: true)
        let renamed = try XCTUnwrap(outcome.renamed.first?.newPath)
        XCTAssertEqual(device.viewModel.path, [.title(.movie("movie:5"), focusPath: renamed)])
    }

    func testCleaningUpOnOneDeviceClearsTheServerAndTheOthersLookUpAfresh() async throws {
        let server = await makeServer()
        let tv = makeDevice("tv", server: server)
        await openAndMatch(tv)
        await waitUntil("the upload") { await server.keys(ofKind: "match.v2").count == 3 }
        let phone = makeDevice("phone", server: server)
        await openAndMatch(phone)

        // TMDB fixed the poster since; both devices have the old answer cached.
        TMDBStub.state.bodies["/3/search/movie?Arrival"] = TMDBStub.state.bodies["/3/search/movie?Arrival"]?.replacingOccurrences(of: "/a.jpg", with: "/new.jpg")
        tv.viewModel.cleanUpAndRefreshMetadata()
        await waitUntil("the new poster") { tv.viewModel.shelves.movies.contains { $0.posterPath == "/new.jpg" } }
        await waitUntil("the new upload") { await server.match(self.arrival)?.posterPath == "/new.jpg" }

        phone.viewModel.updateLibrary()
        await waitUntil("the new poster on the phone") { phone.viewModel.shelves.movies.contains { $0.posterPath == "/new.jpg" } }
    }

    func testTitlesClearedElsewhereStayOnTheShelvesUntilTheyAreLookedUpAgain() async throws {
        let server = await makeServer()
        let device = makeDevice("tv", server: server)
        await openAndMatch(device)
        await waitUntil("the upload") { await server.keys(ofKind: "match.v2").count == 3 }
        try await server.clearSharedMetadata()

        TMDBStub.state.isReachable = false
        device.viewModel.updateLibrary()
        await waitUntil("the failed lookups") { device.viewModel.metadataIssue != nil && device.viewModel.matchProgress == nil }
        XCTAssertEqual(device.viewModel.shelves.movies.count, 2)
        let left = await server.keys(ofKind: "match.v2")
        XCTAssertEqual(left, [], "Matches the viewer removed don't come back from another device")

        TMDBStub.state.isReachable = true
        device.viewModel.updateLibrary()
        await waitUntil("the lookups") { await server.keys(ofKind: "match.v2").count == 3 }
    }

    func testCleanUpChangesNothingWhenTheServerRefuses() async throws {
        let server = await makeServer()
        let device = makeDevice("tv", server: server)
        await openAndMatch(device)
        await waitUntil("the upload") { await server.keys(ofKind: "match.v2").count == 3 }
        let requests = TMDBStub.count("/search/")

        await server.setSupport(.readerOnly)
        device.viewModel.cleanUpAndRefreshMetadata()
        await waitUntil("the reason") { device.viewModel.refreshNotice?.contains("administrator") == true }
        await waitUntil("the shelves") { device.viewModel.shelves.movies.count == 2 }
        XCTAssertEqual(TMDBStub.count("/search/"), requests)
        let left = await server.keys(ofKind: "match.v2")
        XCTAssertEqual(left.count, 3)
    }

    func testAStockServerLeavesMetadataOnTheDevice() async throws {
        let server = await makeServer()
        await server.setSupport(.none)
        let device = makeDevice("tv", server: server)
        await openAndMatch(device)
        let detail = await device.viewModel.movieDetail(157_336)
        XCTAssertEqual(detail?.runtime, 169)
        await device.store.database.flush()
        let kept = await device.store.database.loadMatches(language: "en-US")
        XCTAssertEqual(kept.count, 3)

        let genres = TMDBStub.count("/genre/")
        device.viewModel.cleanUpAndRefreshMetadata()
        await waitUntil("a fresh start") { TMDBStub.count("/genre/") > genres }
        await waitUntil("the shelves") { device.viewModel.shelves.movies.count == 2 && device.viewModel.matchProgress == nil }

        // Once the server is updated, they go up with the next sync.
        await server.setSupport(.full)
        device.viewModel.updateLibrary()
        await waitUntil("the upload") { await server.keys(ofKind: "match.v2").count == 3 }
    }

    func testOldDetailsAreShownAndRenewedForNextTime() async throws {
        let server = await makeServer()
        let first = makeDevice("tv", server: server)
        await openAndMatch(first)
        _ = await first.viewModel.movieDetail(157_336)
        let key = "movie.v1/en-US/157336"
        await waitUntil("the details") { await server.stored[key] != nil }
        await server.age(key, by: 30 * 86_400)
        let old = await server.stored[key]?.revision ?? 0

        TMDBStub.state.bodies["/3/movie/157336"] = #"{"id":157336,"title":"Interstellar","runtime":170}"#
        let second = makeDevice("phone", server: server)
        await openAndMatch(second)
        let shown = await second.viewModel.movieDetail(157_336)
        XCTAssertEqual(shown?.runtime, 169)
        await waitUntil("the renewal") { await (server.stored[key]?.revision ?? 0) > old }
    }

    func testSupersedesPrefersHitsThenTheLaterAnswer() {
        func match(_ id: Int?, _ age: TimeInterval) -> GalleryMatch { GalleryMatch(tmdbID: id, genreIDs: [], matchedAt: Date(timeIntervalSince1970: 1_000 + age)) }
        XCTAssertTrue(match(1, 0).supersedes(match(nil, 5)))
        XCTAssertFalse(match(nil, 5).supersedes(match(1, 0)))
        XCTAssertTrue(match(1, 5).supersedes(match(2, 0)))
        XCTAssertFalse(match(1, 0).supersedes(match(2, 5)))
        XCTAssertFalse(match(1, 5).supersedes(match(1, 0)), "The same answer isn't sent again")
        XCTAssertFalse(match(nil, 5).supersedes(match(nil, 0)))
    }
}
