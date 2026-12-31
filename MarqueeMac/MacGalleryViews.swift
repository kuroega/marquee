import SwiftUI

// MARK: - Home

/// The Home page: a hero for what you're watching, then horizontal shelves.
struct MacHomeView: View {
    @ObservedObject var gallery: GalleryViewModel
    @Environment(\.macActions) private var actions

    var body: some View {
        Group {
            if gallery.catalog.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        if let hero = gallery.shelves.playEntries.first {
                            MacHeroBanner(gallery: gallery, entry: hero)
                        }
                        if gallery.shelves.playEntries.count > 1 {
                            shelf("Continue Watching", see: nil) {
                                ForEach(gallery.shelves.playEntries) { entry in
                                    MacWatchingCard(gallery: gallery, entry: entry)
                                }
                            }
                        }
                        titleShelf("Unwatched", titles: gallery.shelves.unwatched, see: .unwatched)
                        titleShelf("TV Shows", titles: gallery.shelves.shows.map { .show($0.id) }, see: .shows)
                        titleShelf("Movies", titles: gallery.shelves.movies.map { .movie($0.id) }, see: .movies)
                        if !gallery.shelves.genres.isEmpty {
                            shelf("Genres", see: nil) {
                                ForEach(gallery.shelves.genres) { tile in
                                    MacGenreTile(tile: tile)
                                }
                            }
                        }
                        if !gallery.shelves.unindexed.isEmpty {
                            titleShelf("Not Matched", titles: gallery.shelves.unindexed, collection: .unindexed)
                        }
                    }
                    .padding(.vertical, 20)
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button(action: gallery.updateLibrary) {
                    Label("Update Library", systemImage: "arrow.clockwise")
                }
                .disabled(gallery.isScanning)
                .help("Look for new videos in your library folders")
            }
        }
    }

    @ViewBuilder
    private func titleShelf(_ name: String, titles: [GalleryTitle], see section: MacSection? = nil, collection: GalleryCollection? = nil) -> some View {
        if !titles.isEmpty {
            shelf(name, see: section, collection: collection) {
                ForEach(titles.prefix(30), id: \.self) { title in
                    NavigationLink(value: GalleryRoute.title(title)) {
                        MacPosterCard(gallery: gallery, title: title, width: 150)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func shelf<Content: View>(_ name: String, see section: MacSection?, collection: GalleryCollection? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.title2.bold())
                Spacer()
                if let section {
                    Button("See All") { actions.select(section) }
                        .buttonStyle(.link)
                } else if let collection {
                    NavigationLink("See All", value: GalleryRoute.collection(collection))
                        .buttonStyle(.link)
                }
            }
            .padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    content()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch gallery.phase {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .scanning(progress):
            ContentUnavailableView {
                Label("Building Your Library", systemImage: "film.stack")
            } description: {
                Text("\(progress.videosFound) videos found in \(progress.foldersScanned) folders\n\(progress.currentFolder)")
            } actions: {
                ProgressView().controlSize(.small)
            }
        default:
            ContentUnavailableView {
                Label("No Videos Yet", systemImage: "film.stack")
            } description: {
                Text(gallery.roots.isEmpty
                     ? "Choose the folders that hold your movies and shows. In Browse, right-click a folder and choose Add to Library."
                     : "Marquee didn't find any videos in your library folders.")
            } actions: {
                Button("Browse Files") { actions.select(.browse) }
                if !gallery.roots.isEmpty {
                    Button("Update Library", action: gallery.updateLibrary)
                }
            }
        }
    }
}

/// Wide backdrop for the most recent title you're watching.
private struct MacHeroBanner: View {
    @ObservedObject var gallery: GalleryViewModel
    let entry: GalleryPlayEntry

    var body: some View {
        let info = gallery.card(for: entry.title)
        ZStack(alignment: .bottomLeading) {
            ArtworkImage(url: info?.backdropURL) {
                LinearGradient(colors: macPalette(info?.title ?? entry.path), startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .frame(height: 320)
            .frame(maxWidth: .infinity)
            .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 8) {
                Text("Continue Watching")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.7))
                Text(info?.title ?? (entry.path as NSString).lastPathComponent)
                    .font(.largeTitle.bold())
                    .lineLimit(2)
                Text(entryCaption)
                    .foregroundStyle(.white.opacity(0.75))
                HStack(spacing: 10) {
                    Button {
                        play()
                    } label: {
                        Label(entry.status.fraction == nil ? "Play" : "Resume", systemImage: "play.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    NavigationLink(value: GalleryRoute.title(entry.title, focusPath: entry.path)) {
                        Label("Details", systemImage: "info.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.top, 4)
            }
            .padding(28)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 24)
        .contextMenu { MacTitleMenu(gallery: gallery, title: entry.title, path: entry.path) }
    }

    private var entryCaption: String {
        var parts: [String] = []
        if let episode = gallery.catalog.episode(forPath: entry.path)?.episode {
            parts.append(episode.code)
        }
        if case let .inProgress(_, remaining) = entry.status {
            parts.append(GalleryFormat.remaining(remaining))
        }
        return parts.joined(separator: " · ")
    }

    private func play() {
        guard let file = gallery.videos(for: entry.title).first(where: { $0.path == entry.path }) else { return }
        gallery.play(file)
    }
}

/// A Continue Watching card: backdrop with progress.
private struct MacWatchingCard: View {
    @ObservedObject var gallery: GalleryViewModel
    let entry: GalleryPlayEntry
    @State private var hovering = false

    var body: some View {
        let info = gallery.card(for: entry.title)
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                ArtworkImage(url: info?.backdropURL ?? info?.posterURL) {
                    LinearGradient(colors: macPalette(info?.title ?? entry.path), startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .frame(width: 260, height: 146)
                .clipped()
                if let fraction = entry.status.fraction {
                    MacProgressBar(fraction: fraction)
                        .padding(8)
                }
                if hovering {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 44))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: 260, height: 146)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .macHoverLift(hovering)

            Text(info?.title ?? (entry.path as NSString).lastPathComponent)
                .font(.headline)
                .lineLimit(1)
            Text(gallery.catalog.episode(forPath: entry.path)?.episode.code ?? info?.subtitle ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(width: 260, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { play() }
        .contextMenu { MacTitleMenu(gallery: gallery, title: entry.title, path: entry.path) }
        .help("Play")
    }

    private func play() {
        guard let file = gallery.videos(for: entry.title).first(where: { $0.path == entry.path }) else { return }
        gallery.play(file)
    }
}

private struct MacGenreTile: View {
    let tile: GalleryGenreTile
    @State private var hovering = false

    var body: some View {
        NavigationLink(value: GalleryRoute.collection(.genre(tile.genre.id))) {
            ZStack(alignment: .bottomLeading) {
                ArtworkImage(url: TMDBImage.url(tile.backdrop, size: .backdrop)) {
                    GalleryPalette.genreTint(tile.genre.id)
                }
                .frame(width: 220, height: 124)
                .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tile.genre.name).font(.headline)
                    Text("\(tile.count) titles").font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                .padding(12)
            }
            .frame(width: 220, height: 124)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .macHoverLift(hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Grid

/// Adaptive poster grid for Movies, TV Shows, Unwatched, genres and more.
struct MacPosterGridView: View {
    @ObservedObject var gallery: GalleryViewModel
    let collection: GalleryCollection
    let search: String

    @AppStorage("com.marquee.mac.poster-size") private var posterWidth = 160.0

    private var titles: [GalleryTitle] {
        let all = gallery.titles(in: collection)
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter { gallery.card(for: $0)?.title.localizedCaseInsensitiveContains(query) == true }
    }

    var body: some View {
        let titles = titles
        Group {
            if titles.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView("Nothing Here", systemImage: "film.stack", description: Text("Titles appear here once your library folders are scanned."))
                } else {
                    ContentUnavailableView.search(text: search)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: posterWidth, maximum: posterWidth * 1.25), spacing: 20, alignment: .top)], spacing: 24) {
                        ForEach(titles, id: \.self) { title in
                            NavigationLink(value: GalleryRoute.title(title)) {
                                MacPosterCard(gallery: gallery, title: title, width: nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(24)
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Slider(value: $posterWidth, in: 120...240) {
                    Label("Poster Size", systemImage: "square.grid.2x2")
                } minimumValueLabel: {
                    Image(systemName: "square.grid.3x3").imageScale(.small)
                } maximumValueLabel: {
                    Image(systemName: "square.grid.2x2").imageScale(.small)
                }
                .frame(width: 140)
                .help("Poster size")
            }
        }
    }
}

/// Poster with title and status, lifting slightly under the pointer.
struct MacPosterCard: View {
    @ObservedObject var gallery: GalleryViewModel
    let title: GalleryTitle
    /// Fixed width for shelves; nil fills the grid cell.
    let width: CGFloat?
    @State private var hovering = false

    var body: some View {
        let info = gallery.card(for: title)
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    ArtworkImage(url: info?.posterURL) {
                        MacGeneratedPoster(title: info?.title ?? "Untitled")
                    }
                }
                .overlay(alignment: .topTrailing) { statusBadge(info) }
                .overlay(alignment: .bottom) {
                    if let fraction = info?.progress {
                        MacProgressBar(fraction: fraction).padding(8)
                    }
                }
                .overlay {
                    if gallery.isRefreshing(title) {
                        ProgressView().controlSize(.small)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(hovering ? 0.35 : 0.08)))
                .macHoverLift(hovering)

            Text(info?.title ?? "Untitled")
                .font(.headline)
                .lineLimit(1)
            Text(info?.subtitle ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { MacTitleMenu(gallery: gallery, title: title, path: nil) }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func statusBadge(_ info: GalleryCardInfo?) -> some View {
        if let info {
            if info.isWatched {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.accent)
                    .font(.title3)
                    .padding(6)
            } else if let count = info.unwatchedCount, count > 0 {
                Text("\(count)")
                    .font(.caption.bold().monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.accent, in: Capsule())
                    .padding(6)
            }
        }
    }
}

/// Context menu for a title, shared by cards, the hero and the detail page.
struct MacTitleMenu: View {
    @ObservedObject var gallery: GalleryViewModel
    let title: GalleryTitle
    /// The specific file the menu was opened on, if any.
    let path: String?
    @Environment(\.macActions) private var actions

    var body: some View {
        let paths = gallery.paths(for: title)
        let watched = !paths.isEmpty && paths.allSatisfy { gallery.status($0) == .watched }
        if let file = playTarget {
            Button("Play") { gallery.play(file) }
        }
        NavigationLink("Show Details", value: GalleryRoute.title(title, focusPath: path))
        Divider()
        Button(watched ? "Mark as Unwatched" : "Mark as Watched") {
            gallery.setWatched(!watched, paths: paths)
        }
        if paths.contains(where: { gallery.watch.progress[$0] != nil }) {
            Button("Remove from Continue Watching") { gallery.removeFromWatching(title) }
        }
        Divider()
        if let file = playTarget {
            Button("Show in Browse") { actions.reveal(file.object) }
        }
        if gallery.hasMetadata {
            Button("Fix Match…") { gallery.searchMetadata(for: title) }
            Button("Refresh Metadata") { gallery.refreshMetadata(for: title) }
        }
        // Excluded videos leave the shelves and are no longer looked up on TMDB.
        let excludable = paths.filter(gallery.canExclude)
        if !excludable.isEmpty || gallery.excludableFolder(for: title) != nil {
            Divider()
        }
        if let path, excludable.count > 1, excludable.contains(path) {
            Button("Exclude This Video", role: .destructive) { gallery.exclude([path]) }
        }
        if !excludable.isEmpty {
            Button(excludable.count == 1 ? "Exclude Video from Library" : "Exclude \(excludable.count) Videos from Library", role: .destructive) {
                gallery.exclude(excludable)
            }
        }
        if let folder = gallery.excludableFolder(for: title) {
            Button("Exclude Folder “\(folder.split(separator: "/").last ?? "")”", role: .destructive) { gallery.exclude([folder]) }
        }
    }

    private var playTarget: LibraryFile? {
        if let path, let file = gallery.videos(for: title).first(where: { $0.path == path }) { return file }
        return gallery.primaryFile(for: title)
    }
}

// MARK: - Shared bits

struct MacProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.55))
                Capsule().fill(.white).frame(width: max(4, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}

struct MacGeneratedPoster: View {
    let title: String

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: macPalette(title), startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "film")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(title)
                .font(.headline)
                .lineLimit(3)
                .padding(10)
        }
    }
}

extension View {
    /// The Mac's pointer-hover treatment for cards.
    func macHoverLift(_ hovering: Bool) -> some View {
        scaleEffect(hovering ? 1.03 : 1)
            .shadow(color: .black.opacity(hovering ? 0.45 : 0.2), radius: hovering ? 14 : 6, y: hovering ? 8 : 3)
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// The generated-poster gradient for a title, as an array for gradients.
func macPalette(_ seed: String) -> [Color] {
    let colors = GalleryPalette.colors(for: seed)
    return [colors.0, colors.1]
}
