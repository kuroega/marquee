import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

@MainActor
final class AppContainer: ObservableObject {
    enum Route {
        case connection
        case browser
    }

    @Published private(set) var route: Route = .connection
    @Published private(set) var browserViewModel: BrowserViewModel?
    @Published private(set) var playerCoordinator: PlayerCoordinator?
    @Published private(set) var recentsViewModel: RecentsViewModel?
    @Published private(set) var galleryViewModel: GalleryViewModel?
    @Published private(set) var logoutError: String?
    @Published private(set) var isRestoringSession = true


    let connectionViewModel: ConnectionViewModel
    /// Backing store for view preferences such as the home mode and layout.
    let appStorage: UserDefaults

    /// Downloaded copies the player uses in place of the server's stream.
    weak var localMedia: (any LocalMediaProviding)? {
        didSet { playerCoordinator?.localMedia = localMedia }
    }

    private let clientFactory: AListClientFactory
    private let controllerFactory: @MainActor () -> any PlayerControlling
    private let nativeControllerFactory: @MainActor () -> (any PlayerControlling)?
    private let mpvControllerFactory: (@MainActor () -> any PlayerControlling)?
    private let subtitleDataLoader: @Sendable (URL) async throws -> Data
    private let subtitleAppearanceStore: SubtitleAppearanceStore
    private let makeOnlineSubtitles: @MainActor ((any SubtitleGateway)?) -> OnlineSubtitleSearch
    let downloadedSubtitleStore: DownloadedSubtitleStore
    private let playbackProgressStore: PlaybackProgressStore
    private let playbackSettingsStore: PlaybackSettingsStore
    private let recentItemsStore: RecentItemsStore
    private let tmdbAPIKey: String?
    private let galleryCacheDirectory: URL?
    private let topShelf: TopShelfWatchingStore?
    /// Syncs watch history with the user's other devices; nil without iCloud.
    let watchHistorySync: WatchHistorySync?
    private let cloudTransport: CloudWatchHistoryTransport?
    /// A Top Shelf card's request, held until a session is active.
    private var pendingLink: TopShelfLink?
    private var didAttemptRestore = false
    private var activeObserver: AnyCancellable?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let credentialStore: any CredentialStore
        let preferences: ConnectionPreferences
        let subtitleAppearanceStore: SubtitleAppearanceStore
        let clientFactory: AListClientFactory
        let controllerFactory: @MainActor () -> any PlayerControlling
        // Real servers only: fixtures play on the fixture controller alone.
        var nativeControllerFactory: @MainActor () -> (any PlayerControlling)? = { NativePlayerControllerAdapter() }
        var mpvControllerFactory: (@MainActor () -> any PlayerControlling)? = { MPVPlayerControllerAdapter() }
        let subtitleDataLoader: @Sendable (URL) async throws -> Data
        let playbackProgressStore: PlaybackProgressStore
        let playbackSettingsStore: PlaybackSettingsStore
        let recentItemsStore: RecentItemsStore
        let appStorage: UserDefaults
        var tmdbAPIKey = TMDBConfiguration.apiKey()
        var galleryCacheDirectory: URL?
        var topShelf = TopShelfWatchingStore.shared()
        var makeOnlineSubtitles: @MainActor ((any SubtitleGateway)?) -> OnlineSubtitleSearch = { OnlineSubtitleSearch(gateway: $0) }
        var downloadedSubtitleStore = DownloadedSubtitleStore()

#if DEBUG
        if arguments.contains("ui-testing") {
            let defaults = UserDefaults(suiteName: "com.alist.tv.ui-testing")!
            defaults.removePersistentDomain(forName: "com.alist.tv.ui-testing")
            let memoryStore = InMemoryCredentialStore()
            let fixtureAPI = FixtureAListAPI()
            credentialStore = memoryStore
            preferences = ConnectionPreferences(defaults: defaults)
            subtitleAppearanceStore = SubtitleAppearanceStore(defaults: defaults)
            playbackProgressStore = PlaybackProgressStore(defaults: defaults)
            playbackSettingsStore = PlaybackSettingsStore(defaults: defaults)
            recentItemsStore = RecentItemsStore(defaults: defaults)
            appStorage = defaults
            clientFactory = { _, _ in fixtureAPI }
            controllerFactory = { FixturePlayerController(autoCompletesPlayback: arguments.contains("ui-testing-autoplay")) }
            nativeControllerFactory = { nil }
            mpvControllerFactory = nil
            subtitleDataLoader = FixtureSubtitleDataLoader.load
            // UI tests stay offline and never reuse a real library index.
            tmdbAPIKey = nil
            galleryCacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("gallery-ui-testing-\(UUID().uuidString)")
            topShelf = nil
            let subtitleKeys = InMemoryCredentialStore()
            makeOnlineSubtitles = { _ in
                OnlineSubtitleSearch(
                    provider: FixtureOnlineSubtitles(),
                    keys: SubtitleServiceKeys(store: { $0 == .assrt ? subtitleKeys : InMemoryCredentialStore() }, builtIn: [.openSubtitles: "fixture"]),
                    languageStore: SubtitleLanguageStore(defaults: defaults)
                )
            }
            downloadedSubtitleStore = DownloadedSubtitleStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("subtitles-ui-testing-\(UUID().uuidString)"))
        } else {
            let sessionStore = SessionCredentialStore(backing: KeychainCredentialStore())
            credentialStore = sessionStore
            preferences = ConnectionPreferences()
            subtitleAppearanceStore = SubtitleAppearanceStore()
            playbackProgressStore = PlaybackProgressStore()
            playbackSettingsStore = PlaybackSettingsStore()
        recentItemsStore = RecentItemsStore()
        appStorage = .standard
            clientFactory = { baseURL, clientID in
                AListClient(
                    baseURL: baseURL,
                    clientID: clientID,
                    tokenProvider: { sessionStore.currentToken }
                )
            }
            controllerFactory = { VLCPlayerControllerAdapter() }
            subtitleDataLoader = PlayerCoordinator.loadSubtitleData
        }
