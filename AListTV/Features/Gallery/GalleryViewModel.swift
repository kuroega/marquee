import Combine
import Foundation

@MainActor
final class GalleryNavigator: ObservableObject {
    @Published var path: [GalleryRoute] = []
}

/// A pushed Gallery screen.
enum GalleryRoute: Hashable {
    case title(GalleryTitle, focusPath: String? = nil)
    case collection(GalleryCollection)
}

enum GalleryCollection: Hashable {
    case movies
    case shows
    case unwatched
    case genre(Int)
    case unindexed
}

/// One card in the Watching shelf: a specific file, shown as its movie or show.
struct GalleryPlayEntry: Identifiable, Hashable {
    let title: GalleryTitle
    let path: String
    let date: Date
    let status: WatchStatus

    var id: String { path }
}

/// A title waiting for a TMDB match picked by hand.
struct GalleryMatchSubject: Identifiable {
    let id = UUID()
    let title: GalleryTitle
    let name: String
}

/// The no-match prompt and the match picker, kept apart from the view model
/// so the home shell can present them without redrawing on library updates.
@MainActor
final class GalleryMatchPresenter: ObservableObject {
    /// Offers the closest matches after a refresh found no exact one.
    @Published var prompt: GalleryMatchSubject?
    @Published var picker: GalleryMatchSubject?
}

struct GalleryGenreTile: Identifiable, Hashable {
    let genre: TMDBGenre
    let count: Int
    /// Posters of the most recent titles, fanned across the tile.
    let posters: [String]
    let backdrop: String?

    var id: Int { genre.id }
}

/// Every shelf but Un-indexed holds only titles with an exact TMDB match;
/// Un-indexed holds the rest, including titles still waiting for a lookup.
struct GalleryShelves {
    var playEntries: [GalleryPlayEntry] = []
    var genres: [GalleryGenreTile] = []
    var unwatched: [GalleryTitle] = []
    var shows: [GalleryShow] = []
    var movies: [GalleryMovie] = []
    var unindexed: [GalleryTitle] = []
}

