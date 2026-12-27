import Foundation

enum OnlineSubtitleService: String, CaseIterable, Identifiable, Sendable {
    case openSubtitles
    case assrt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openSubtitles: "OpenSubtitles"
        case .assrt: "Assrt"
        }
    }

    /// The service's name in the AList server's subtitle API.
    var serverName: String { rawValue.lowercased() }

    init?(serverName: String) {
        guard let service = Self.allCases.first(where: { $0.serverName == serverName }) else { return nil }
        self = service
    }

    var keyName: String {
        switch self {
        case .openSubtitles: "API key"
        case .assrt: "API token"
        }
    }

    /// Where a viewer gets a key of their own.
    var keyHelp: String {
        switch self {
        case .openSubtitles: "Every language. Free key: opensubtitles.com › Profile › API Consumers"
        case .assrt: "Best for Chinese, with SRT and ASS files. Free token: assrt.net › user panel"
        }
    }

    /// The key's name in `Subtitles.local.plist`, and its environment variable.
    fileprivate var plistKey: String {
        switch self {
        case .openSubtitles: "OpenSubtitlesAPIKey"
        case .assrt: "AssrtToken"
        }
    }

    fileprivate var environmentKey: String {
        switch self {
        case .openSubtitles: "OPENSUBTITLES_API_KEY"
        case .assrt: "ASSRT_TOKEN"
        }
    }
}

/// A service's own answer. `retryAfter` is set when the call wasn't made
/// because the service's quota has no room for that many seconds.
struct SubtitleServiceReply: Sendable {
    var data = Data()
    var status = 429
    var retryAfter: Int?
    /// Set when the server fetched the subtitle file itself.
    var file: SubtitleFile?
}

/// Keeps a key typed on this device within Assrt's 5 calls a minute (4 here, as
/// Assrt sometimes refuses the fifth), as the
/// AList server does for its own key: repeated searches are answered from
/// memory, and one call is left free for a download.
actor AssrtQuota {
    static let shared = AssrtQuota()
    private static let window: TimeInterval = 62
    private var calls: [Date] = []
    private var searches: [String: (data: Data, date: Date)] = [:]

    /// Claims a call, or returns the seconds until one is free.
    func take(isSearch: Bool, now: Date = Date()) -> Int? {
        calls.removeAll { now.timeIntervalSince($0) >= Self.window }
        let limit = isSearch ? 3 : 4
        guard calls.count >= limit else {
            calls.append(now)
            return nil
        }
        return max(1, Int((Self.window - now.timeIntervalSince(calls[calls.count - limit])).rounded(.up)))
    }

    func savedSearch(_ key: String, now: Date = Date()) -> Data? {
        guard let saved = searches[key], now.timeIntervalSince(saved.date) < 3600 else { return nil }
        return saved.data
    }

    func saveSearch(_ data: Data, for key: String, now: Date = Date()) {
        if searches.count >= 30, let oldest = searches.min(by: { $0.value.date < $1.value.date })?.key { searches[oldest] = nil }
        searches[key] = (data, now)
    }
}

/// Makes a service's API calls with a key the viewer's AList server keeps, so
/// one key serves every device and never leaves the server.
protocol SubtitleGateway: Sendable {
    /// The services the server has a key for.
    func subtitleServices() async throws -> [OnlineSubtitleService]
    func callSubtitleService(_ service: OnlineSubtitleService, path: String, percentEncodedQuery: String?, body: Data?) async throws -> SubtitleServiceReply
}

enum SubtitleServiceAccess: Sendable {
    case key(String)
    case server(any SubtitleGateway)
}

/// Service keys: one typed in the app (kept in the Keychain) wins over one
/// built into it from the git-ignored `Subtitles.local.plist`.
struct SubtitleServiceKeys: Sendable {
    private let store: @Sendable (OnlineSubtitleService) -> any CredentialStore
    private let builtIn: [OnlineSubtitleService: String]