#else
        let sessionStore = SessionCredentialStore(backing: KeychainCredentialStore())
        credentialStore = sessionStore
        preferences = ConnectionPreferences()
        subtitleAppearanceStore = SubtitleAppearanceStore()
        playbackProgressStore = PlaybackProgressStore()
        playbackSettingsStore = PlaybackSettingsStore()
        recentItemsStore = RecentItemsStore()
        appStorage = .standard
        clientFactory = { baseURL, clientID in
            AListClient(
                baseURL: baseURL,
                clientID: clientID,
                tokenProvider: { sessionStore.currentToken }
            )
        }
        controllerFactory = { VLCPlayerControllerAdapter() }
        subtitleDataLoader = PlayerCoordinator.loadSubtitleData
#endif

        self.clientFactory = clientFactory
        self.controllerFactory = controllerFactory
        self.nativeControllerFactory = nativeControllerFactory
        self.mpvControllerFactory = mpvControllerFactory
        self.subtitleDataLoader = subtitleDataLoader
        self.subtitleAppearanceStore = subtitleAppearanceStore
        self.makeOnlineSubtitles = makeOnlineSubtitles
        self.downloadedSubtitleStore = downloadedSubtitleStore
        self.playbackProgressStore = playbackProgressStore
        self.playbackSettingsStore = playbackSettingsStore
        self.recentItemsStore = recentItemsStore
        self.appStorage = appStorage
        self.tmdbAPIKey = tmdbAPIKey
        self.galleryCacheDirectory = galleryCacheDirectory
        self.topShelf = topShelf
        let isTesting = arguments.contains("ui-testing") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isTesting, let containerID = CloudWatchHistoryTransport.containerIdentifier {
            let sync = WatchHistorySync(
                progressStore: playbackProgressStore,
                recentItemsStore: recentItemsStore,
                engineStore: PlaybackEngineStore(defaults: appStorage),
                defaults: appStorage,
                fileURL: WatchHistorySync.defaultFileURL()
            )
            watchHistorySync = sync
            cloudTransport = CloudWatchHistoryTransport(
                containerIdentifier: containerID, sync: sync, stateURL: CloudWatchHistoryTransport.defaultStateURL()
            )
        } else {
            watchHistorySync = nil
            cloudTransport = nil
        }
        connectionViewModel = ConnectionViewModel(
            preferences: preferences,
            credentialStore: credentialStore,
            clientFactory: clientFactory
        )