@MainActor
final class GalleryViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        /// Reading the stored library from disk.
        case loading
        case scanning(LibraryScanProgress)
        case ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var catalog = GalleryCatalog.empty
    @Published private(set) var shelves = GalleryShelves()
    @Published private(set) var watch = GalleryWatchState()
    @Published private(set) var genreNames: [Int: String] = [:]
    @Published private(set) var roots: [String]
    /// Folders and videos inside the library folders kept out of the Gallery.
    @Published private(set) var excluded: [String]
    @Published private(set) var lastScan: Date?
    @Published private(set) var matchProgress: (done: Int, total: Int)?
    @Published private(set) var metadataIssue: String?
    @Published private(set) var libraryIssue: String?
    /// Titles whose metadata is being fetched again by hand.
    @Published private(set) var refreshingTitles = Set<GalleryTitle>()
    /// Progress or outcome of the last hand refresh, shown briefly.
    @Published private(set) var refreshNotice: String?

    /// Pushed Gallery screens. Lives in its own object so the home shell can
    /// bind navigation without redrawing on every library update.
    let navigator = GalleryNavigator()
    let matchPresenter = GalleryMatchPresenter()
    var path: [GalleryRoute] {
        get { navigator.path }
        set { navigator.path = newValue }
    }

    @Published private(set) var tmdb: TMDBClient?
    /// Last title put on stage, so the spotlight follows it as matches land.
    var spotlightSubject: (title: GalleryTitle, path: String?, watching: Bool)?
    let spotlight = GallerySpotlight()
    var hasMetadata: Bool { tmdb != nil }
    var isScanning: Bool { if case .scanning = phase { return true }; return false }

    private let api: any AListAPI
    private let store: GalleryLibraryStore
    private var database: GalleryDatabase { store.database }
    private let progressStore: PlaybackProgressStore
    private let recentItemsStore: RecentItemsStore
    private let account: RecentItemsAccount
    private let onPlay: @MainActor (AListObject) async -> Void
    private let onUnauthorized: @MainActor () async -> Void
    private let tmdbAPIKey: String?
    private let tmdbSession: URLSession
    private let responseCache: TMDBResponseCache
    /// What the server keeps for every device; nil when the API has no store.
    private let shared: SharedMetadataStore?
    /// Mirrors the Watching shelf onto the Top Shelf; nil when not shown there.
    private let topShelf: TopShelfWatchingStore?
    /// A file whose title opens once the library has loaded.
    private var pendingReveal: String?
    /// Called when the indexed files were loaded or a scan finished, so
    /// synced watch history can follow files to where they are now.
    var onIndexChanged: (() -> Void)?

    /// The indexed videos, mirroring the store, keyed by path.
    private var files: [String: LibraryFile] = [:]
    /// Videos the current scan dropped, so their watch history can follow
    /// them to where they turn up (a folder renamed on the server).
    private var droppedFiles: [String: LibraryFile] = [:]
    private var matches: [String: GalleryMatch] = [:]
    private var scanState = GalleryScanState()
    private var didLoad = false
    private var isLoaded = false
    private var loadTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    /// Bumped per scan so a cancelled scan's late updates are ignored.
    private var scanGeneration = 0
    private var rebuildTask: Task<Void, Never>?
    /// Bumped per catalog build so a slower, older build never lands last.
    private var catalogVersion = 0

    /// Titles waiting for a TMDB lookup, by match key.
    private var matchQueue: [String: ParsedMedia] = [:]
    /// Queued titles the server has not been asked about yet.
    private var unaskedKeys = Set<String>()
    private var matchingKeys = Set<String>()
    private var matchesDone = 0
    /// False until the stored matches for the current language are loaded.
    private var matchesReady = false
    private var matchTask: Task<Void, Never>?
    /// Bumped whenever matching restarts (language switch, refresh).
    private var matchGeneration = 0
    private var syncTask: Task<Void, Never>?
    private var lastSync = Date.distantPast
    /// The last upload to the server; each waits for the one before it.
    private var uploadTask: Task<Void, Never>?
    /// Videos just renamed, old path to new, so open pages can follow them.
    private var renamedPaths: [String: String] = [:]
    private var movedTitle: GalleryTitle?

    private var movieDetails: [Int: TMDBMovieDetail] = [:]
    private var showDetails: [Int: TMDBShowDetail] = [:]
    private var seasonDetails: [String: TMDBSeasonDetail] = [:]

    /// A library older than this is updated quietly in the background on appear.
    private let staleInterval: TimeInterval = 6 * 3600
    /// Folders skipped because their modified time held still are listed
    /// again this often, for servers whose folder times never change.
    private let fullScanInterval: TimeInterval = 7 * 86_400

    init(
        api: any AListAPI,
        store: GalleryLibraryStore,
        progressStore: PlaybackProgressStore,
        recentItemsStore: RecentItemsStore,
        baseURL: URL,
        username: String,
        tmdbAPIKey: String?,
        tmdbSession: URLSession = TMDBClient.defaultSession,
        responseCache: TMDBResponseCache = TMDBResponseCache(),
        topShelf: TopShelfWatchingStore? = nil,
        onPlay: @escaping @MainActor (AListObject) async -> Void = { _ in },
        onUnauthorized: @escaping @MainActor () async -> Void = {}
    ) {
        self.api = api
        self.store = store
        self.progressStore = progressStore
        self.recentItemsStore = recentItemsStore
        account = RecentItemsAccount(baseURL: baseURL.absoluteString, username: username)
        self.tmdbAPIKey = tmdbAPIKey
        self.tmdbSession = tmdbSession
        self.responseCache = responseCache
        shared = (api as? any MetadataGateway).map(SharedMetadataStore.init(gateway:))
        self.topShelf = topShelf
        self.onPlay = onPlay
        self.onUnauthorized = onUnauthorized
        roots = store.roots
        excluded = store.excluded
        tmdb = makeClient()
    }

    deinit {
        loadTask?.cancel()
        scanTask?.cancel()
        matchTask?.cancel()
        syncTask?.cancel()
        rebuildTask?.cancel()
    }

    // MARK: Lifecycle

    func onAppear() {
        reloadWatchState()
        if didLoad {
            guard isLoaded else { return }
            // Retries titles a paused or failed run left without a match.
            enqueueMatches(for: files.values)
            syncMatches()
            if !isScanning, let mode = dueScanMode() { startScan(mode) }
            return
        }
        startLoading()
    }

    /// Reads the stored library, shows it, then looks up only titles without
    /// a match and walks the server only when the last scan is due.
    private func startLoading() {
        guard !didLoad else { return }
        didLoad = true
        phase = .loading
        loadGenres()
        loadTask = Task { [weak self] in
            guard let database = self?.database, let language = self?.metadataLanguage else { return }
            let storedFiles = await database.loadFiles()
            let storedMatches = await database.loadMatches(language: language)
            let state = await database.loadScanState()
            guard let self, !Task.isCancelled else { return }
            for file in storedFiles where self.belongsInLibrary(file.path) {
                self.files[file.path] = file
            }
            self.scanState = state
            self.lastScan = state.completedAt
            self.isLoaded = true
            // A language switch while loading has loaded its own matches.
            if language == self.metadataLanguage, !self.matchesReady {
                self.matches = storedMatches
                self.matchesReady = true
            }
            self.rebuildCatalog()
            self.phase = .ready
            self.onIndexChanged?()
            self.enqueueMatches(for: self.files.values)
            self.syncMatches(force: true)
            if let mode = self.dueScanMode() { self.startScan(mode) }
        }
    }

    /// The app came back to the front: another device may have looked titles
    /// up, refreshed them or picked other matches meanwhile.
    func appDidBecomeActive() {
        guard isLoaded else { return }
        syncMatches()
    }

    /// Nil while the stored library is fresh enough to show as it is.
    private func dueScanMode(now: Date = Date()) -> LibraryScanner.Mode? {
        guard let completed = scanState.completedAt, scanState.roots == LibraryScanner.minimalRoots(roots) else { return .quick }
        if now.timeIntervalSince(scanState.fullCompletedAt ?? .distantPast) > fullScanInterval { return .full }
        if now.timeIntervalSince(completed) > staleInterval { return .quick }
        return nil
    }

    /// Picks up what changed on the server since the last scan, listing only
    /// folders that may have changed.
    func updateLibrary() { requestScan(.quick, bypassServerCache: true) }

    /// Lists every library folder again. Titles already matched are kept;
    /// only new ones are looked up on TMDB.
    func rescanAllFolders() { requestScan(.full, bypassServerCache: true) }

    /// Scans the viewer asks for read past the server's listing cache, so
    /// files added outside AList show up now rather than when it expires.
    private func requestScan(_ mode: LibraryScanner.Mode, bypassServerCache: Bool = false) {
        guard isLoaded else {
            // The stored library loads first and scans when it finishes.
            startLoading()
            return
        }
        if bypassServerCache { syncMatches(force: true) }
        startScan(mode, bypassServerCache: bypassServerCache)
    }

    private func startScan(_ mode: LibraryScanner.Mode, bypassServerCache: Bool = false) {
        scanTask?.cancel()
        scanGeneration += 1
        let generation = scanGeneration
        let roots = roots
        var scanner = LibraryScanner(api: api, database: database)
        scanner.excluded = excluded
        scanner.bypassServerCache = bypassServerCache
        libraryIssue = nil
        droppedFiles = [:]
        phase = .scanning(LibraryScanProgress(foldersScanned: 0, videosFound: 0, currentFolder: roots.first ?? "/"))
        let progress: @Sendable (LibraryScanProgress) async -> Void = { [weak self] progress in
            await self?.scanProgressed(progress, generation: generation)
        }
        let changes: @Sendable (LibraryChange) async -> Void = { [weak self] change in
            await self?.apply(change, generation: generation)
        }
        scanTask = Task { [weak self] in
            do {
                // Start from the store: an interrupted scan may have saved
                // listings whose changes never reached this view model.
                if let stored = await self?.database.loadFiles() {
                    self?.resync(stored, generation: generation)
                }
                try Task.checkCancellation()
                let result = try await scanner.scan(roots: roots, mode: mode, progress: progress, changes: changes)
                guard let self, self.scanGeneration == generation, !Task.isCancelled else { return }
                self.finishScan(result, roots: roots)
            } catch AListAPIError.unauthorized {
                guard let self, self.scanGeneration == generation else { return }
                await self.onUnauthorized()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.scanGeneration == generation, !Task.isCancelled else { return }
                // Keep showing the stored index if there is one.
                self.phase = self.files.isEmpty ? .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) : .ready
            }
        }
    }

    private func resync(_ stored: [LibraryFile], generation: Int) {
        guard scanGeneration == generation else { return }
        var fresh: [String: LibraryFile] = [:]
        for file in stored where belongsInLibrary(file.path) { fresh[file.path] = file }
        guard fresh != files else { return }
        files = fresh
        enqueueMatches(for: files.values)
        scheduleRebuild()
    }

    private func scanProgressed(_ progress: LibraryScanProgress, generation: Int) {
        guard scanGeneration == generation, isScanning else { return }
        phase = .scanning(progress)
    }

    /// Mirrors a scan's changes. A cancelled scan's late changes are dropped;
    /// the store keeps them and the next scan re-syncs from it first.
    private func apply(_ change: LibraryChange, generation: Int) {
        guard scanGeneration == generation else { return }
        for path in change.removed {
            if let file = files.removeValue(forKey: path) { droppedFiles[path] = file }
        }
        for (path, file) in change.upserted { files[path] = file }
        enqueueMatches(for: change.upserted.values)
        scheduleRebuild()
    }

    private func finishScan(_ result: LibraryScanResult, roots: [String]) {
        if result.isComplete {
            let now = Date()
            scanState.completedAt = now
            if result.foldersReused == 0 { scanState.fullCompletedAt = now }
            scanState.roots = LibraryScanner.minimalRoots(roots)
            lastScan = now
            forgetRemovedTitles()
            relinkMovedFiles()
        }
        droppedFiles = [:]
        onIndexChanged?()
        if result.foldersFailed > 0 {
            libraryIssue = result.foldersListed == 0
                ? "Couldn’t reach your library folders."
                : "\(result.foldersFailed) folder\(result.foldersFailed == 1 ? "" : "s") couldn’t be read."
        }
        rebuildCatalog()
        if result.foldersListed == 0, result.foldersFailed > 0, files.isEmpty {
            phase = .failed("Couldn’t read your library folders. Check the server and try again.")
        } else {
            phase = .ready
        }
        // Titles that failed to reach TMDB, or misses due a retry, go again.
        enqueueMatches(for: files.values)
        syncMatches()
    }

    /// Mirrors the store's clean-up at the end of a complete scan: titles no
    /// indexed video has any more lose their match and are not looked up.
    private func forgetRemovedTitles() {
        let keys = Set(files.values.map { GalleryMatchKey.key(for: $0.parsed) })
        matches = matches.filter { keys.contains($0.key) }
        matchQueue = matchQueue.filter { keys.contains($0.key) }
        updateMatchProgress()
    }

    var prefersEnglishMetadata: Bool { store.prefersEnglishMetadata }

    /// The TMDB language in use; also keys the stored matches.
    var metadataLanguage: String { tmdb?.language ?? "none" }

    /// Switches TMDB between the system language and English, then matches
    /// the library again so titles and artwork follow.
    func setPrefersEnglishMetadata(_ english: Bool) {
        guard english != store.prefersEnglishMetadata else { return }
        store.prefersEnglishMetadata = english
        tmdb = makeClient()
        resetMetadata()
    }

    private func makeClient() -> TMDBClient? {
        tmdbAPIKey.map {
            TMDBClient(apiKey: $0, language: store.prefersEnglishMetadata ? "en-US" : TMDBConfiguration.language(), session: tmdbSession, cache: responseCache)
        }
    }

    /// Force clean-up: forgets every stored TMDB match and detail (in every
    /// language) on the server and here, every cached TMDB response and all
    /// downloaded artwork, then looks the whole library up again from
    /// scratch. The video index is kept, and so is everything else when the
    /// server refuses.
    func cleanUpAndRefreshMetadata() {
        stopMatching()
        Task {
            // Nothing found before may reach the server once it is empty.
            await uploadTask?.value
            do {
                try await shared?.clear()
            } catch {
                let reason = if case AListAPIError.server(code: 403, _) = error {
                    "Only an administrator can remove the metadata kept on the server."
                } else {
                    "Couldn’t remove the metadata kept on the server. Nothing was changed."
                }
                resetMetadata()
                await showNotice(reason)
                return
            }
            database.removeAllMatches()
            ArtworkPipeline.shared.removeAll()
            await responseCache.removeAll()
            resetMetadata()
        }
    }

    private func stopMatching() {
        matchTask?.cancel()
        matchTask = nil
        syncTask?.cancel()
        syncTask = nil
        matchGeneration += 1
        matchQueue.removeAll()
        unaskedKeys.removeAll()
        matchingKeys.removeAll()
        matchesDone = 0
        matchProgress = nil
        matchesReady = false
    }

    /// Drops what is known in memory and loads the stored matches for the
    /// current language before looking up whatever they do not cover.
    private func resetMetadata() {
        stopMatching()
        let generation = matchGeneration
        let language = metadataLanguage
        matches = [:]
        metadataIssue = nil
        movieDetails = [:]
        showDetails = [:]
        seasonDetails = [:]
        genreNames = [:]
        rebuildCatalog()
        loadGenres()
        Task { [weak self] in
            guard let database = self?.database else { return }
            let stored = await database.loadMatches(language: language)
            guard let self, self.matchGeneration == generation, self.metadataLanguage == language else { return }
            self.matches = stored
            self.matchesReady = true
            self.rebuildCatalog()
            self.enqueueMatches(for: self.files.values)
            self.syncMatches(force: true)
        }
    }

    /// Shows the outcome of something done by hand for a few seconds.
    private func showNotice(_ notice: String) async {
        refreshNotice = notice
        try? await Task.sleep(for: .seconds(4))
        if refreshNotice == notice { refreshNotice = nil }
    }

    // MARK: Refreshing one title

    func isRefreshing(_ title: GalleryTitle) -> Bool { refreshingTitles.contains(title) }

    /// Looks one title up on TMDB again, ignoring its stored match and every
    /// cached response, then fetches its details and seasons afresh. For a
    /// wrong match, or artwork and details TMDB has changed since. The
    /// folders holding the title are listed again too, so episodes added
    /// since the last scan show up.
    func refreshMetadata(for title: GalleryTitle) {
        guard let tmdb, !refreshingTitles.contains(title) else { return }
        for folder in Set(paths(for: title).map(AListPath.parent(of:))) { database.forgetListing(of: folder) }
        requestScan(.quick, bypassServerCache: true)
        // Every spelling the title's files were looked up under, with the
        // seasons its episodes belong to.
        var lookups: [String: ParsedMedia] = [:]
        var seasons: [String: Set<Int>] = [:]
        for path in paths(for: title) {
            guard let parsed = files[path]?.parsed else { continue }
            let key = GalleryMatchKey.key(for: parsed)
            if lookups[key]?.year == nil { lookups[key] = parsed }
            if parsed.kind == .episode { seasons[key, default: []].insert(parsed.season ?? 1) }
            // A queued lookup would only repeat this one.
            matchQueue[key] = nil
        }
        guard !lookups.isEmpty else { return }
        let name = card(for: title)?.title ?? "this title"
        let generation = matchGeneration
        let language = metadataLanguage
        let client = tmdb.bypassingCache()
        refreshingTitles.insert(title)
        refreshNotice = "Refreshing “\(name)”…"
        updateMatchProgress()
        Task { [weak self] in
            var refreshed: [String: GalleryMatch] = [:]
            var failure: Error?
            var movies: [Int: TMDBMovieDetail] = [:]
            var shows: [Int: TMDBShowDetail] = [:]
            var seasonInfo: [String: TMDBSeasonDetail] = [:]
            for (key, parsed) in lookups {
                do {
                    let match = try await GalleryMatcher.match(parsed, client: client)
                    refreshed[key] = match
                    guard let id = match.tmdbID else { continue }
                    switch parsed.kind {
                    case .movie:
                        movies[id] = try? await client.movie(id: id)
                    case .episode:
                        shows[id] = try? await client.show(id: id)
                        for season in seasons[key] ?? [] {
                            seasonInfo["\(id)-\(season)"] = try? await client.season(showID: id, number: season)
                        }
                    }
                } catch {
                    failure = error
                }
            }
            guard let self else { return }
            self.refreshingTitles.remove(title)
            // A language switch or full clean-up started over meanwhile.
            guard self.matchGeneration == generation, self.metadataLanguage == language else { return }
            self.matches.merge(refreshed) { $1 }
            self.database.saveMatches(refreshed, language: language)
            self.upload(refreshed, language: language, force: true)
            if let shared = self.shared {
                Task {
                    for (id, detail) in movies { await shared.save(detail.trimmed(language: language), kind: SharedMetadataStore.Kind.movie, key: String(id), language: language) }
                    for (id, detail) in shows { await shared.save(detail.trimmed(language: language), kind: SharedMetadataStore.Kind.show, key: String(id), language: language) }
                    for (key, detail) in seasonInfo { await shared.save(detail, kind: SharedMetadataStore.Kind.season, key: key, language: language) }
                }
            }
            self.movieDetails.merge(movies) { $1 }
            self.showDetails.merge(shows) { $1 }
            self.seasonDetails.merge(seasonInfo) { $1 }
            self.rebuildCatalog()
            // Keys this run could not refresh go back to the regular queue.
            self.enqueueMatches(for: self.files.values)

            let notice: String
            switch failure {
            case TMDBError.unauthorized?: notice = "TMDB rejected the API key."
            case .some where refreshed.isEmpty: notice = "Couldn’t reach TMDB to refresh “\(name)”."
            case .some: notice = "Partly refreshed “\(name)”."
            case nil where refreshed.values.allSatisfy({ $0.tmdbID == nil }):
                notice = "No exact TMDB match for “\(name)”."
                if self.catalog.movie(Self.id(of: title)) != nil || self.catalog.show(Self.id(of: title)) != nil {
                    self.matchPresenter.prompt = GalleryMatchSubject(title: title, name: name)
                }
            case nil: notice = "Refreshed “\(name)”."
            }
            await self.showNotice(notice)
        }
    }

    private static func id(of title: GalleryTitle) -> String {
        switch title {
        case let .movie(id), let .show(id): id
        }
    }

    // MARK: Choosing a match by hand

    /// Opens the picker that searches TMDB for a title, named as its card shows it.
    func searchMetadata(for title: GalleryTitle) {
        let name = card(for: title)?.title ?? parsedMedia(for: title)?.title ?? ""
        matchPresenter.picker = GalleryMatchSubject(title: title, name: name)
    }

    /// Every key the title's files were looked up under.
    private func matchKeys(for title: GalleryTitle) -> Set<String> {
        Set(paths(for: title).compactMap { files[$0] }.map { GalleryMatchKey.key(for: $0.parsed) })
    }

    /// Every indexed video looked up under the title's keys, including
    /// extra copies of an episode the catalog keeps out of sight.
    func videos(for title: GalleryTitle) -> [LibraryFile] {
        let keys = matchKeys(for: title)
        return files.values.filter { keys.contains(GalleryMatchKey.key(for: $0.parsed)) }.sorted { $0.path < $1.path }
    }

    /// What the title's files say, preferring one that names a year.
    func parsedMedia(for title: GalleryTitle) -> ParsedMedia? {
        let parsed = videos(for: title).map(\.parsed)
        return parsed.first { $0.year != nil } ?? parsed.first
    }

    func closestCandidates(for title: GalleryTitle, query: String? = nil) async throws -> [GalleryCandidate] {
        guard let tmdb, let parsed = parsedMedia(for: title) else { return [] }
        return try await GalleryMatcher.closestCandidates(to: parsed, query: query, client: tmdb)
    }

    /// Fetches the chosen entry's details and plans the renames it calls for,
    /// reading every folder involved so no new name lands on an existing one.
    func propose(_ candidate: GalleryCandidate, for title: GalleryTitle) async throws -> GalleryMatchProposal {
        guard let tmdb else { throw TMDBError.missingAPIKey }
        let resolved = try await GalleryMatcher.resolve(candidate, client: tmdb)
        let videos = videos(for: title)
        var contents: [String: [String]] = [:]
        for folder in Set(videos.map { AListPath.parent(of: $0.path) }) {
            do {
                contents[folder] = try await listNames(in: folder)
            } catch AListAPIError.unauthorized {
                await onUnauthorized()
                throw AListAPIError.unauthorized
            } catch {
                // The plan skips that folder's videos and says why.
            }
        }
        let plan = GalleryRenamer.plan(videos: videos, title: resolved.fileTitle, year: resolved.year, folderContents: contents)
        return GalleryMatchProposal(candidate: candidate, match: resolved.match, fileTitle: resolved.fileTitle, year: resolved.year, plan: plan)
    }

    private func listNames(in folder: String) async throws -> [String] {
        var names: [String] = []
        var page = 1
        while true {
            let listing = try await api.list(path: folder, page: page, perPage: 200)
            names += listing.content.map(\.name)
            guard !listing.content.isEmpty, listing.hasMore ?? (listing.content.count == 200) else { return names }
            page += 1
        }
    }

    /// Optionally renames the title's files (each video before its
    /// subtitles, one at a time, never overwriting), then stores the chosen
    /// match under every key old and new so the title is indexed at once.
    /// Resume points, watched marks and recents follow renamed videos.
    func apply(
        _ proposal: GalleryMatchProposal,
        to title: GalleryTitle,
        renaming: Bool,
        progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }
    ) async -> GalleryMatchOutcome {
        var outcome = GalleryMatchOutcome()
        let oldKeys = matchKeys(for: title)
        if renaming {
            let total = proposal.plan.fileCount
            var done = 0
            groups: for group in proposal.plan.groups {
                for rename in [group.video] + group.subtitles {
                    do {
                        try await api.rename(path: rename.path, name: rename.newName)
                        outcome.renamed.append(rename)
                    } catch AListAPIError.unauthorized {
                        outcome.failures.append(.init(path: rename.path, reason: AListAPIError.unauthorized.errorDescription ?? ""))
                        await onUnauthorized()
                        break groups
                    } catch {
                        outcome.failures.append(.init(path: rename.path, reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
                        // A video left as it was keeps its subtitles' names too.
                        if rename == group.video {
                            done += 1 + group.subtitles.count
                            progress(done, total)
                            continue groups
                        }
                    }
                    done += 1
                    progress(done, total)
                }
            }
        }

        var stored: [String: GalleryMatch] = [:]
        for key in oldKeys { stored[key] = proposal.match }
        let videoRenames = Set(proposal.plan.groups.map(\.video))
        for rename in outcome.renamed where videoRenames.contains(rename) {
            renamedPaths[rename.path] = rename.newPath
            movePlaybackState(from: rename.path, to: rename.newPath, name: rename.newName)
            guard let file = files.removeValue(forKey: rename.path) else { continue }
            let moved = LibraryFile(path: rename.newPath, name: rename.newName, size: file.size, modified: file.modified, parsed: MediaNameParser.parse(path: rename.newPath))
            if belongsInLibrary(moved.path) { files[moved.path] = moved }
            stored[GalleryMatchKey.key(for: moved.parsed)] = proposal.match
        }
        outcome.matched = !stored.isEmpty
        matches.merge(stored) { $1 }
        for key in stored.keys { matchQueue[key] = nil }
        database.saveMatches(stored, language: metadataLanguage)
        upload(stored, language: metadataLanguage, force: true)
        updateMatchProgress()
        rebuildCatalog()
        renamedPaths = [:]
        reloadWatchState()
        if !outcome.renamed.isEmpty {
            // The store still lists the old names; relist those folders.
            for folder in Set(outcome.renamed.map(\.folder)) { database.forgetListing(of: folder) }
            requestScan(.quick)
        }
        return outcome
    }

    /// Moves resume points, watched marks and history off videos no longer
    /// in the library onto the one indexed video with the same name (and the
    /// same size, when the scan saw the old one go), so renaming folders on
    /// the server keeps what was watched. A video that already has history
    /// of its own is never overwritten.
    private func relinkMovedFiles() {
        let mine = { (identity: PlaybackProgressIdentity) in
            identity.baseURL == self.account.baseURL && identity.username == self.account.username
        }
        var tracked = Set(progressStore.allRecords().map(\.identity).filter(mine).map(\.virtualPath))
        tracked.formUnion(progressStore.watchedRecords().map(\.identity).filter(mine).map(\.virtualPath))
        tracked.formUnion(recentItemsStore.items(for: account).compactMap(\.object.virtualPath))
        let stale = tracked.filter { files[$0] == nil && belongsInLibrary($0) }
        guard !stale.isEmpty else { return }

        let byName = Dictionary(grouping: files.values, by: \.name)
        var moved = false
        for old in stale.sorted() {
            let name = String(old.split(separator: "/").last ?? "")
            guard var candidates = byName[name] else { continue }
            if let dropped = droppedFiles[old] { candidates = candidates.filter { $0.size == dropped.size } }
            guard candidates.count == 1, let target = candidates.first, !tracked.contains(target.path) else { continue }
            movePlaybackState(from: old, to: target.path, name: target.name)
            tracked.insert(target.path)
            moved = true
        }
        if moved { reloadWatchState() }
    }

    private func movePlaybackState(from old: String, to new: String, name: String) {
        let identity = { PlaybackProgressIdentity(baseURL: self.account.baseURL, username: self.account.username, virtualPath: $0) }
        progressStore.move(from: identity(old), to: identity(new))
        recentItemsStore.move(path: old, to: new, name: name, account: account)
    }

    // MARK: Library folders

    func isRoot(_ path: String) -> Bool { roots.contains(AListPath.normalize(path)) }

    func toggleRoot(_ path: String) {
        let normalized = AListPath.normalize(path)
        var updated = roots
        if let index = updated.firstIndex(of: normalized) { updated.remove(at: index) } else { updated.append(normalized) }
        setRoots(updated)
    }

    func removeRoot(_ path: String) {
        setRoots(roots.filter { $0 != path })
    }

    private func setRoots(_ newRoots: [String]) {
        store.setRoots(newRoots)
        roots = store.roots
        // An exclusion only means something strictly inside a library folder;
        // a folder added on purpose wins over an exclusion above it.
        let minimal = LibraryScanner.minimalRoots(roots)
        let kept = excluded.filter { path in
            minimal.contains { Self.isStrictlyInside(path, root: $0) } && !minimal.contains { LibraryScanner.isExcluded($0, by: [path]) }
        }
        if kept != excluded {
            store.setExcluded(kept)
            excluded = store.excluded
        }
        // Videos outside the folders leave at once; new ones arrive as the
        // scan finds them, reusing every folder already in the store.
        dropFilesOutsideLibrary()
        requestScan(.quick)
    }

    // MARK: Exclusions

    /// Whether `path` is kept out of the Gallery, itself or through a folder above it.
    func isExcluded(_ path: String) -> Bool {
        LibraryScanner.isExcluded(AListPath.normalize(path), by: excluded)
    }

    /// Whether `path` itself is on the excluded list (and so can be included again).
    func isExclusion(_ path: String) -> Bool { excluded.contains(AListPath.normalize(path)) }

    /// Only what lies inside a library folder, and is not one, can be excluded.
    func canExclude(_ path: String) -> Bool {
        let path = AListPath.normalize(path)
        return !isExcluded(path) && LibraryScanner.minimalRoots(roots).contains { Self.isStrictlyInside(path, root: $0) }
    }

    /// Keeps folders or videos out of the Gallery: they leave the shelves at
    /// once, are not looked up on TMDB, and leave the index on the next update.
    func exclude(_ paths: [String]) {
        let added = Set(paths.map(AListPath.normalize).filter(canExclude))
        guard !added.isEmpty else { return }
        // Exclusions inside a newly excluded folder are now redundant.
        let kept = excluded.filter { !LibraryScanner.isExcluded($0, by: Array(added)) }
        setExcluded(kept + added, changed: Array(added))
    }

    func include(_ path: String) {
        let path = AListPath.normalize(path)
        guard isExclusion(path) else { return }
        setExcluded(excluded.filter { $0 != path }, changed: [path])
    }

    /// The folder holding every video of `title`, when it can be excluded on its own.
    func excludableFolder(for title: GalleryTitle) -> String? {
        let paths = paths(for: title)
        guard let first = paths.first else { return nil }
        var folder = AListPath.parent(of: first)
        for path in paths.dropFirst() {
            while folder != "/", !path.hasPrefix(folder + "/") { folder = AListPath.parent(of: folder) }
        }
        return canExclude(folder) ? folder : nil
    }

    private func setExcluded(_ paths: [String], changed: [String]) {
        store.setExcluded(paths)
        excluded = store.excluded
        // The folders holding them are listed again on the next update, so
        // what was excluded leaves the index and what was included returns.
        for folder in Set(changed.map(AListPath.parent(of:))) { database.forgetListing(of: folder) }
        dropFilesOutsideLibrary()
        requestScan(.quick)
    }

    private func belongsInLibrary(_ path: String) -> Bool {
        LibraryScanner.isInside(path, roots: roots) && !LibraryScanner.isExcluded(path, by: excluded)
    }

    private func dropFilesOutsideLibrary() {
        files = files.filter { belongsInLibrary($0.key) }
        let keys = Set(files.values.map { GalleryMatchKey.key(for: $0.parsed) })
        matchQueue = matchQueue.filter { keys.contains($0.key) }
        updateMatchProgress()
        rebuildCatalog()
    }

    private static func isStrictlyInside(_ path: String, root: String) -> Bool {
        path != root && (root == "/" || path.hasPrefix(root + "/"))
    }

    // MARK: Watch state

    /// The indexed videos by path and by name and size, for iCloud sync.
    func watchHistoryIndex() -> WatchHistoryLibraryIndex {
        WatchHistoryLibraryIndex(files: files.values.map { ($0.path, $0.name, $0.size) })
    }

    func reloadWatchState() {
        let mine = { (identity: PlaybackProgressIdentity) in
            identity.baseURL == self.account.baseURL && identity.username == self.account.username
        }
        var state = GalleryWatchState()
        for record in progressStore.allRecords() where mine(record.identity) {
            state.progress[record.identity.virtualPath] = record
        }
        for record in progressStore.watchedRecords() where mine(record.identity) {
            state.watched[record.identity.virtualPath] = record.watchedAt
        }
        for item in recentItemsStore.items(for: account) {
            if let path = item.object.virtualPath { state.opened[path] = item.openedAt }
        }
        if state != watch {
            watch = state
            rebuildShelves()
        }
    }

    func setWatched(_ watched: Bool, paths: [String]) {
        let identities = paths.map { PlaybackProgressIdentity(baseURL: account.baseURL, username: account.username, virtualPath: $0) }
        progressStore.setWatched(watched, identities: identities)
        reloadWatchState()
    }

    /// The episodes "Mark This and Earlier as Watched" would change: the
    /// unwatched ones from the start of the run through `episode`. Empty when
    /// nothing before it is unwatched, since the plain mark already covers
    /// the episode on its own.
    func unwatchedEpisodes(through episode: GalleryEpisode, in show: GalleryShow) -> [GalleryEpisode] {
        let pending = show.episodes(through: episode).filter { !watch.isWatched($0.path) }
        return pending.contains(where: { ($0.season, $0.episode) != (episode.season, episode.episode) }) ? pending : []
    }

    func status(_ path: String) -> WatchStatus { watch.status(path) }

    func clearProgress(path: String) {
        progressStore.remove(identity: PlaybackProgressIdentity(baseURL: account.baseURL, username: account.username, virtualPath: path))
        reloadWatchState()
    }

    /// Drops every resume point of a title so it leaves Watching; its history
    /// and watched marks stay. A show also stops offering its next episode
    /// until one of its episodes is played again.
    func removeFromWatching(_ title: GalleryTitle) {
        for path in paths(for: title) where watch.progress[path] != nil {
            progressStore.remove(identity: PlaybackProgressIdentity(baseURL: account.baseURL, username: account.username, virtualPath: path))
        }
        if case let .show(id) = title {
            var dismissals = store.watchingDismissals
            dismissals[id] = Date()
            store.setWatchingDismissals(dismissals)
        }
        let before = watch
        reloadWatchState()
        // An up-next card has no resume point, so nothing above rebuilt.
        if watch == before { rebuildShelves() }
    }

    // MARK: Playback

    /// Opens the title holding `path`, focused on it, once the library is loaded.
    func reveal(path: String) {
        pendingReveal = path
        revealPendingTitle()
    }

    private func revealPendingTitle() {
        guard let path = pendingReveal, isLoaded else { return }
        pendingReveal = nil
        guard let title = catalog.title(forPath: path) else { return }
        self.path = [.title(title, focusPath: path)]
    }

    func play(_ file: LibraryFile) {
        let object = file.object
        Task { await onPlay(object) }
    }

    /// The episode a "Play" button should start: the one in progress, else
    /// the first unwatched after the last watched one, else the first.
    func nextEpisode(in show: GalleryShow) -> GalleryEpisode? {
        let episodes = show.episodes.filter { $0.season != 0 }.isEmpty ? show.episodes : show.episodes.filter { $0.season != 0 }
        if let resuming = episodes
            .filter({ watch.status($0.path).fraction != nil })
            .max(by: { (watch.progress[$0.path]?.updatedAt ?? .distantPast) < (watch.progress[$1.path]?.updatedAt ?? .distantPast) }) {
            return resuming
        }
        return watch.upNext(in: show) ?? episodes.first
    }

    // MARK: Details

    func cachedMovieDetail(_ id: Int?) -> TMDBMovieDetail? { id.flatMap { movieDetails[$0] } }
    func cachedShowDetail(_ id: Int?) -> TMDBShowDetail? { id.flatMap { showDetails[$0] } }

    func movieDetail(_ id: Int) async -> TMDBMovieDetail? {
        if let cached = movieDetails[id] { return cached }
        guard let detail = await sharedDetail(
            SharedMetadataStore.Kind.movie, key: String(id), fetch: { try await $0.movie(id: id) }, trim: { $0.trimmed(language: $1) }
        ) else { return nil }
        movieDetails[id] = detail
        return detail
    }

    func showDetail(_ id: Int) async -> TMDBShowDetail? {
        if let cached = showDetails[id] { return cached }
        guard let detail = await sharedDetail(
            SharedMetadataStore.Kind.show, key: String(id), fetch: { try await $0.show(id: id) }, trim: { $0.trimmed(language: $1) }
        ) else { return nil }
        showDetails[id] = detail
        return detail
    }

    func seasonDetail(showID: Int, season: Int) async -> TMDBSeasonDetail? {
        let key = "\(showID)-\(season)"
        if let cached = seasonDetails[key] { return cached }
        guard let detail = await sharedDetail(
            SharedMetadataStore.Kind.season, key: key, fetch: { try await $0.season(showID: showID, number: season) }
        ) else { return nil }
        seasonDetails[key] = detail
        return detail
    }

    /// The server's copy, else TMDB's, which the server then keeps for the
    /// other devices. A copy older than `maxAge` is shown all the same, since
    /// TMDB may be out of reach here, and replaced for the next time.
    /// Nil after a language switch meanwhile.
    private func sharedDetail<Detail: Codable & Sendable>(
        _ kind: String,
        key: String,
        maxAge: TimeInterval = 7 * 86_400,
        fetch: @escaping @Sendable (TMDBClient) async throws -> Detail,
        trim: @escaping @Sendable (Detail, String) -> Detail = { detail, _ in detail }
    ) async -> Detail? {
        guard let tmdb else { return nil }
        let language = tmdb.language
        let shared = shared
        let update = { @Sendable () async -> Detail? in
            guard let fresh = try? await fetch(tmdb) else { return nil }
            if let shared { Task { await shared.save(trim(fresh, language), kind: kind, key: key, language: language) } }
            return fresh
        }
        let detail: Detail?
        if let saved = await shared?.document(Detail.self, kind: kind, key: key, language: language) {
            detail = saved.value
            if Date().timeIntervalSince(saved.savedAt) > maxAge { Task { _ = await update() } }
        } else {
            detail = await update()
        }
        return self.tmdb === tmdb ? detail : nil
    }

    // MARK: Lookups

    func genreName(_ id: Int) -> String? { genreNames[id] }

    func titles(in collection: GalleryCollection) -> [GalleryTitle] {
        switch collection {
        case .movies:
            return shelves.movies.map { .movie($0.id) }
        case .shows:
            return shelves.shows.map { .show($0.id) }
        case .unwatched:
            return shelves.unwatched
        case let .genre(id):
            return shelves.movies.filter { $0.genreIDs.contains(id) }.map { .movie($0.id) }
        case .unindexed:
            return shelves.unindexed
        }
    }

    func collectionTitle(_ collection: GalleryCollection) -> String {
        switch collection {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .unwatched: "Unwatched"
        case let .genre(id): genreNames[id] ?? "Genre"
        case .unindexed: "Un-indexed"
        }
    }

    /// An un-indexed title whose TMDB lookup has not answered yet (queued,
    /// in flight, or unable to reach TMDB), as opposed to a confirmed miss.
    func isAwaitingMatch(_ title: GalleryTitle) -> Bool {
        guard tmdb != nil, !catalog.isIndexed(title) else { return false }
        let file: LibraryFile?
        switch title {
        case let .movie(id): file = catalog.movie(id)?.files.first
        case let .show(id): file = catalog.show(id)?.episodes.first?.file
        }
        guard let file else { return false }
        return matches[GalleryMatchKey.key(for: file.parsed)] == nil
    }

    // MARK: Building

    /// Coalesces the bursts of updates a scan produces into one rebuild.
    private func scheduleRebuild() {
        guard rebuildTask == nil else { return }
        let delay: Duration = catalog.isEmpty ? .milliseconds(300) : .seconds(1)
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            // Cleared before building so changes arriving meanwhile schedule another.
            self.rebuildTask = nil
            self.catalogVersion += 1
            let version = self.catalogVersion
            let files = self.files
            let matches = self.matches
            // Grouping a large library is too slow for the main thread.
            let catalog = await Task.detached(priority: .userInitiated) {
                GalleryCatalog.build(files: files.values.sorted { $0.path < $1.path }, matches: matches)
            }.value
            guard version == self.catalogVersion else { return }
            self.apply(catalog)
        }
    }

    private func rebuildCatalog() {
        rebuildTask?.cancel()
        rebuildTask = nil
        catalogVersion += 1
        // Path order keeps grouping stable between rebuilds.
        apply(GalleryCatalog.build(files: files.values.sorted { $0.path < $1.path }, matches: matches))
    }

    private func apply(_ catalog: GalleryCatalog) {
        let previous = self.catalog
        self.catalog = catalog
        followTitles(from: previous)
        rebuildShelves()
        refreshSpotlight()
        revealPendingTitle()
    }

    /// A title's ID changes with its match. Open pages and the spotlight move
    /// to the new ID instead of going blank.
    private func followTitles(from previous: GalleryCatalog) {
        let current = { (path: String) in self.renamedPaths[path] ?? path }
        /// Where the files of a title that is gone went; nil if it is still there.
        let moved = { (title: GalleryTitle, path: String?) -> GalleryTitle? in
            guard self.catalog.paths(for: title).isEmpty else { return nil }
            return ([path].compactMap { $0 } + previous.paths(for: title)).lazy.compactMap { self.catalog.title(forPath: current($0)) }.first
        }
        let followed = path.map { route -> GalleryRoute in
            guard case let .title(title, focusPath) = route, let new = moved(title, focusPath) else { return route }
            movedTitle = new
            return .title(new, focusPath: focusPath.map(current))
        }
        if followed != path { path = followed }
        if let subject = spotlightSubject, let new = moved(subject.title, subject.path) {
            spotlightSubject = (new, subject.path.map(current), subject.watching)
        }
    }

    /// The title of an open page whose card changed underneath it: the wall it
    /// was opened from can't return focus to the old card by itself.
    func takeMovedTitle() -> GalleryTitle? {
        defer { movedTitle = nil }
        return movedTitle
    }

    private func rebuildShelves() {
        var shelves = GalleryShelves()
        let catalog = catalog
        let watch = watch
        let indexedMovies = catalog.movies.filter(\.isIndexed)
        let indexedShows = catalog.shows.filter(\.isIndexed)

        // Watching: one card per title with a resume point, on its newest one,
        // titles ordered by when any of their files was last played, so the one
        // just watched leads even if another of its episodes holds the card.
        // A show with nothing in progress keeps a card on its next episode
        // until every episode is watched.
        var resumePaths: [GalleryTitle: (path: String, saved: Date)] = [:]
        var lastPlayed: [GalleryTitle: Date] = [:]
        for path in Set(watch.progress.keys).union(watch.watched.keys).union(watch.opened.keys) {
            guard let title = catalog.title(forPath: path), catalog.isIndexed(title) else { continue }
            if let date = watch.lastActivity(path) { lastPlayed[title] = max(lastPlayed[title] ?? date, date) }
            guard case .inProgress = watch.status(path), let saved = watch.progress[path]?.updatedAt else { continue }
            if resumePaths[title].map({ saved > $0.saved }) ?? true { resumePaths[title] = (path, saved) }
        }
        let dismissals = store.watchingDismissals
        for (title, played) in lastPlayed where resumePaths[title] == nil {
            guard case let .show(id) = title, let show = catalog.show(id),
                  dismissals[id].map({ played > $0 }) ?? true,
                  let next = watch.upNext(in: show) else { continue }
            resumePaths[title] = (next.path, played)
        }
        let inProgress = resumePaths
            .map { title, resume in (resume.path, title, lastPlayed[title] ?? resume.saved) }
            .sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }
        shelves.playEntries = inProgress.map { path, title, date in
            GalleryPlayEntry(title: title, path: path, date: date, status: watch.status(path))
        }

        // Genres: by number of movies, artwork from the newest ones.
        var genreMovies: [Int: [GalleryMovie]] = [:]
        for movie in indexedMovies {
            for genre in movie.genreIDs { genreMovies[genre, default: []].append(movie) }
        }
        shelves.genres = genreMovies
            .compactMap { id, movies -> GalleryGenreTile? in
                guard let name = genreNames[id] else { return nil }
                let recent = movies.sorted { $0.addedAt > $1.addedAt }
                return GalleryGenreTile(
                    genre: TMDBGenre(id: id, name: name),
                    count: movies.count,
                    posters: Array(recent.compactMap(\.posterPath).prefix(3)),
                    backdrop: recent.lazy.compactMap(\.backdropPath).first
                )
            }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.genre.name < $1.genre.name }

        // Unwatched: untouched movies and shows not yet started, newest first.
        let untouched = { (path: String) in watch.status(path) == .unwatched }
        let unwatchedMovies = indexedMovies.filter { $0.paths.allSatisfy(untouched) }.map { (GalleryTitle.movie($0.id), $0.addedAt) }
        let unwatchedShows = indexedShows.filter { $0.paths.allSatisfy(untouched) }.map { (GalleryTitle.show($0.id), $0.addedAt) }
        shelves.unwatched = (unwatchedMovies + unwatchedShows).sorted { $0.1 > $1.1 }.map(\.0)

        shelves.shows = indexedShows.sorted { $0.addedAt > $1.addedAt }
        shelves.movies = indexedMovies.sorted { $0.addedAt > $1.addedAt }

        // Un-indexed: everything without an exact TMDB match, newest first.
        let unindexedMovies = catalog.movies.filter { !$0.isIndexed }.map { (GalleryTitle.movie($0.id), $0.addedAt) }
        let unindexedShows = catalog.shows.filter { !$0.isIndexed }.map { (GalleryTitle.show($0.id), $0.addedAt) }
        shelves.unindexed = (unindexedMovies + unindexedShows).sorted { $0.1 > $1.1 }.map(\.0)
        self.shelves = shelves
        publishTopShelf()
    }

    /// Hands the Watching shelf to the Top Shelf extension. An unloaded
    /// library has no shelf yet, so the last one published stays.
    private func publishTopShelf() {
        guard let topShelf, isLoaded else { return }
        let items = shelves.playEntries.prefix(10).compactMap { entry -> TopShelfWatchingItem? in
            guard let file = files[entry.path], let info = card(for: entry.title) else { return nil }
            let episode = catalog.episode(forPath: entry.path)?.episode.code
            let progress: (fraction: Double, detail: String)
            switch entry.status {
            case let .inProgress(fraction, remaining): progress = (fraction, GalleryFormat.remaining(remaining))
            case .unwatched where episode != nil: progress = (0, "Up Next")
            default: return nil
            }
            return TopShelfWatchingItem(
                path: entry.path,
                name: file.name,
                size: file.size,
                title: info.title,
                subtitle: [episode, progress.detail].compactMap { $0 }.joined(separator: " · "),
                imageURL: info.posterURL,
                progress: progress.fraction
            )
        }
        topShelf.publish(TopShelfWatchingSnapshot(baseURL: account.baseURL, username: account.username, items: items))
    }

    // MARK: Metadata

    private func loadGenres() {
        guard tmdb != nil else { return }
        Task { [weak self] in
            guard let self, let genres = await self.sharedDetail(
                SharedMetadataStore.Kind.genres, key: "movie", maxAge: 30 * 86_400, fetch: { try await $0.movieGenres() }
            ) else { return }
            self.genreNames = Dictionary(genres.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            self.rebuildShelves()
        }
    }

    /// Queues every title among `candidates` that has no fresh match.
    /// Titles matched before (in any session) are never looked up again.
    private func enqueueMatches<Files: Sequence>(for candidates: Files) where Files.Element == LibraryFile {
        guard tmdb != nil, matchesReady else { return }
        for file in candidates {
            let key = GalleryMatchKey.key(for: file.parsed)
            if let existing = matches[key], !existing.isStale() { continue }
            if matchingKeys.contains(key) { continue }
            if let queued = matchQueue[key] {
                if queued.year == nil, file.parsed.year != nil { matchQueue[key] = file.parsed }
                continue
            }
            matchQueue[key] = file.parsed
            unaskedKeys.insert(key)
        }
        updateMatchProgress()
        startMatching()
    }

    private func updateMatchProgress() {
        let remaining = matchingKeys.count + matchQueue.count
        matchProgress = remaining == 0 ? nil : (matchesDone, matchesDone + remaining)
    }

    private func startMatching() {
        guard matchTask == nil, !matchQueue.isEmpty, let tmdb else { return }
        let generation = matchGeneration
        let language = metadataLanguage
        matchTask = Task { [weak self] in
            await self?.runMatching(client: tmdb, language: language, generation: generation)
        }
    }

    // MARK: Sharing with other devices

    /// The app asks the server about titles it already knows this often at most,
    /// unless the viewer asks for an update.
    private static let syncInterval: TimeInterval = 60

    /// Picks up what other devices matched, refreshed or cleared, and sends
    /// the server matches only this device has.
    private func syncMatches(force: Bool = false) {
        guard let shared, tmdb != nil, matchesReady, syncTask == nil,
              force || Date().timeIntervalSince(lastSync) > Self.syncInterval else { return }
        let known = knownRevisions()
        // Before the first scan there is no title to ask about.
        guard !known.isEmpty else { return }
        lastSync = Date()
        let generation = matchGeneration
        let language = metadataLanguage
        syncTask = Task { [weak self] in
            await shared.recheckSupport()
            if let reply = try? await shared.matches(known: known, language: language) {
                await self?.reconcile(reply, language: language, generation: generation)
            }
            guard let self, self.matchGeneration == generation else { return }
            self.syncTask = nil
        }
    }

    /// The server's revision of every match in the library, 0 for those it
    /// has not seen.
    private func knownRevisions() -> [String: Int64] {
        var known: [String: Int64] = [:]
        for file in files.values {
            let key = GalleryMatchKey.key(for: file.parsed)
            if let match = matches[key] { known[key] = match.revision ?? 0 }
        }
        return known
    }

    /// Takes queued titles another device already looked up from the server,
    /// so only titles new to every device go to TMDB.
    private func adoptQueuedMatches(language: String, generation: Int) async {
        guard let shared else { return }
        while !unaskedKeys.isEmpty {
            var known: [String: Int64] = [:]
            for key in unaskedKeys where matchQueue[key] != nil { known[key] = matches[key]?.revision ?? 0 }
            unaskedKeys.removeAll()
            guard !known.isEmpty, let reply = try? await shared.matches(known: known, language: language) else { return }
            await reconcile(reply, language: language, generation: generation)
            guard matchGeneration == generation else { return }
        }
    }

    private func reconcile(_ reply: SharedMetadataStore.Matches, language: String, generation: Int) async {
        guard matchGeneration == generation else { return }
        var adopted: [String: GalleryMatch] = [:]
        var unsent: [String: GalleryMatch] = [:]
        var bases: [String: Int64] = [:]
        for (key, saved) in reply.found {
            if let mine = matches[key], mine.revision == nil, mine.supersedes(saved) {
                unsent[key] = mine
                bases[key] = saved.revision
            } else {
                adopted[key] = saved
            }
        }
        var cleared = Set<String>()
        for key in reply.missing where matchQueue[key] == nil && !matchingKeys.contains(key) {
            guard let mine = matches[key] else { continue }
            if mine.revision == nil { unsent[key] = mine } else { cleared.insert(key) }
        }
        adopt(adopted, language: language)
        upload(unsent, language: language, replacing: bases)

        // The server had these once: another device cleaned up. They are
        // looked up afresh, and stay on the shelves until an answer arrives.
        guard !cleared.isEmpty else { return }
        await responseCache.removeAll()
        guard matchGeneration == generation else { return }
        for file in files.values {
            let key = GalleryMatchKey.key(for: file.parsed)
            guard cleared.contains(key), !matchingKeys.contains(key), matchQueue[key]?.year == nil else { continue }
            matchQueue[key] = file.parsed
        }
        updateMatchProgress()
        startMatching()
    }

    /// Puts the server's matches in place of this device's.
    private func adopt(_ saved: [String: GalleryMatch], language: String) {
        guard !saved.isEmpty else { return }
        for (key, match) in saved {
            for id in [matches[key]?.tmdbID, match.tmdbID].compactMap({ $0 }) { forgetDetails(id, key: key) }
            matches[key] = match
            if !match.isStale() { matchQueue[key] = nil }
        }
        database.saveMatches(saved, language: language)
        updateMatchProgress()
        scheduleRebuild()
    }

    /// Whoever saved a new match may have refreshed its details with it.
    private func forgetDetails(_ id: Int, key: String) {
        if key.hasPrefix("movie|") {
            movieDetails[id] = nil
        } else {
            showDetails[id] = nil
            seasonDetails = seasonDetails.filter { !$0.key.hasPrefix("\(id)-") }
        }
    }

    /// Sends matches made here to the server. One that another device changed
    /// since the revision in `bases` gives way to that change, unless forced.
    /// What can't be sent now goes with the next sync.
    private func upload(_ made: [String: GalleryMatch], language: String, replacing bases: [String: Int64] = [:], force: Bool = false) {
        guard let shared, !made.isEmpty else { return }
        let generation = matchGeneration
        let previous = uploadTask
        uploadTask = Task { [weak self] in
            await previous?.value
            guard let results = try? await shared.save(made, replacing: bases, force: force, language: language),
                  let self, self.matchGeneration == generation else { return }
            for result in results {
                var sent: [String: GalleryMatch] = [:]
                for key in result.saved where self.matches[key] == made[key] {
                    self.matches[key]?.revision = result.revision
                    sent[key] = self.matches[key]
                }
                self.database.saveMatches(sent, language: language)
                self.adopt(result.conflicts, language: language)
            }
        }
    }

    // MARK: Matching

    /// Lookups wait on TMDB round trips, not the CPU, so many run at once;
    /// the client's gate keeps the requests themselves within TMDB's limits.
    static let concurrentMatches = 24
    /// Lookups failing in a row on the network before matching pauses: past
    /// this, TMDB is unreachable from here and every lookup would time out.
    static let unreachableAfter = 20

    /// Looks titles up many at a time, saving answers in small batches and
    /// refreshing the shelves as posters land. Titles queued meanwhile join in.
    private func runMatching(client: TMDBClient, language: String, generation: Int) async {
        var issue: String?
        var stopped = false
        var unsaved: [String: GalleryMatch] = [:]
        /// What each lookup set out to replace.
        var replaced: [String: GalleryMatch] = [:]
        let save = { [self] in
            database.saveMatches(unsaved, language: language)
            upload(unsaved, language: language, replacing: replaced.filter { unsaved[$0.key] != nil }.compactMapValues(\.revision))
            unsaved.removeAll()
        }
        var lastSave = Date()
        var networkFailures = 0
        await withTaskGroup(of: (String, Result<GalleryMatch, Error>).self) { group in
            var running = 0
            while true {
                if !stopped { await adoptQueuedMatches(language: language, generation: generation) }
                guard generation == matchGeneration else {
                    group.cancelAll()
                    return
                }
                while running < Self.concurrentMatches, !stopped, let next = matchQueue.popFirst() {
                    matchingKeys.insert(next.key)
                    replaced[next.key] = matches[next.key]
                    running += 1
                    group.addTask {
                        do {
                            return (next.key, .success(try await GalleryMatcher.match(next.value, client: client)))
                        } catch {
                            return (next.key, .failure(error))
                        }
                    }
                }
                guard running > 0, let reply = await group.next() else { break }
                let (key, result) = reply
                running -= 1
                guard generation == matchGeneration, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                matchingKeys.remove(key)
                matchesDone += 1
                switch result {
                case let .success(match):
                    networkFailures = 0
                    // A match picked by hand or by another device meanwhile stays.
                    if matches[key] == replaced[key] {
                        matches[key] = match
                        unsaved[key] = match
                    }
                case .failure(TMDBError.unauthorized):
                    issue = "TMDB rejected the API key. Check TMDB.local.plist."
                    // Every other lookup would fail the same way.
                    stopped = true
                    matchQueue.removeAll()
                case .failure(TMDBError.transport):
                    networkFailures += 1
                    issue = issue ?? "Some titles could not reach TMDB. They will retry on the next update."
                    if networkFailures >= Self.unreachableAfter, !stopped {
                        issue = "Can't reach TMDB from this network (requests time out). Matching is paused and resumes when you reopen the Gallery."
                        stopped = true
                        matchQueue.removeAll()
                    }
                case .failure:
                    issue = issue ?? "Some titles could not reach TMDB. They will retry on the next update."
                }
                updateMatchProgress()
                if unsaved.count >= 50 || Date().timeIntervalSince(lastSave) > 1 {
                    save()
                    lastSave = Date()
                }
                // Fill posters in as they land without rebuilding on every reply.
                scheduleRebuild()
            }
        }
        // A restart (language switch, clean-up) drops what this run has not saved.
        guard generation == matchGeneration else { return }
        save()
        matchTask = nil
        rebuildCatalog()
        if let issue { metadataIssue = issue }
        if matchQueue.isEmpty {
            matchesDone = 0
            if issue == nil { metadataIssue = nil }
            updateMatchProgress()
        } else {
            startMatching()
        }
    }
}

