import XCTest
@testable import AListTV

final class OnlineSubtitleClientTests: XCTestCase {
    private var client: OnlineSubtitleClient!
    private var waits: Waits!

    /// Records the waits asked for; the third one ends the test's call.
    private final class Waits: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: [Int] = []
        var all: [Int] { lock.withLock { seconds } }
        func add(_ value: Int) throws {
            try lock.withLock {
                seconds.append(value)
                if seconds.count > 2 { throw CancellationError() }
            }
        }
    }

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleURLProtocol.self]
        waits = Waits()
        client = OnlineSubtitleClient(session: URLSession(configuration: configuration), assrtQuota: AssrtQuota(), sleep: { [waits] in try waits!.add($0) })
    }

    override func tearDown() {
        SubtitleURLProtocol.handler = nil
        super.tearDown()
    }

    func testQueryReadsTheEpisodeAndTitleFromVideoNames() {
        XCTAssertEqual(OnlineSubtitleQuery.text(forPath: "/TV/Dark/Dark.S01E03.1080p.mkv"), "Dark S01E03")
        XCTAssertEqual(OnlineSubtitleQuery.text(forPath: "/Movies/Interstellar.2014.1080p.BluRay.mkv"), "Interstellar 2014")
        let query = OnlineSubtitleQuery(text: " Dark S01E03 ", languages: ["en"])
        XCTAssertEqual(query.title, "Dark")
        XCTAssertEqual(query.season, 1)
        XCTAssertEqual(query.episode, 3)
        XCTAssertNil(OnlineSubtitleQuery(text: "Interstellar 2014", languages: ["en"]).episode)
    }

    func testOpenSubtitlesSearchSendsLanguagesAndEpisode() async throws {
        SubtitleURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.opensubtitles.com/api/v1/subtitles?episode_number=3&languages=en%2Czh-cn&query=the+wire&season_number=1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Api-Key"), "key")
            return (200, #"{"data":[{"id":"9","attributes":{"language":"zh-CN","download_count":42,"release":"The.Wire.S01E03","files":[{"file_id":77,"file_name":"The.Wire.S01E03"}]}},{"id":"10","attributes":{"files":[]}}]}"#)
        }
        let results = try await client.search(OnlineSubtitleQuery(text: "The Wire S01E03", languages: ["zh-cn", "en"]), service: .openSubtitles, access: .key("key"))
        XCTAssertEqual(results, [OnlineSubtitle(reference: .openSubtitles(fileID: 77), title: "The.Wire.S01E03", language: "Chinese (Simplified)", format: "SRT", downloads: 42)])
    }

    func testOpenSubtitlesDownloadFollowsTheLinkWithoutTheKey() async throws {
        SubtitleURLProtocol.handler = { request in
            if request.url?.path == "/api/v1/download" {
                XCTAssertEqual(request.httpMethod, "POST")
                return (200, #"{"link":"https://files.example/a.srt","file_name":"Wire.srt","remaining":4}"#)
            }
            XCTAssertEqual(request.url?.absoluteString, "https://files.example/a.srt")
            XCTAssertNil(request.value(forHTTPHeaderField: "Api-Key"))
            return (200, "1\n00:00:01,000 --> 00:00:02,000\nHi")
        }
        let subtitle = OnlineSubtitle(reference: .openSubtitles(fileID: 77), title: "x", language: "English", format: "SRT", downloads: nil)
        let file = try await client.download(subtitle, access: .key("key"))
        XCTAssertEqual(file.name, "Wire.srt")
        XCTAssertTrue(String(decoding: file.data, as: UTF8.self).hasSuffix("Hi"))
    }

    func testServerAccessCallsAListWithoutAnyServiceKey() async throws {
        SubtitleURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "login")
            XCTAssertNil(request.value(forHTTPHeaderField: "Api-Key"))
            switch request.url?.absoluteString {
            case "https://nas.example/alist/api/subtitles/services":
                return (200, #"{"code":200,"message":"success","data":{"services":["opensubtitles","assrt","new-one"]}}"#)
            case "https://nas.example/alist/api/subtitles/assrt/sub/search?filelist=1&q=Dark+%E6%9A%97":
                return (200, #"{"code":200,"message":"success","data":{"status":200,"body":"{\"status\":0,\"sub\":{\"subs\":[{\"id\":4,\"videoname\":\"Dark\",\"filelist\":[{\"f\":\"Dark.ass\"}]}]}}"}}"#)
            case "https://nas.example/alist/api/subtitles/opensubtitles/subtitles?languages=en&query=dark+%E6%9A%97":
                return (200, #"{"code":200,"message":"success","data":{"status":403,"body":"{}"}}"#)
            default:
                XCTFail("unexpected \(request.url?.absoluteString ?? "")")
                return (404, "")
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleURLProtocol.self]
        let server = AListClient(baseURL: URL(string: "https://nas.example/alist")!, clientID: "c", tokenProvider: { "login" }, session: URLSession(configuration: configuration))
        let services = try await server.subtitleServices()
        XCTAssertEqual(services, [.openSubtitles, .assrt])
        let query = OnlineSubtitleQuery(text: "Dark 暗", languages: ["en"])
        let results = try await client.search(query, service: .assrt, access: .server(server))
        XCTAssertEqual(results.map(\.title), ["Dark.ass"])
        // A key the service rejects isn't an expired AList login.
        await assertError(.invalidKey(.openSubtitles)) { _ = try await self.client.search(query, service: .openSubtitles, access: .server(server)) }
    }

    func testErrorsNameTheirCause() async {
        let query = OnlineSubtitleQuery(text: "Dark", languages: ["en"])
        SubtitleURLProtocol.handler = { _ in (401, "{}") }
        await assertError(.invalidKey(.openSubtitles)) { _ = try await self.client.search(query, service: .openSubtitles, access: .key("bad")) }
        SubtitleURLProtocol.handler = { _ in (406, #"{"message":"You have downloaded your allowed 5 subtitles"}"#) }
        let subtitle = OnlineSubtitle(reference: .openSubtitles(fileID: 1), title: "x", language: "", format: nil, downloads: nil)
        await assertError(.limitReached(.openSubtitles, message: "You have downloaded your allowed 5 subtitles")) { _ = try await self.client.download(subtitle, access: .key("k")) }
        // The body the live service returns for a wrong token.
        SubtitleURLProtocol.handler = { _ in (400, #"{"status":20001,"errmsg":"invalid token"}"#) }
        await assertError(.invalidKey(.assrt)) { _ = try await self.client.search(query, service: .assrt, access: .key("bad")) }
    }

    func testWaitsForRoomInTheServersQuotaInsteadOfFailing() async throws {
        let calls = Waits()
        SubtitleURLProtocol.handler = { _ in
            try? calls.add(1)
            return (200, calls.all.count == 1
                ? #"{"code":200,"message":"success","data":{"status":429,"body":"","retry_after":31}}"#
                : #"{"code":200,"message":"success","data":{"status":200,"body":"{\"status\":0,\"sub\":{\"subs\":[{\"id\":4,\"videoname\":\"Dark\"}]}}"}}"#)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleURLProtocol.self]
        let server = AListClient(baseURL: URL(string: "https://nas.example")!, clientID: "c", tokenProvider: { "login" }, session: URLSession(configuration: configuration))
        let results = try await client.search(OnlineSubtitleQuery(text: "Dark", languages: ["en"]), service: .assrt, access: .server(server))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(waits.all, [31])
    }

    func testServerFetchesAssrtFilesItself() async throws {
        SubtitleURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://nas.example/api/subtitles/assrt/file?file=Dark+S01E03.ass&id=7")
            return (200, #"{"code":200,"message":"success","data":{"status":200,"body":"","name":"Dark S01E03.ass","file":"1tA="}}"#)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleURLProtocol.self]
        let server = AListClient(baseURL: URL(string: "https://nas.example")!, clientID: "c", tokenProvider: { "login" }, session: URLSession(configuration: configuration))
        let subtitle = OnlineSubtitle(reference: .assrt(id: 7, file: "Dark S01E03.ass"), title: "x", language: "", format: "ASS", downloads: nil)
        let file = try await client.download(subtitle, access: .server(server))
        XCTAssertEqual(file, SubtitleFile(name: "Dark S01E03.ass", data: Data([0xD6, 0xD0])), "bytes in any encoding arrive unchanged")
        SubtitleURLProtocol.handler = { _ in (200, #"{"code":422,"message":"no readable subtitle file","data":null}"#) }
        await assertError(.unsupportedFile) { _ = try await self.client.download(subtitle, access: .server(server)) }
    }

    func testAssrtListsMatchingTitlesFirstAndSkipsHopelessQueries() async throws {
        SubtitleURLProtocol.handler = { _ in
            (200, #"{"status":0,"sub":{"subs":[{"id":1,"videoname":"The.Darkest.Hour.S01E03"},{"id":2,"videoname":"Dark.S01E03.1080p"},{"id":3,"native_name":"暗黑/Dark"}]}}"#)
        }
        let results = try await client.search(OnlineSubtitleQuery(text: "Dark S01E03", languages: ["en"]), service: .assrt, access: .key("k"))
        XCTAssertEqual(results.map(\.id), ["assrt.2.", "assrt.3.", "assrt.1."])
        SubtitleURLProtocol.handler = { _ in
            XCTFail("spent a call on a query Assrt refuses")
            return (200, "{}")
        }
        await assertError(.queryTooShort) { _ = try await self.client.search(OnlineSubtitleQuery(text: "Up", languages: ["en"]), service: .assrt, access: .key("k")) }
        SubtitleURLProtocol.handler = { _ in (200, #"{"status":0,"sub":{"subs":{}}}"#) }
        let none = try await client.search(OnlineSubtitleQuery(text: "zzqxj", languages: ["en"]), service: .assrt, access: .key("k"))
        XCTAssertTrue(none.isEmpty)
    }

    func testAssrtFilesShowTheirOwnLanguage() async throws {
        SubtitleURLProtocol.handler = { _ in
            (200, #"{"status":0,"sub":{"subs":[{"id":1,"videoname":"Emily","lang":{"langlist":{"langchs":true,"langcht":true,"langdou":true,"langeng":true}},"filelist":[{"f":"Emily.chs.ass"},{"f":"Emily.cht.ass","s":"7KB"},{"f":"Emily.cht&eng.ass","s":"10KB"},{"f":"Emily.kor.srt"},{"f":"Emily.srt"}]}]}}"#)
        }
        let results = try await client.search(OnlineSubtitleQuery(text: "Emily", languages: ["zh-tw"]), service: .assrt, access: .key("k"))
        XCTAssertEqual(results.map(\.title), ["Emily.cht.ass", "Emily.cht&eng.ass", "Emily.srt"])
        XCTAssertEqual(results.map(\.language).prefix(2), ["Chinese (Traditional)", "Chinese (Traditional), English"])
        XCTAssertEqual(results.map(\.bytes), [7_168, 10_240, nil])
        XCTAssertEqual(results.map(\.isBilingual), [false, true, false])
        XCTAssertEqual(OnlineSubtitleClient.fileLanguages(in: "S01/The.English.Patient.WEB-SC.H264-GRP.srt"), [])
        XCTAssertEqual(OnlineSubtitleClient.fileLanguages(in: "狂飙.E01.简英.ass"), ["zh-cn", "en"])
    }

    func testATypedAssrtTokenStaysWithinFiveCallsAMinute() async throws {
        let calls = Waits()
        SubtitleURLProtocol.handler = { _ in
            try? calls.add(1)
            return (200, #"{"status":0,"sub":{"subs":[]}}"#)
        }
        // Reopening and changing languages repeat the same search.
        for language in ["en", "ja", "ko", "en"] {
            _ = try await client.search(OnlineSubtitleQuery(text: "Dark", languages: [language]), service: .assrt, access: .key("k"))
        }
        XCTAssertEqual(calls.all.count, 1)

        let quota = AssrtQuota()
        let start = Date()
        for _ in 0..<3 { let wait = await quota.take(isSearch: true, now: start); XCTAssertNil(wait) }
        let search = await quota.take(isSearch: true, now: start.addingTimeInterval(10))
        XCTAssertEqual(search, 52)
        let download = await quota.take(isSearch: false, now: start.addingTimeInterval(10))
        XCTAssertNil(download, "a download still fits")
        let fifth = await quota.take(isSearch: false, now: start.addingTimeInterval(10))
        XCTAssertEqual(fifth, 52)
        let later = await quota.take(isSearch: true, now: start.addingTimeInterval(62))
        XCTAssertNil(later)
    }

    func testAssrtSearchKeepsTheEpisodesTextFilesInChosenLanguages() async throws {
        SubtitleURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
            XCTAssertEqual(request.url?.absoluteString, "https://api.assrt.net/v1/sub/search?filelist=1&q=Dark+S01E03")
            return (200, #"""
            {"status":0,"sub":{"subs":[
              {"id":1,"videoname":"Dark.S01","lang":{"langlist":{"langchs":true,"langdou":true},"desc":"简 双语"},
               "filelist":[{"f":"Dark.S01E03.chs.ass"},{"f":"Dark.S01E04.chs.ass"},{"f":"Dark.S01E03.idx"},{"f":"extra.srt"}]},
              {"id":2,"videoname":"Dark.S01E03","lang":{"langlist":{"langkor":true}},"filelist":[{"f":"Dark.S01E03.kor.srt"}]},
              {"id":3,"videoname":"Dark.S01E03","subtype":"VobSub","lang":{"langlist":[]}},
              {"id":4,"native_name":"Dark 3","subtype":"Subrip(srt)"}
            ]}}
            """#)
        }
        let results = try await client.search(OnlineSubtitleQuery(text: "Dark S01E03", languages: ["zh-cn"]), service: .assrt, access: .key("token"))
        XCTAssertEqual(results.map(\.title), ["Dark.S01E03.chs.ass", "extra.srt", "Dark 3"])
        XCTAssertEqual(results[0].format, "ASS")
        XCTAssertEqual(results[0].language, "Chinese (Simplified)")
    }

    func testAssrtFallsBackToTheTitleForSeasonUploads() async throws {
        SubtitleURLProtocol.handler = { request in
            let query = request.url?.query ?? ""
            if query.contains("S01E03") { return (200, #"{"status":0,"sub":{"subs":{}}}"#) }
            XCTAssertTrue(query.hasSuffix("q=Dark"))
            return (200, #"{"status":0,"sub":{"subs":[{"id":5,"videoname":"Dark S1","filelist":[{"f":"第3集.srt"},{"f":"第4集.srt"}]}]}}"#)
        }
        let results = try await client.search(OnlineSubtitleQuery(text: "Dark S01E03", languages: ["zh-cn"]), service: .assrt, access: .key("token"))
        XCTAssertEqual(results.map(\.title), ["第3集.srt"])
    }

    func testAssrtDownloadUsesHTTPSAndRefusesArchives() async throws {
        SubtitleURLProtocol.handler = { request in
            if request.url?.host == "api.assrt.net" {
                return (200, #"{"status":0,"sub":{"subs":[{"id":5,"filename":"a.rar","url":"http://file0.assrt.net/a.rar","filelist":[{"f":"洛东江.srt","url":"http://file0.assrt.net/onthefly/5/洛东江 1.srt?_=1&-=ab"}]}]}}"#)
            }
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.query, "_=1&-=ab")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (200, "subtitle")
        }
        func subtitle(_ file: String?) -> OnlineSubtitle { OnlineSubtitle(reference: .assrt(id: 5, file: file), title: "x", language: "", format: nil, downloads: nil) }
        let file = try await client.download(subtitle("洛东江.srt"), access: .key("token"))
        XCTAssertEqual(file, SubtitleFile(name: "洛东江.srt", data: Data("subtitle".utf8)))
        await assertError(.unsupportedFile) { _ = try await self.client.download(subtitle("gone.srt"), access: .key("token")) }
    }

    private func assertError(_ expected: OnlineSubtitleError, _ body: () async throws -> Void, line: UInt = #line) async {
        do { try await body(); XCTFail("Expected \(expected)", line: line) }
        catch { XCTAssertEqual(error as? OnlineSubtitleError, expected, line: line) }
    }
}

private final class SubtitleURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let (status, body) = Self.handler?(request), let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
