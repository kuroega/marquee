import SwiftUI

/// Sidebar sections of the library window.
enum MacSection: String, CaseIterable, Identifiable {
    case home, movies, shows, unwatched, recents, browse

    static let storageKey = "com.marquee.mac.section"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .unwatched: "Unwatched"
        case .recents: "Recents"
        case .browse: "Browse"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .movies: "film"
        case .shows: "tv"
        case .unwatched: "eye.slash"
        case .recents: "clock"
        case .browse: "folder"
        }
    }

    var collection: GalleryCollection? {
        switch self {
        case .movies: .movies
        case .shows: .shows
        case .unwatched: .unwatched
        default: nil
        }
    }

    var isGallery: Bool { self != .recents && self != .browse }

    static let library: [MacSection] = [.home, .movies, .shows, .unwatched]
    static let files: [MacSection] = [.recents, .browse]
}

/// The signed-in library window: a source-list sidebar and a detail column
/// with its own navigation stack, and the player in a separate window.
struct MacLibraryView: View {
    @ObservedObject var browser: BrowserViewModel
    @ObservedObject var recents: RecentsViewModel
    @ObservedObject var gallery: GalleryViewModel
    @ObservedObject var navigator: GalleryNavigator
    @ObservedObject var player: PlayerCoordinator
    let connection: StoredConnection?
    let onLogout: () -> Void

    @AppStorage(MacSection.storageKey) private var sectionRaw = MacSection.home.rawValue
    @State private var search = ""
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var section: MacSection { MacSection(rawValue: sectionRaw) ?? .home }