/// Picks the TMDB entry for a parsed title. Only an exact title match
/// counts: TMDB's title or original title must equal the file's title once
/// case, spacing and punctuation are ignored (in the metadata language, or
/// failing that in English). Anything else is left un-indexed.
enum GalleryMatcher {
    /// Stored with every match. Bump it whenever the rules below change so
    /// stored matches made under older rules are looked up again.
    static let version = 2

    static func match(_ parsed: ParsedMedia, client: TMDBClient) async throws -> GalleryMatch {
        let queries = MediaNameParser.searchQueries(for: parsed.title)
        let english = client.language.lowercased().hasPrefix("en")
        switch parsed.kind {
        case .movie:
            for query in queries {
                if let hit = try await findMovie(query, year: parsed.year, language: nil, client: client) {
                    return await movieMatch(hit, client: client)
                }
            }
            // English release names of foreign films: confirm the English
            // title, then take the entry in the viewer's language.
            guard !english else { break }
            for query in queries {
                guard let hit = try await findMovie(query, year: parsed.year, language: "en-US", client: client) else { continue }
                let localized = try await movieCandidates(query, year: parsed.year, language: nil, client: client).first { $0.id == hit.id }
                return await movieMatch(localized ?? hit, client: client)
            }
        case .episode:
            for query in queries {
                if let hit = try await findShow(query, year: parsed.year, language: nil, client: client) {
                    return await showMatch(hit, client: client)
                }
            }
            guard !english else { break }
            for query in queries {
                guard let hit = try await findShow(query, year: parsed.year, language: "en-US", client: client) else { continue }
                let localized = try await showCandidates(query, year: parsed.year, language: nil, client: client).first { $0.id == hit.id }
                return await showMatch(localized ?? hit, client: client)
            }
        }
        return .unmatched()
    }

