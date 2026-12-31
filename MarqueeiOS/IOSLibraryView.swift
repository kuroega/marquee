import SwiftUI

/// Tabs of the signed-in app.
enum IOSTab: String, Hashable {
    case gallery, files, recents, downloads, settings

    static let storageKey = "com.marquee.ios.tab"
}

/// The signed-in app: a tab bar whose tabs each keep their own navigation
/// stack, so every pushed screen has a back button and swipe-back. The player
/// covers the whole screen while it plays.
struct IOSLibraryView: View {
    @ObservedObject var container: AppContainer
    @ObservedObject var browser: BrowserViewModel
    @ObservedObject var recents: RecentsViewModel
    @ObservedObject var gallery: GalleryViewModel
    @ObservedObject var navigator: GalleryNavigator
    @ObservedObject var player: PlayerCoordinator
    @EnvironmentObject private var downloads: DownloadStore

    @AppStorage(IOSTab.storageKey) private var tab = IOSTab.gallery

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $navigator.path) {
                IOSHomeView(gallery: gallery)
                    .navigationDestination(for: GalleryRoute.self, destination: galleryDestination)
            }
            .tabItem { Label("Gallery", systemImage: "film.stack") }
            .tag(IOSTab.gallery)

            IOSFilesTab(browser: browser, gallery: gallery)
                .tabItem { Label("Files", systemImage: "folder") }
                .tag(IOSTab.files)

            NavigationStack {
                IOSRecentsView(recents: recents)
            }
            .tabItem { Label("Recents", systemImage: "clock") }
            .tag(IOSTab.recents)

            NavigationStack {
                IOSDownloadsView(
                    downloads: downloads,
                    play: { object in Task { await player.play(object: object) } },
                    showInFiles: { actions.reveal($0) }
                )
            }
            .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
            .tag(IOSTab.downloads)

            NavigationStack {
                IOSSettingsView(container: container, gallery: gallery, player: player)
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
            .tag(IOSTab.settings)
        }
        .environment(\.iosActions, actions)
        .modifier(IOSMatchPresentation(presenter: gallery.matchPresenter, gallery: gallery))
        .onAppear {
            gallery.onAppear()
#if DEBUG
            applyDebugLaunchArguments()
#endif
        }
        .onChange(of: player.isPresented) { _, presented in
            // Resume points change when the player closes; refresh the shelves.
            if !presented {
                recents.reload()
                gallery.reloadWatchState()
            }
        }
        .onChange(of: navigator.path) { _, path in
            // `GalleryViewModel.reveal(path:)` pushes a title from anywhere.
            if !path.isEmpty, tab != .gallery { tab = .gallery }
        }
        .fullScreenCover(isPresented: $player.isPresented) {
            IOSPlayerScreen(coordinator: player)
        }
    }

    @ViewBuilder private func galleryDestination(_ route: GalleryRoute) -> some View {
        switch route {
        case let .title(title, focusPath):
            IOSTitleDetailView(gallery: gallery, title: title, focusPath: focusPath)
                .id(title)
        case let .collection(collection):
            IOSPosterGridView(gallery: gallery, collection: collection)
        }
    }

    private var actions: IOSActions {
        IOSActions(
            select: { tab = $0 },
            reveal: { object in
                browser.reveal(object)
                tab = .files
            },
            revealFolder: { path in
                browser.navigate(to: path)
                tab = .files
            }
        )
    }

#if DEBUG
    /// `-ios-tab <name>` opens a tab and `-ios-reveal <path>` opens the
    /// library title holding a file, for screenshots and checks.
    private func applyDebugLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        if let raw = value(after: "-ios-tab"), let target = IOSTab(rawValue: raw) {
            tab = target
        }
        if let path = value(after: "-ios-reveal") {
            Task {
                // A fresh library is empty until its first scan lands.
                for _ in 0..<40 where gallery.catalog.title(forPath: path) == nil {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                gallery.reveal(path: path)
            }
        }
    }
#endif
}

/// Cross-tab actions for the views inside the tabs.
struct IOSActions {
    var select: (IOSTab) -> Void = { _ in }
    var reveal: (AListObject) -> Void = { _ in }
    var revealFolder: (String) -> Void = { _ in }
}

private struct IOSActionsKey: EnvironmentKey {
    static let defaultValue = IOSActions()
}

extension EnvironmentValues {
    var iosActions: IOSActions {
        get { self[IOSActionsKey.self] }
        set { self[IOSActionsKey.self] = newValue }
    }
}