    private var selection: Binding<MacSection?> {
        Binding(
            get: { section },
            set: { newValue in
                guard let newValue, newValue != section else { return }
                navigator.path.removeAll()
                search = ""
                sectionRaw = newValue.rawValue
            }
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            NavigationStack(path: $navigator.path) {
                sectionContent
                    .navigationDestination(for: GalleryRoute.self, destination: destination)
            }
        }
        .toolbar { toolbar }
        .modifier(MacMatchPresentation(presenter: gallery.matchPresenter, gallery: gallery))
        .environment(\.macActions, actions)
        .focusedSceneValue(\.macActions, actions)
        .onAppear {
            gallery.onAppear()
#if DEBUG
            applyDebugLaunchArguments()
#endif
        }
        .onChange(of: player.isPresented) { _, presented in
            if presented {
                openWindow(id: MacWindowID.player)
            } else {
                dismissWindow(id: MacWindowID.player)
            }
        }
        .onChange(of: player.isPresented) { _, presented in
            // Resume points change when the player closes; refresh the shelves.
            if !presented {
                recents.reload()
                gallery.reloadWatchState()
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: selection) {
            Section("Library") {
                ForEach(MacSection.library) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
            Section("Files") {
                ForEach(MacSection.files) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .tag(item)
                }
            }
            if !gallery.roots.isEmpty {
                Section("Library Folders") {
                    ForEach(gallery.roots, id: \.self) { root in
                        Button {
                            actions.revealFolder(root)
                        } label: {
                            Label(root == "/" ? "All Storages" : (root as NSString).lastPathComponent, systemImage: "folder.badge.gearshape")
                        }
                        .buttonStyle(.plain)
                        .help(root)
                        .contextMenu {
                            Button("Remove from Library", role: .destructive) { gallery.removeRoot(root) }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { sidebarStatus }
    }

    private func badge(for item: MacSection) -> Int {
        item == .unwatched ? gallery.shelves.unwatched.count : 0
    }

    @ViewBuilder private var sidebarStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch gallery.phase {
            case let .scanning(progress):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Scanning \(progress.foldersScanned) folders…")
                }
            case let .failed(message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            default:
                if let progress = gallery.matchProgress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                        Text("Matching \(progress.done) of \(progress.total)")
                    }
                    .controlSize(.small)
                } else if let lastScan = gallery.lastScan {
                    Text("Updated \(lastScan, format: .relative(presentation: .named))")
                }
            }
            if let issue = gallery.metadataIssue ?? gallery.libraryIssue {
                Text(issue).foregroundStyle(.orange).lineLimit(3)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    // MARK: Content

    @ViewBuilder private var sectionContent: some View {
        switch section {
        case .home:
            MacHomeView(gallery: gallery)
                .navigationTitle("Home")
        case .movies, .shows, .unwatched:
            MacPosterGridView(gallery: gallery, collection: section.collection ?? .movies, search: search)
                .navigationTitle(section.title)
                .searchable(text: $search, placement: .toolbar, prompt: "Search \(section.title)")
        case .recents:
            MacRecentsView(recents: recents)
                .navigationTitle("Recents")
        case .browse:
            MacBrowserView(browser: browser, gallery: gallery)
        }
    }

    @ViewBuilder private func destination(_ route: GalleryRoute) -> some View {
        switch route {
        case let .title(title, focusPath):
            MacTitleDetailView(gallery: gallery, title: title, focusPath: focusPath)
                .id(title)
        case let .collection(collection):
            MacPosterGridView(gallery: gallery, collection: collection, search: "")
                .navigationTitle(gallery.collectionTitle(collection))
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if let connection {
                    Text("\(connection.username) @ \(connection.baseURL.host() ?? connection.baseURL.absoluteString)")
                }
                Divider()
                SettingsLink { Text("Settings…") }
                Button("Sign Out", role: .destructive, action: onLogout)
            } label: {
                Label("Account", systemImage: "person.crop.circle")
            }
            .help("Account")
        }
    }

#if DEBUG
    /// `-mac-section <name>` opens a sidebar section, `-mac-reveal <path>`
    /// opens the library title holding a file, `-mac-engine <engine>`
    /// switches the video `-debug-play` started and `-mac-stats` opens its
    /// Stats for Nerds, for screenshots and checks.
    private func applyDebugLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        if let raw = value(after: "-mac-section"), let target = MacSection(rawValue: raw) {
            sectionRaw = target.rawValue
        }
        if let raw = value(after: "-mac-engine"), let engine = PlaybackEngine(rawValue: raw) {
            Task {
                for _ in 0..<40 where !player.isPresented {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                player.selectEngine(engine)
            }
        }
        if arguments.contains("-mac-stats") {
            Task {
                for _ in 0..<40 where !player.isPresented {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                // Past any `-mac-engine` switch, which replaces the controller.
                try? await Task.sleep(for: .seconds(2))
                player.controller.setDiagnosticsEnabled(true)
            }
        }
        if let path = value(after: "-mac-reveal") {
            Task {
                // A fresh library is empty until its first scan lands.
                for _ in 0..<40 where gallery.catalog.title(forPath: path) == nil {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                gallery.reveal(path: path)
            }
        }
        if arguments.contains("-mac-fix-match") {
            Task {
                for _ in 0..<40 where gallery.shelves.unindexed.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if let title = gallery.shelves.unindexed.first { gallery.searchMetadata(for: title) }
            }
        }
    }
#endif

    // MARK: Actions

    private var actions: MacActions {
        MacActions(
            select: { selection.wrappedValue = $0 },
            reveal: { object in
                browser.reveal(object)
                navigator.path.removeAll()
                sectionRaw = MacSection.browse.rawValue
            },
            revealFolder: { path in
                navigator.path.removeAll()
                sectionRaw = MacSection.browse.rawValue
                browser.navigate(to: path)
            },
            refresh: {
                if section == .browse { browser.refresh() } else if section == .recents { recents.reload() } else { gallery.updateLibrary() }
            },
            goBack: {
                if !navigator.path.isEmpty {
                    navigator.path.removeLast()
                } else if section == .browse {
                    browser.moveToParent()
                }
            }
        )
    }
}

/// Actions shared between the library window's views and the menu bar.
struct MacActions {
    var select: (MacSection) -> Void = { _ in }
    var reveal: (AListObject) -> Void = { _ in }
    var revealFolder: (String) -> Void = { _ in }
    var refresh: () -> Void = {}
    var goBack: () -> Void = {}
}

private struct MacActionsKey: EnvironmentKey {
    static let defaultValue = MacActions()
}

extension EnvironmentValues {
    var macActions: MacActions {
        get { self[MacActionsKey.self] }
        set { self[MacActionsKey.self] = newValue }
    }
}

extension FocusedValues {
    @Entry var macActions: MacActions?
}