    // MARK: Movies

    private static func findMovie(_ query: String, year: Int?, language: String?, client: TMDBClient) async throws -> TMDBMovieResult? {
        if let year, let hit = exactMovie(in: try await client.searchMovies(query: query, year: year, language: language), query: query) {
            return hit
        }
        return exactMovie(in: try await anyYearMovies(query, year: year, language: language, client: client), query: query)
    }

    /// The same searches `findMovie` runs (served from the response cache).
    private static func movieCandidates(_ query: String, year: Int?, language: String?, client: TMDBClient) async throws -> [TMDBMovieResult] {
        var results: [TMDBMovieResult] = []
        if let year { results += try await client.searchMovies(query: query, year: year, language: language) }
        results += try await anyYearMovies(query, year: year, language: language, client: client)
        return results
    }

    /// Unfiltered search; release years drift by one between regions and
    /// file names, so a known year still has to agree within one.
    private static func anyYearMovies(_ query: String, year: Int?, language: String?, client: TMDBClient) async throws -> [TMDBMovieResult] {
        try await client.searchMovies(query: query, year: nil, language: language).filter { result in
            guard let year, let found = result.releaseDate.flatMap({ Int($0.prefix(4)) }) else { return true }
            return abs(found - year) <= 1
        }
    }

    /// Among results whose title is exactly the query, the most-voted; ties
    /// keep TMDB's relevance order.
    static func exactMovie(in results: [TMDBMovieResult], query: String) -> TMDBMovieResult? {
        let key = MediaNameParser.key(for: query)
        guard !key.isEmpty else { return nil }
        return results
            .filter { MediaNameParser.key(for: $0.title ?? "") == key || MediaNameParser.key(for: $0.originalTitle ?? "") == key }
            .max { ($0.voteCount ?? 0) < ($1.voteCount ?? 0) }
    }

