import Combine
import Foundation

/// The player's online subtitle search: what is looked for, in which
/// languages and with which services, and what was found.
@MainActor
final class OnlineSubtitleSearch: ObservableObject {
    enum Page: Equatable { case results, languages, services }
    enum State: Equatable { case idle, searching, loaded }

    @Published var page: Page = .results
    @Published var query = ""
    @Published private(set) var languages: [String]
    /// Where each usable service's key comes from.
    enum KeySource: Equatable { case device, server, builtIn }
    @Published private(set) var keySources: [OnlineSubtitleService: KeySource] = [:]
    @Published private(set) var isCheckingServer = false
    @Published private(set) var state: State = .idle
    @Published private(set) var results: [OnlineSubtitle] = []
    /// Why a search or download came up short; other results stay usable.
    @Published private(set) var message: String?
    @Published private(set) var downloadingID: String?

    private let provider: any OnlineSubtitleProviding
    private let keys: SubtitleServiceKeys
    private let languageStore: SubtitleLanguageStore
    private let gateway: (any SubtitleGateway)?
    private var serverServices: Set<OnlineSubtitleService> = []
    private var prepareTask: Task<Void, Never>?
    private var videoPath: String?
    private var videoDuration: TimeInterval = 0
    private var searchTask: Task<Void, Never>?

    init(
        provider: any OnlineSubtitleProviding = OnlineSubtitleClient(),
        keys: SubtitleServiceKeys = SubtitleServiceKeys(),
        gateway: (any SubtitleGateway)? = nil,
        languageStore: SubtitleLanguageStore = SubtitleLanguageStore()
    ) {
        self.provider = provider
        self.keys = keys
        self.gateway = gateway
        self.languageStore = languageStore
        languages = languageStore.load()
    }

    var configuredServices: [OnlineSubtitleService] { OnlineSubtitleService.allCases.filter { keySources[$0] != nil } }

    /// A key typed on this device wins over the server's, which wins over a built-in one.
    private func access(for service: OnlineSubtitleService) -> (KeySource, SubtitleServiceAccess)? {
        if let key = keys.typedKey(for: service) { return (.device, .key(key)) }
        if let gateway, serverServices.contains(service) { return (.server, .server(gateway)) }
        return keys.key(for: service).map { (.builtIn, .key($0)) }
    }

    private func updateKeySources() {
        keySources = Dictionary(uniqueKeysWithValues: OnlineSubtitleService.allCases.compactMap { service in
            access(for: service).map { (service, $0.0) }
        })
    }

    /// Asked on every opening, so a key added on the server shows up without a
    /// relaunch. Servers without the subtitle API count as having no keys.
    private func loadServerServices() async {
        guard let gateway else { return }
        isCheckingServer = true
        defer { isCheckingServer = false }
        guard let services = try? await gateway.subtitleServices(), !Task.isCancelled else { return }
        serverServices = Set(services)
        updateKeySources()
    }

    var languageSummary: String { languages.map(SubtitleLanguage.title(for:)).joined(separator: ", ") }

    /// Starts over for a video; the same video keeps its text and results.
    func prepare(videoPath path: String, duration: TimeInterval = 0) {
        page = .results
        videoDuration = duration
        updateKeySources()
        if videoPath != path {
            searchTask?.cancel()
            videoPath = path
            query = OnlineSubtitleQuery.text(forPath: path)
            results = []
            message = nil
            state = .idle
        }
        prepareTask?.cancel()
        prepareTask = Task {
            await loadServerServices()
            guard !Task.isCancelled, state == .idle, !configuredServices.isEmpty else { return }
            search()
        }
    }

    /// Returns once the keys are known, without waiting for results.
    func waitForServices() async { await prepareTask?.value }

    func search() {
        searchTask?.cancel()
        searchTask = Task { await performSearch() }
    }

    func waitForSearch() async {
        await prepareTask?.value
        await searchTask?.value
    }