    init(
        store: @escaping @Sendable (OnlineSubtitleService) -> any CredentialStore = {
            KeychainCredentialStore(service: "com.alist.tv.subtitle-services", account: $0.rawValue)
        },
        builtIn: [OnlineSubtitleService: String] = SubtitleServiceKeys.bundled()
    ) {
        self.store = store
        self.builtIn = builtIn
    }

    func typedKey(for service: OnlineSubtitleService) -> String? {
        guard let saved = try? store(service).loadToken(), !saved.isEmpty else { return nil }
        return saved
    }

    func key(for service: OnlineSubtitleService) -> String? { typedKey(for: service) ?? builtIn[service] }

    /// Saves a typed key; an empty one goes back to the built-in key, if any.
    func save(_ key: String, for service: OnlineSubtitleService) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { try store(service).deleteToken() } else { try store(service).saveToken(key) }
    }

    static func bundled(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> [OnlineSubtitleService: String] {
        var plist: [String: Any] = [:]
        if let url = bundle.url(forResource: "Subtitles.local", withExtension: "plist"), let data = try? Data(contentsOf: url) {
            plist = (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) ?? [:]
        }
        var keys: [OnlineSubtitleService: String] = [:]
        for service in OnlineSubtitleService.allCases {
            let value = (environment[service.environmentKey] ?? plist[service.plistKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value, !value.isEmpty { keys[service] = value }
        }
        return keys
    }
}

/// What to look for: a title, with the episode when the text carries one.
struct OnlineSubtitleQuery: Equatable, Sendable {
    let text: String
    let title: String
    let season: Int?
    let episode: Int?
    let languages: [String]

    init(text: String, languages: [String]) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = text
        self.languages = languages
        if let match = text.firstMatch(of: /(?i)\bS(\d{1,2})\s?E(\d{1,4})\b/) {
            let title = String(text[..<match.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            self.title = title.isEmpty ? text : title
            season = Int(match.1)
            episode = Int(match.2)
        } else {
            title = text
            season = nil
            episode = nil
        }
    }

    /// The search text for a video, from its file and folder names.
    static func text(forPath path: String) -> String {
        let media = MediaNameParser.parse(path: path)
        if let episode = media.episode { return media.title + String(format: " S%02dE%02d", media.season ?? 1, episode) }
        return media.year.map { "\(media.title) \($0)" } ?? media.title
    }
}

struct OnlineSubtitle: Identifiable, Equatable, Sendable {
    enum Reference: Equatable, Sendable {
        case openSubtitles(fileID: Int)
        /// `file` is one file of an uploaded archive; nil for a plain upload.
        case assrt(id: Int, file: String?)
    }

    let reference: Reference
    let title: String
    let language: String
    /// "SRT" or "ASS", when the service says.
    let format: String?
    let downloads: Int?
    /// The file's size, when the service says.
    var bytes: Int?
    var isBilingual = false
    /// Set by the search, which knows how long the video is.
    var looksIncomplete = false

    var service: OnlineSubtitleService {
        switch reference {
        case .openSubtitles: .openSubtitles
        case .assrt: .assrt
        }
    }

    var id: String {
        switch reference {
        case let .openSubtitles(fileID): "opensubtitles.\(fileID)"
        case let .assrt(id, file): "assrt.\(id).\(file ?? "")"
        }
    }

    var detail: String {
        [looksIncomplete ? "May be incomplete" : nil, language, format, service.title, downloads.map { "\($0.formatted()) downloads" }].compactMap { $0 }.joined(separator: " · ")
    }
}

struct SubtitleFile: Equatable, Sendable {
    let name: String
    let data: Data
}

enum OnlineSubtitleError: LocalizedError, Equatable {
    case missingKey(OnlineSubtitleService)
    case invalidKey(OnlineSubtitleService)
    case limitReached(OnlineSubtitleService, message: String?)
    case queryTooShort
    case unsupportedFile
    case unavailable(OnlineSubtitleService)

    var errorDescription: String? {
        switch self {
        case let .missingKey(service): "Add an \(service.title) \(service.keyName) first."
        case let .invalidKey(service): "\(service.title) didn't accept the \(service.keyName)."
        case let .limitReached(service, message): message ?? "\(service.title)'s limit is reached. Try again later."
        case .queryTooShort: "Type a longer title."
        case .unsupportedFile: "This one has no SRT or ASS file that can be read. Try another."
        case let .unavailable(service): "\(service.title) can't be reached right now."
        }
    }
}

protocol OnlineSubtitleProviding: Sendable {
    func search(_ query: OnlineSubtitleQuery, service: OnlineSubtitleService, access: SubtitleServiceAccess) async throws -> [OnlineSubtitle]
    func download(_ subtitle: OnlineSubtitle, access: SubtitleServiceAccess) async throws -> SubtitleFile
}

/// Talks to the OpenSubtitles REST API v1 and the Assrt API v1.
struct OnlineSubtitleClient: OnlineSubtitleProviding {
    static let supportedExtensions: Set<String> = ["srt", "ass", "ssa"]
    private static let maximumBytes = 8 * 1024 * 1024
    private static let userAgent = "Marquee v1.0"

    private let session: URLSession

    private let assrtQuota: AssrtQuota
    private let sleep: @Sendable (Int) async throws -> Void

    init(
        session: URLSession = OnlineSubtitleClient.defaultSession,
        assrtQuota: AssrtQuota = .shared,
        sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.session = session
        self.assrtQuota = assrtQuota
        self.sleep = sleep
    }

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // OpenSubtitles can take many seconds to answer on some networks.
        configuration.timeoutIntervalForRequest = 40
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration)
    }()

    func search(_ query: OnlineSubtitleQuery, service: OnlineSubtitleService, access: SubtitleServiceAccess) async throws -> [OnlineSubtitle] {
        switch service {
        case .openSubtitles: try await searchOpenSubtitles(query, access: access)
        case .assrt: try await searchAssrt(query, access: access)
        }
    }

    func download(_ subtitle: OnlineSubtitle, access: SubtitleServiceAccess) async throws -> SubtitleFile {
        switch subtitle.reference {
        case let .openSubtitles(fileID): try await downloadOpenSubtitles(fileID: fileID, title: subtitle.title, access: access)
        case let .assrt(id, file): try await downloadAssrt(id: id, file: file, access: access)
        }
    }

    // MARK: OpenSubtitles

    private func searchOpenSubtitles(_ query: OnlineSubtitleQuery, access: SubtitleServiceAccess) async throws -> [OnlineSubtitle] {
        // Sorted and lowercase, as the API asks; other forms are redirected.
        var items = [("languages", query.languages.sorted().joined(separator: ",")), ("query", query.title.lowercased())]
        if let episode = query.episode { items.append(("episode_number", String(episode))) }
        if let season = query.season { items.append(("season_number", String(season))) }
        items.sort { $0.0 < $1.0 }
        let json = try await openSubtitlesJSON("subtitles", items: items, access: access)
        return Self.objects(json["data"]).flatMap { item -> [OnlineSubtitle] in
            let attributes = item["attributes"] as? [String: Any] ?? [:]
            return Self.objects(attributes["files"]).compactMap { file in
                guard let fileID = Self.integer(file["file_id"]) else { return nil }
                let title = Self.text(file["file_name"]) ?? Self.text(attributes["release"]) ?? "Subtitle \(fileID)"
                return OnlineSubtitle(
                    reference: .openSubtitles(fileID: fileID),
                    title: title,
                    language: Self.text(attributes["language"]).map(SubtitleLanguage.title(for:)) ?? "Unknown language",
                    format: "SRT",
                    downloads: Self.integer(attributes["download_count"])
                )
            }
        }
    }

    private func downloadOpenSubtitles(fileID: Int, title: String, access: SubtitleServiceAccess) async throws -> SubtitleFile {
        let body = try JSONSerialization.data(withJSONObject: ["file_id": fileID, "sub_format": "srt"] as [String: Any])
        let json = try await openSubtitlesJSON("download", body: body, access: access)
        guard let link = Self.text(json["link"]) else { throw OnlineSubtitleError.unavailable(.openSubtitles) }
        var name = Self.text(json["file_name"]) ?? title
        if (name as NSString).pathExtension.lowercased() != "srt" { name += ".srt" }
        return SubtitleFile(name: name, data: try await file(at: link, service: .openSubtitles))
    }

    private func openSubtitlesJSON(_ path: String, items: [(String, String)] = [], body: Data? = nil, access: SubtitleServiceAccess) async throws -> [String: Any] {
        let reply = try await call(.openSubtitles, path, items: items, body: body, access: access)
        let (data, status) = (reply.data, reply.status)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        switch status {
        case 200..<300:
            guard let json else { throw OnlineSubtitleError.unavailable(.openSubtitles) }
            return json
        case 401, 403: throw OnlineSubtitleError.invalidKey(.openSubtitles)
        case 406: throw OnlineSubtitleError.limitReached(.openSubtitles, message: Self.text(json?["message"]))
        case 429: throw OnlineSubtitleError.limitReached(.openSubtitles, message: nil)
        default: throw OnlineSubtitleError.unavailable(.openSubtitles)
        }
    }

    // MARK: Assrt

    private func searchAssrt(_ query: OnlineSubtitleQuery, access: SubtitleServiceAccess) async throws -> [OnlineSubtitle] {
        // Assrt refuses anything under 3 bytes, but would still count the call.
        guard query.text.utf8.count >= 3 else { throw OnlineSubtitleError.queryTooShort }
        var subs = try await assrtSubs("search", items: [("filelist", "1"), ("q", query.text)], access: access)
        // Whole seasons are often uploaded together, under the title alone.
        if subs.isEmpty, query.episode != nil {
            subs = try await assrtSubs("search", items: [("filelist", "1"), ("q", query.title)], access: access)
        }
        // Assrt also returns loosely related titles; those go last.
        let related = subs.filter { Self.names($0, contain: query.title) }
        let others = subs.filter { !Self.names($0, contain: query.title) }
        return (related + others).flatMap { Self.assrtResults($0, query: query) }
    }

    private static func names(_ sub: [String: Any], contain title: String) -> Bool {
        func words(_ text: String) -> String {
            " " + text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
        }
        // Chinese titles have no spaces to mark where a word ends.
        let isSpaced = title.allSatisfy(\.isASCII)
        let wanted = isSpaced ? words(title) : words(title).trimmingCharacters(in: .whitespaces)
        return (["videoname", "native_name"].compactMap { text(sub[$0]) } + objects(sub["filelist"]).compactMap { text($0["f"]) })
            .contains { words($0).contains(wanted) }
    }

    private static func assrtResults(_ sub: [String: Any], query: OnlineSubtitleQuery) -> [OnlineSubtitle] {
        guard let id = integer(sub["id"]) else { return [] }
        let lang = sub["lang"] as? [String: Any]
        let flags = (lang?["langlist"] as? [String: Any])?.keys.map { $0.lowercased() } ?? []
        guard matchesLanguages(flags: flags, selected: query.languages) else { return [] }
        let language = languageTitle(flags: flags) ?? text(lang?["desc"]) ?? "Unknown language"
        let title = text(sub["videoname"]) ?? text(sub["native_name"]) ?? "Subtitle \(id)"

        let entries = objects(sub["filelist"])
        let listed = entries.compactMap { text($0["f"]) }
        let sizes = Dictionary(entries.compactMap { entry in text(entry["f"]).map { ($0, text(entry["s"]).flatMap(byteCount(of:))) } }, uniquingKeysWith: { first, _ in first })
        guard !listed.isEmpty else {
            // Without a list, the detail lookup on download finds the file.
            // Picture formats such as VobSub have no text to draw.
            let kind = text(sub["subtype"])?.lowercased() ?? ""
            if kind.contains("vobsub") || kind.contains("sup") { return [] }
            return [OnlineSubtitle(reference: .assrt(id: id, file: nil), title: title, language: language, format: nil, downloads: nil)]
        }
        var files = listed.filter { supportedExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        if let episode = query.episode {
            let numbered = files.map { ($0, episodeNumbers(in: $0)) }
            // Files of other episodes go; ones without a number stay.
            files = numbered.filter { _, found in
                guard let found else { return true }
                return found.episode == episode && (found.season == nil || query.season == nil || found.season == query.season)
            }.map(\.0)
        }
        return files.compactMap { file -> OnlineSubtitle? in
            // One upload often holds a file per language; its name says which.
            let codes = fileLanguages(in: file)
            guard codes.isEmpty || matches(codes, selected: query.languages) else { return nil }
            return OnlineSubtitle(
                reference: .assrt(id: id, file: file),
                title: (file as NSString).lastPathComponent,
                language: Self.title(for: codes) ?? language,
                format: (file as NSString).pathExtension.uppercased(),
                downloads: nil,
                bytes: sizes[file] ?? nil,
                isBilingual: codes.count > 1
            )
        }
    }

    /// Reads the sizes Assrt lists, such as "7KB".
    static func byteCount(of size: String) -> Int? {
        guard let match = size.wholeMatch(of: /(?i)\s*(\d+(?:\.\d+)?)\s*(B|KB|MB)\s*/), let value = Double(match.1) else { return nil }
        let unit = switch match.2.uppercased() {
        case "KB": 1024.0
        case "MB": 1024.0 * 1024
        default: 1.0
        }
        return Int(exactly: (value * unit).rounded())
    }

    private static func episodeNumbers(in name: String) -> (season: Int?, episode: Int)? {
        if let match = name.firstMatch(of: /(?i)S(\d{1,2})[ ._-]?E(\d{1,4})/), let episode = Int(match.2) { return (Int(match.1), episode) }
        if let match = name.firstMatch(of: /(?i)\bEP?(\d{1,4})\b/), let episode = Int(match.1) { return (nil, episode) }
        if let match = name.firstMatch(of: /第\s*(\d{1,4})\s*[集话話]/), let episode = Int(match.1) { return (nil, episode) }
        return nil
    }

    private static let assrtLanguages: [String: String] = [
        "langchs": "zh-cn", "langcht": "zh-tw", "langdou": "ze", "langeng": "en", "langkor": "ko", "langjap": "ja", "langjpn": "ja"
    ]

    /// "Bilingual" on Assrt nearly always pairs Chinese with another language.
    /// An upload with no language Marquee knows stays, labelled as described.
    static func matchesLanguages(flags: [String], selected: [String]) -> Bool {
        let codes = Set(flags.compactMap { assrtLanguages[$0] })
        return codes.isEmpty || matches(codes, selected: selected)
    }

    private static func matches(_ codes: Set<String>, selected: [String]) -> Bool {
        if !codes.isDisjoint(with: selected) { return true }
        return codes.contains("ze") && !Set(selected).isDisjoint(with: ["zh-cn", "zh-tw"])
    }

    private static func languageTitle(flags: [String]) -> String? {
        title(for: Set(flags.compactMap { assrtLanguages[$0] }))
    }

    private static let fileLanguageTags: [String: String] = [
        "chs": "zh-cn", "gb": "zh-cn", "sc": "zh-cn", "简体": "zh-cn", "简": "zh-cn", "简中": "zh-cn",
        "cht": "zh-tw", "big5": "zh-tw", "tc": "zh-tw", "繁体": "zh-tw", "繁體": "zh-tw", "繁": "zh-tw", "繁中": "zh-tw",
        "eng": "en", "en": "en", "英文": "en", "英": "en", "jpn": "ja", "jap": "ja", "jp": "ja", "ja": "ja", "日文": "ja", "日": "ja",
        "kor": "ko", "ko": "ko", "韩文": "ko", "韩": "ko", "简英": "zh-cn+en", "繁英": "zh-tw+en", "简日": "zh-cn+ja", "繁日": "zh-tw+ja"
    ]

    /// The languages at the end of a file name, such as "chs&eng" in
    /// "Show.S01E01.chs&eng.ass". Tags are read from the end and stop at the
    /// first other word, so a title's own words aren't taken for one.
    static func fileLanguages(in file: String) -> Set<String> {
        let name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        var codes: Set<String> = []
        for word in name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).reversed() {
            guard let tag = fileLanguageTags[String(word)] else { break }
            codes.formUnion(tag.split(separator: "+").map(String.init))
        }
        return codes
    }

    private static func title(for codes: Set<String>) -> String? {
        let titles = SubtitleLanguage.all.filter { codes.contains($0.code) }.map(\.title)
        return titles.isEmpty ? nil : titles.joined(separator: ", ")
    }

    private func downloadAssrt(id: Int, file: String?, access: SubtitleServiceAccess) async throws -> SubtitleFile {
        // The server also unpacks RAR uploads, which Assrt's own file links can't.
        if case .server = access {
            let items = [("file", file ?? ""), ("id", String(id))]
            guard let file = try await call(.assrt, "file", items: items, access: access).file else { throw OnlineSubtitleError.unavailable(.assrt) }
            return file
        }
        guard let sub = try await assrtSubs("detail", items: [("id", String(id))], access: access).first else {
            throw OnlineSubtitleError.unsupportedFile
        }
        var candidates = Self.objects(sub["filelist"]).compactMap { entry in
            Self.text(entry["f"]).flatMap { name in Self.text(entry["url"]).map { (name: name, url: $0) } }
        }
        if let name = Self.text(sub["filename"]), let url = Self.text(sub["url"]) { candidates.append((name, url)) }
        let match = candidates.first { file == nil ? Self.supportedExtensions.contains(($0.name as NSString).pathExtension.lowercased()) : $0.name == file }
        guard let match else { throw OnlineSubtitleError.unsupportedFile }
        return SubtitleFile(name: (match.name as NSString).lastPathComponent, data: try await self.file(at: match.url, service: .assrt))
    }

    private func assrtSubs(_ endpoint: String, items: [(String, String)], access: SubtitleServiceAccess) async throws -> [[String: Any]] {
        let data = try await call(.assrt, "sub/\(endpoint)", items: items, access: access).data
        try Self.checkAssrtStatus(data)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // With no results, "subs" is {} rather than a list.
        return Self.objects((json?["sub"] as? [String: Any])?["subs"])
    }

    private static func checkAssrtStatus(_ data: Data) throws {
        // Errors carry a status in the body, whatever the HTTP status is.
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let status = integer(json["status"]) else {
            throw OnlineSubtitleError.unavailable(.assrt)
        }
        switch status {
        case 0, 20900: return
        case 1, 20001: throw OnlineSubtitleError.invalidKey(.assrt)
        case 101: throw OnlineSubtitleError.queryTooShort
        case 30900: throw OnlineSubtitleError.limitReached(.assrt, message: nil)
        default: throw OnlineSubtitleError.unavailable(.assrt)
        }
    }

    // MARK: Transport

    /// One API call. When the service's quota is used up it waits for room, so
    /// a busy minute makes a search slower instead of failing it.
    private func call(_ service: OnlineSubtitleService, _ path: String, items: [(String, String)] = [], body: Data? = nil, access: SubtitleServiceAccess) async throws -> SubtitleServiceReply {
        var waited = 0
        while true {
            let reply = try await attempt(service, path, items: items, body: body, access: access)
            guard let wait = reply.retryAfter else { return reply }
            guard waited + wait <= 150 else { throw OnlineSubtitleError.limitReached(service, message: nil) }
            waited += wait
            try await sleep(wait)
        }
    }

    /// Made here with a key, or by the AList server with its own.
    private func attempt(_ service: OnlineSubtitleService, _ path: String, items: [(String, String)] = [], body: Data? = nil, access: SubtitleServiceAccess) async throws -> SubtitleServiceReply {
        let query = items.isEmpty ? nil : Self.percentEncoded(items)
        switch access {
        case let .server(gateway):
            do {
                return try await gateway.callSubtitleService(service, path: path, percentEncodedQuery: query, body: body)
            } catch AListAPIError.unauthorized {
                throw AListAPIError.unauthorized
            } catch AListAPIError.server(code: 422, message: _) {
                throw OnlineSubtitleError.unsupportedFile
            } catch is AListAPIError {
                throw OnlineSubtitleError.unavailable(service)
            }
        case let .key(key):
            var components: URLComponents
            var headers = ["User-Agent": Self.userAgent, "Accept": "application/json"]
            switch service {
            case .openSubtitles:
                components = URLComponents(string: "https://api.opensubtitles.com/api/v1/\(path)")!
                headers["Api-Key"] = key
            case .assrt:
                components = URLComponents(string: "https://api.assrt.net/v1/\(path)")!
                headers["Authorization"] = "Bearer \(key)"
            }
            components.percentEncodedQuery = query
            var request = URLRequest(url: components.url!)
            if let body {
                request.httpMethod = "POST"
                request.httpBody = body
                headers["Content-Type"] = "application/json"
            }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let isSearch = path == "sub/search"
            let searchID = "\(key) \(query ?? "")"
            if service == .assrt {
                if isSearch, let saved = await assrtQuota.savedSearch(searchID) { return SubtitleServiceReply(data: saved, status: 200) }
                if let wait = await assrtQuota.take(isSearch: isSearch) { return SubtitleServiceReply(retryAfter: wait) }
            }
            let (data, status) = try await send(request, service: service)
            if service == .assrt {
                let code = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).flatMap { Self.integer($0["status"]) }
                // The key is also in use on another device.
                if code == 30900 { return SubtitleServiceReply(retryAfter: 15) }
                if isSearch, code == 0 || code == 20900 { await assrtQuota.saveSearch(data, for: searchID) }
            }
            return SubtitleServiceReply(data: data, status: status)
        }
    }

    private func send(_ request: URLRequest, service: OnlineSubtitleService) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            throw OnlineSubtitleError.unavailable(service)
        }
    }

    /// Fetches a link the service handed out, without the service's key.
    private func file(at link: String, service: OnlineSubtitleService) async throws -> Data {
        // Assrt lists http links with raw Chinese names; its file host also serves https.
        guard var components = URLComponents(string: link), ["http", "https"].contains(components.scheme?.lowercased()), components.host?.isEmpty == false else {
            throw OnlineSubtitleError.unavailable(service)
        }
        components.scheme = "https"
        guard let url = components.url else { throw OnlineSubtitleError.unavailable(service) }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, status) = try await send(request, service: service)
        guard (200..<300).contains(status) else { throw OnlineSubtitleError.unavailable(service) }
        guard !data.isEmpty, data.count <= Self.maximumBytes else { throw OnlineSubtitleError.unsupportedFile }
        return data
    }

    private static func percentEncoded(_ items: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~ ")
        return items.map { name, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            return name + "=" + encoded.replacingOccurrences(of: " ", with: "+")
        }.joined(separator: "&")
    }

    // Both services leave fields out, or send [] for an empty object, so
    // values are read one by one instead of decoded into fixed types.
    private static func objects(_ value: Any?) -> [[String: Any]] { (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }
    private static func integer(_ value: Any?) -> Int? { (value as? Int) ?? (value as? String).flatMap(Int.init) }
    private static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