    private static func movieMatch(_ result: TMDBMovieResult, client: TMDBClient) async -> GalleryMatch {
        let match = GalleryMatch(
            tmdbID: result.id, title: result.title, overview: result.overview, posterPath: result.posterPath,
            backdropPath: result.backdropPath, genreIDs: result.genreIds ?? [], date: result.releaseDate,
            rating: result.voteAverage, matchedAt: Date()
        )
        return await withFallbackArtwork(match, client: client) { try await client.images(movieID: result.id) }
    }

    // MARK: Shows

    private static func findShow(_ query: String, year: Int?, language: String?, client: TMDBClient) async throws -> TMDBShowResult? {
        if let year, let hit = exactShow(in: try await client.searchShows(query: query, year: year, language: language), query: query, year: year) {
            return hit
        }
        // A year in an episode's name may be the season's, not the show's
        // first air date, so here it only breaks ties.
        return exactShow(in: try await client.searchShows(query: query, year: nil, language: language), query: query, year: year)
    }

    private static func showCandidates(_ query: String, year: Int?, language: String?, client: TMDBClient) async throws -> [TMDBShowResult] {
        var results: [TMDBShowResult] = []
        if let year { results += try await client.searchShows(query: query, year: year, language: language) }
        results += try await client.searchShows(query: query, year: nil, language: language)
        return results
    }