    private func performSearch() async {
        let request = OnlineSubtitleQuery(text: query, languages: languages)
        results = []
        message = nil
        guard !request.text.isEmpty, !configuredServices.isEmpty else {
            state = .idle
            return
        }
        state = .searching
        let provider = provider
        let targets = configuredServices.compactMap { service in access(for: service).map { (service, $0.1) } }
        var found: [OnlineSubtitleService: [OnlineSubtitle]] = [:]
        var failures: [OnlineSubtitleService: String] = [:]
        await withTaskGroup(of: (OnlineSubtitleService, Result<[OnlineSubtitle], any Error>).self) { group in
            for (service, access) in targets {
                group.addTask {
                    do { return (service, .success(try await provider.search(request, service: service, access: access))) }
                    catch { return (service, .failure(error)) }
                }
            }
            for await (service, result) in group {
                guard !Task.isCancelled else { continue }
                switch result {
                case let .success(subtitles): found[service] = subtitles
                case let .failure(error): failures[service] = Self.message(for: error)
                }
                // A slow service doesn't hold back the other one's results.
                results = Self.sorted(OnlineSubtitleService.allCases.flatMap { found[$0] ?? [] }.map(judged), languages: languages)
            }
        }
        guard !Task.isCancelled else { return }
        message = failures.isEmpty ? nil : OnlineSubtitleService.allCases.compactMap { failures[$0] }.joined(separator: " ")
        state = .loaded
    }

    /// Every result covers only part of the video, as far as sizes tell.
    var onlyIncompleteResults: Bool { !results.isEmpty && results.allSatisfy(\.looksIncomplete) }

    private func judged(_ subtitle: OnlineSubtitle) -> OnlineSubtitle {
        guard let bytes = subtitle.bytes else { return subtitle }
        var subtitle = subtitle
        subtitle.looksIncomplete = SubtitleCompleteness.looksIncomplete(bytes: bytes, isBilingual: subtitle.isBilingual, duration: videoDuration)
        return subtitle
    }

    /// In the order the languages were chosen, otherwise as the services rank
    /// them. Files that look incomplete go last.
    private static func sorted(_ subtitles: [OnlineSubtitle], languages: [String]) -> [OnlineSubtitle] {
        let titles = languages.map(SubtitleLanguage.title(for:))
        var seen = Set<String>()
        return subtitles.filter { seen.insert($0.id).inserted }.enumerated().map { offset, subtitle in
            let rank = titles.firstIndex { subtitle.language.contains($0) } ?? titles.count
            return (rank: subtitle.looksIncomplete ? rank + titles.count + 1 : rank, offset: offset, subtitle: subtitle)
        }.sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }.map(\.subtitle)
    }

    /// Fetches one result and checks it holds readable subtitles; nil after a failure.
    func download(_ subtitle: OnlineSubtitle) async -> SubtitleFile? {
        guard downloadingID == nil else { return nil }
        let path = videoPath
        downloadingID = subtitle.id
        message = nil
        defer { downloadingID = nil }
        do {
            guard let access = access(for: subtitle.service)?.1 else { throw OnlineSubtitleError.missingKey(subtitle.service) }
            let file = try await provider.download(subtitle, access: access)
            guard let cues = try? SubtitleCueParser.parse(data: file.data, fileName: file.name), !cues.isEmpty else {
                throw OnlineSubtitleError.unsupportedFile
            }
            return file
        } catch {
            if videoPath == path { message = Self.message(for: error) }
            return nil
        }
    }

    func reportSaveFailure() { message = "The subtitle couldn't be saved." }

    // MARK: Settings

    /// At least one language stays chosen.
    func toggleLanguage(_ code: String) {
        if let index = languages.firstIndex(of: code) {
            guard languages.count > 1 else { return }
            languages.remove(at: index)
        } else {
            languages.append(code)
        }
        languageStore.save(languages)
    }

    func saveKey(_ key: String, for service: OnlineSubtitleService) {
        do {
            try keys.save(key, for: service)
            message = nil
        } catch {
            message = "The \(service.keyName) couldn't be saved."
        }
        updateKeySources()
    }

    private static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Something went wrong. Try again."
    }
}