#if canImport(UIKit)
        let didBecomeActive = UIApplication.didBecomeActiveNotification
#else
        let didBecomeActive = NSApplication.didBecomeActiveNotification
#endif
        activeObserver = NotificationCenter.default.publisher(for: didBecomeActive).sink { [weak self] _ in
            self?.galleryViewModel?.appDidBecomeActive()
        }
    }

    func restoreSession() async {
        guard !didAttemptRestore else { return }
        didAttemptRestore = true
        defer { isRestoringSession = false }
        await connectionViewModel.restore()
        activateConnectedSessionIfAvailable()
    }

    func retrySessionRecovery() async {
        await connectionViewModel.restore()
        activateConnectedSessionIfAvailable()
    }

    func submit(serverURL: String, username: String, password: String) async {
        await connectionViewModel.submit(serverURL: serverURL, username: username, password: password)
        activateConnectedSessionIfAvailable()
    }

    func submitOTP(_ code: String) async {
        await connectionViewModel.submitOTP(code)
        activateConnectedSessionIfAvailable()
    }
    func logout() {
        do {
            try connectionViewModel.clearSession()
        } catch {
            logoutError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        clearActiveSession()
    }

    func dismissLogoutError() {
        logoutError = nil
    }

    /// Handles a Top Shelf card's Play (resume now) or select (show the title).
#if DEBUG
    /// DEBUG launch actions for checking playback in the Simulator, whose
    /// Zhuyin keyboard makes typing a password impractical:
    /// `-debug-sign-in` signs in with `MARQUEE_DEBUG_SERVER`,
    /// `MARQUEE_DEBUG_USERNAME` and `MARQUEE_DEBUG_PASSWORD` (a local test
    /// server's account), and `-debug-play <path>` opens that file.
    func runDebugLaunchActions(arguments: [String] = ProcessInfo.processInfo.arguments, environment: [String: String] = ProcessInfo.processInfo.environment) async {
        if arguments.contains("-debug-sign-in"), route == .connection,
           let server = environment["MARQUEE_DEBUG_SERVER"], let username = environment["MARQUEE_DEBUG_USERNAME"],
           let password = environment["MARQUEE_DEBUG_PASSWORD"] {
            await submit(serverURL: server, username: username, password: password)
        }
        if let index = arguments.firstIndex(of: "-debug-play"), arguments.indices.contains(index + 1), let player = playerCoordinator {
            let path = arguments[index + 1]
            let object = AListObject(virtualPath: path, name: (path as NSString).lastPathComponent, size: 0, isDirectory: false, type: AListFileType.video.rawValue)
            await player.play(object: object)
        }
    }
#endif

    func open(_ url: URL) {
        guard let link = TopShelfLink(url: url) else { return }
        pendingLink = link
        openPendingLink()
    }

    private func openPendingLink() {
        guard let link = pendingLink, route == .browser,
              let player = playerCoordinator, let gallery = galleryViewModel,
              let connection = connectionViewModel.activeConnection else { return }
        pendingLink = nil
        // Cards only ever stand for the signed-in account's files.
        guard let snapshot = topShelf?.snapshot(),
              snapshot.baseURL == connection.baseURL.absoluteString, snapshot.username == connection.username,
              let item = snapshot.items.first(where: { $0.path == link.path }) else { return }
        switch link {
        case .play:
            let object = AListObject(virtualPath: item.path, name: item.name, size: item.size, isDirectory: false, type: AListFileType.video.rawValue)
            Task { await player.play(object: object, resuming: true) }
        case .show:
            player.isPresented = false
            appStorage.set(HomeMode.gallery.rawValue, forKey: HomeMode.storageKey)
            gallery.reveal(path: item.path)
        }
    }



    private func activateConnectedSessionIfAvailable() {
        guard connectionViewModel.state == .connected,
              let api = connectionViewModel.activeAPI,
              let connection = connectionViewModel.activeConnection else { return }

        let player = makePlayer(
            api: api,
            connection: connection,
            onUnauthorized: { [weak self] in self?.handleUnauthorized() },
            onPlaybackStarted: { [weak self] object in self?.recentsViewModel?.recordOpen(object) }
        )
        playerCoordinator = player
        recentsViewModel = RecentsViewModel(
            store: recentItemsStore,
            progressStore: playbackProgressStore,
            baseURL: connection.baseURL,
            username: connection.username,
            onOpen: { [weak player] object in await player?.play(object: object) }
        )
        browserViewModel = BrowserViewModel(
            api: api,
            onPlay: { [weak player] object in await player?.play(object: object) },
            onUnauthorized: { [weak self] in self?.handleUnauthorized() }
        )
        galleryViewModel = GalleryViewModel(
            api: api,
            store: GalleryLibraryStore(baseURL: connection.baseURL, username: connection.username, defaults: appStorage, directory: galleryCacheDirectory),
            progressStore: playbackProgressStore,
            recentItemsStore: recentItemsStore,
            baseURL: connection.baseURL,
            username: connection.username,
            tmdbAPIKey: tmdbAPIKey,
            topShelf: topShelf,
            onPlay: { [weak player] object in await player?.play(object: object) },
            onUnauthorized: { [weak self] in self?.handleUnauthorized() }
        )
        player.nowPlayingMetadataProvider = { [weak self] object in
            object.virtualPath.flatMap { self?.galleryViewModel?.nowPlayingMetadata(forPath: $0) }
        }
        if let sync = watchHistorySync {
            sync.libraryIndex = { [weak self] in self?.galleryViewModel?.watchHistoryIndex() ?? .empty }
            sync.onRemoteChange = { [weak self] in
                self?.recentsViewModel?.reload()
                self?.galleryViewModel?.reloadWatchState()
            }
            galleryViewModel?.onIndexChanged = { [weak sync] in sync?.libraryIndexDidChange() }
            sync.activate(WatchHistorySync.Account(baseURL: connection.baseURL.absoluteString, username: connection.username))
        }
        route = .browser
        openPendingLink()
    }

    private func makePlayer(
        api: any AListAPI,
        connection: StoredConnection,
        onUnauthorized: @escaping @MainActor () async -> Void,
        onPlaybackStarted: @escaping @MainActor (AListObject) -> Void
    ) -> PlayerCoordinator {
        let player = PlayerCoordinator(
            api: api,
            controller: controllerFactory(),
            nativeController: nativeControllerFactory(),
            nativePlaysDolbyVision: NativePlayerControllerAdapter.isSupported,
            mpvControllerFactory: mpvControllerFactory,
            engineStore: PlaybackEngineStore(defaults: appStorage),
            progressStore: playbackProgressStore,
            subtitleAppearanceStore: subtitleAppearanceStore,
            playbackSettingsStore: playbackSettingsStore,
            skipSegmentsStore: SkipSegmentsStore(defaults: appStorage),
            onlineSubtitles: makeOnlineSubtitles(api as? any SubtitleGateway),
            downloadedSubtitleStore: downloadedSubtitleStore,
            baseURL: connection.baseURL,
            username: connection.username,
            onUnauthorized: onUnauthorized,
            onPlaybackStarted: onPlaybackStarted,
            subtitleDataLoader: subtitleDataLoader
        )
#if os(iOS)
        player.offersResumePrompt = false
#endif
        player.localMedia = localMedia
        return player
    }

    /// A player for downloaded files while signed out or offline, under the
    /// remembered account so resume points carry over. It never signs out:
    /// a server that can't be reached is the reason it exists.
    func makeOfflinePlayer() -> PlayerCoordinator? {
        guard let connection = connectionViewModel.rememberedConnection else { return nil }
        return makePlayer(
            api: clientFactory(connection.baseURL, connection.clientID),
            connection: connection,
            onUnauthorized: {},
            onPlaybackStarted: { [weak self] object in
                _ = self?.recentItemsStore.recordOpen(object, account: RecentItemsAccount(baseURL: connection.baseURL.absoluteString, username: connection.username))
            }
        )
    }

    private func handleUnauthorized() {
        try? connectionViewModel.clearSession()
        clearActiveSession()
    }

    private func clearActiveSession() {
        playerCoordinator?.playerDidDisappear()
        watchHistorySync?.deactivate()
        playerCoordinator = nil
        browserViewModel = nil
        recentsViewModel = nil
        galleryViewModel = nil
        route = .connection
        topShelf?.publish(nil)
    }
}