    /// Among results whose name is exactly the query, the most-voted one
    /// first aired within a year of `year`, else the most-voted overall.
    static func exactShow(in results: [TMDBShowResult], query: String, year: Int?) -> TMDBShowResult? {
        let key = MediaNameParser.key(for: query)
        guard !key.isEmpty else { return nil }
        let exact = results.filter { MediaNameParser.key(for: $0.name ?? "") == key || MediaNameParser.key(for: $0.originalName ?? "") == key }
        let mostVoted = { (candidates: [TMDBShowResult]) in candidates.max { ($0.voteCount ?? 0) < ($1.voteCount ?? 0) } }
        if let year {
            let near = exact.filter { result in
                guard let found = result.firstAirDate.flatMap({ Int($0.prefix(4)) }) else { return false }
                return abs(found - year) <= 1
            }
            if let pick = mostVoted(near) { return pick }
        }
        return mostVoted(exact)
    }

    private static func showMatch(_ result: TMDBShowResult, client: TMDBClient) async -> GalleryMatch {
        let match = GalleryMatch(
            tmdbID: result.id, title: result.name, overview: result.overview, posterPath: result.posterPath,
            backdropPath: result.backdropPath, genreIDs: result.genreIds ?? [], date: result.firstAirDate,
            rating: result.voteAverage, matchedAt: Date()
        )
        return await withFallbackArtwork(match, client: client) { try await client.images(showID: result.id) }
    }

    /// Localized search results omit artwork that only exists in other
    /// languages; borrow it (viewer's language, then English, then textless).
    static func withFallbackArtwork(
        _ match: GalleryMatch,
        client: TMDBClient,
        images: () async throws -> TMDBImageSet
    ) async -> GalleryMatch {
        guard match.posterPath == nil || match.backdropPath == nil, let set = try? await images() else { return match }
        let primary = String(client.language.prefix(2))
        var updated = match
        updated.posterPath = match.posterPath ?? TMDBImageSet.best(set.posters, languages: [primary, "en", nil])
        updated.backdropPath = match.backdropPath ?? TMDBImageSet.best(set.backdrops, languages: [nil, "en", primary])
        return updated
    }
}
