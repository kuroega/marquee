import SwiftUI

// MARK: - Home

/// The Gallery tab's root: a hero for what you're watching, then shelves
/// that scroll sideways, each with See All.
struct IOSHomeView: View {
    @ObservedObject var gallery: GalleryViewModel
    @Environment(\.iosActions) private var actions
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var posterWidth: CGFloat { sizeClass == .regular ? 150 : 112 }

    var body: some View {
        Group {
            if gallery.catalog.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if let hero = gallery.shelves.playEntries.first {
                            IOSHeroBanner(gallery: gallery, entry: hero)
                        }
                        if gallery.shelves.playEntries.count > 1 {
                            shelf("Continue Watching", collection: nil) {
                                ForEach(gallery.shelves.playEntries) { entry in
                                    IOSWatchingCard(gallery: gallery, entry: entry)
                                }
                            }
                        }
                        titleShelf("Unwatched", titles: gallery.shelves.unwatched, collection: .unwatched)
                        titleShelf("TV Shows", titles: gallery.shelves.shows.map { .show($0.id) }, collection: .shows)
                        titleShelf("Movies", titles: gallery.shelves.movies.map { .movie($0.id) }, collection: .movies)
                        if !gallery.shelves.genres.isEmpty {
                            shelf("Genres", collection: nil) {
                                ForEach(gallery.shelves.genres) { tile in
                                    IOSGenreTile(tile: tile)
                                }
                            }
                        }
                        titleShelf("Not Matched", titles: gallery.shelves.unindexed, collection: .unindexed)
                    }
                    .padding(.vertical, 12)
                }
                .refreshable { gallery.updateLibrary() }
            }
        }
        .navigationTitle("Gallery")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if gallery.isScanning {
                    ProgressView()
                } else {
                    Button(action: gallery.updateLibrary) {
                        Label("Update Library", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func titleShelf(_ name: String, titles: [GalleryTitle], collection: GalleryCollection) -> some View {
        if !titles.isEmpty {
            shelf(name, collection: collection) {
                ForEach(titles.prefix(30), id: \.self) { title in
                    NavigationLink(value: GalleryRoute.title(title)) {
                        IOSPosterCard(gallery: gallery, title: title, width: posterWidth)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func shelf<Content: View>(_ name: String, collection: GalleryCollection?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.title3.bold())
                Spacer()
                if let collection {
                    NavigationLink("See All", value: GalleryRoute.collection(collection))
                        .font(.subheadline)
                }
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    content()
                }
                .padding(.horizontal, 16)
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
                ProgressView()
            }
        default:
            ContentUnavailableView {
                Label("No Videos Yet", systemImage: "film.stack")
            } description: {
                Text(gallery.roots.isEmpty
                     ? "Choose the folders that hold your movies and shows. In Files, open a folder and tap Add to Library."
                     : "Marquee didn't find any videos in your library folders.")
            } actions: {
                Button("Browse Files") { actions.select(.files) }
                    .buttonStyle(.borderedProminent)
                if !gallery.roots.isEmpty {
                    Button("Update Library", action: gallery.updateLibrary)
                }
            }
        }
    }
}

/// Wide backdrop for the most recent title you're watching.
private struct IOSHeroBanner: View {
    @ObservedObject var gallery: GalleryViewModel
    let entry: GalleryPlayEntry
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let info = gallery.card(for: entry.title)
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(height: sizeClass == .regular ? 340 : 230)
                .frame(maxWidth: .infinity)
                .overlay {
                    ArtworkImage(url: info?.backdropURL) {
                        LinearGradient(colors: iosPalette(info?.title ?? entry.path), startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 6) {
                Text("Continue Watching")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.7))
                Text(info?.title ?? (entry.path as NSString).lastPathComponent)
                    .font(.title.bold())
                    .lineLimit(2)
                if !entryCaption.isEmpty {
                    Text(entryCaption)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                }
                HStack(spacing: 10) {
                    Button(action: play) {
                        Label(entry.status.fraction == nil ? "Play" : "Resume", systemImage: "play.fill")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    NavigationLink(value: GalleryRoute.title(entry.title, focusPath: entry.path)) {
                        Label("Details", systemImage: "info.circle")
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
                .controlSize(.large)
                .padding(.top, 4)
            }
            .padding(18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .contextMenu { IOSTitleMenu(gallery: gallery, title: entry.title, path: entry.path) }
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

/// A Continue Watching card: backdrop with progress; tapping plays.
private struct IOSWatchingCard: View {
    @ObservedObject var gallery: GalleryViewModel
    let entry: GalleryPlayEntry

    var body: some View {
        let info = gallery.card(for: entry.title)
        Button(action: play) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .bottom) {
                    ArtworkImage(url: info?.backdropURL ?? info?.posterURL) {
                        LinearGradient(colors: iosPalette(info?.title ?? entry.path), startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    .frame(width: 220, height: 124)
                    .clipped()
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 34))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.35))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let fraction = entry.status.fraction {
                        IOSProgressBar(fraction: fraction).padding(8)
                    }
                }
                .frame(width: 220, height: 124)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Text(info?.title ?? (entry.path as NSString).lastPathComponent)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(gallery.catalog.episode(forPath: entry.path)?.episode.code ?? info?.subtitle ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 220, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { IOSTitleMenu(gallery: gallery, title: entry.title, path: entry.path) }
    }

    private func play() {
        guard let file = gallery.videos(for: entry.title).first(where: { $0.path == entry.path }) else { return }
        gallery.play(file)
    }
}

private struct IOSGenreTile: View {
    let tile: GalleryGenreTile

    var body: some View {
        NavigationLink(value: GalleryRoute.collection(.genre(tile.genre.id))) {
            ZStack(alignment: .bottomLeading) {
                ArtworkImage(url: TMDBImage.url(tile.backdrop, size: .backdrop)) {
                    GalleryPalette.genreTint(tile.genre.id)
                }
                .frame(width: 180, height: 102)
                .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tile.genre.name).font(.headline)
                    Text("\(tile.count) titles").font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                .padding(10)
            }
            .frame(width: 180, height: 102)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Grid

/// A poster grid for Movies, TV Shows, Unwatched, a genre and more: three
/// columns on an iPhone in portrait, more as the width grows.
struct IOSPosterGridView: View {
    @ObservedObject var gallery: GalleryViewModel
    let collection: GalleryCollection

    @State private var search = ""
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var titles: [GalleryTitle] {
        let all = gallery.titles(in: collection)
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter { gallery.card(for: $0)?.title.localizedCaseInsensitiveContains(query) == true }
    }

    private var columns: [GridItem] {
        let minimum: CGFloat = sizeClass == .regular ? 150 : 100
        return [GridItem(.adaptive(minimum: minimum, maximum: minimum * 1.6), spacing: 12, alignment: .top)]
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
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(titles, id: \.self) { title in
                            NavigationLink(value: GalleryRoute.title(title)) {
                                IOSPosterCard(gallery: gallery, title: title, width: nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle(gallery.collectionTitle(collection))
        .searchable(text: $search, prompt: "Search \(gallery.collectionTitle(collection))")
    }
}

/// Poster with title and watch status.
struct IOSPosterCard: View {
    @ObservedObject var gallery: GalleryViewModel
    let title: GalleryTitle
    /// Fixed width for shelves; nil fills the grid cell.
    let width: CGFloat?

    var body: some View {
        let info = gallery.card(for: title)
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    ArtworkImage(url: info?.posterURL) {
                        IOSGeneratedPoster(title: info?.title ?? "Untitled")
                    }
                }
                .overlay(alignment: .topTrailing) { statusBadge(info) }
                .overlay(alignment: .bottom) {
                    if let fraction = info?.progress {
                        IOSProgressBar(fraction: fraction).padding(6)
                    }
                }
                .overlay {
                    if gallery.isRefreshing(title) { ProgressView() }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.08)))

            Text(info?.title ?? "Untitled")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            Text(info?.subtitle ?? " ")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .contextMenu { IOSTitleMenu(gallery: gallery, title: title, path: nil) }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func statusBadge(_ info: GalleryCardInfo?) -> some View {
        if let info {
            if info.isWatched {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.accent)
                    .font(.body)
                    .padding(5)
            } else if let count = info.unwatchedCount, count > 0 {
                Text("\(count)")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.accent, in: Capsule())
                    .padding(5)
            }
        }
    }
}

/// Long-press menu for a title, shared by cards, the hero and the detail page.
struct IOSTitleMenu: View {
    @ObservedObject var gallery: GalleryViewModel
    let title: GalleryTitle
    /// The specific file the menu was opened on, if any.
    let path: String?
    @Environment(\.iosActions) private var actions

    var body: some View {
        let paths = gallery.paths(for: title)
        let watched = !paths.isEmpty && paths.allSatisfy { gallery.status($0) == .watched }
        if let file = playTarget {
            Button { gallery.play(file) } label: { Label("Play", systemImage: "play.fill") }
        }
        Button {
            gallery.setWatched(!watched, paths: paths)
        } label: {
            Label(watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: watched ? "circle" : "checkmark.circle")
        }
        if paths.contains(where: { gallery.watch.progress[$0] != nil }) {
            Button { gallery.removeFromWatching(title) } label: {
                Label("Remove from Continue Watching", systemImage: "xmark.circle")
            }
        }
        if let file = playTarget {
            Button { actions.reveal(file.object) } label: { Label("Show in Files", systemImage: "folder") }
        }
        if gallery.hasMetadata {
            Button { gallery.refreshMetadata(for: title) } label: {
                Label("Refresh Metadata", systemImage: "arrow.clockwise")
            }
        }
        // Excluded videos leave the shelves and are no longer looked up on TMDB.
        let excludable = paths.filter(gallery.canExclude)
        if !excludable.isEmpty {
            Divider()
            Button(role: .destructive) { gallery.exclude(excludable) } label: {
                Label(excludable.count == 1 ? "Exclude from Library" : "Exclude \(excludable.count) Videos", systemImage: "eye.slash")
            }
        }
    }

    private var playTarget: LibraryFile? {
        if let path, let file = gallery.videos(for: title).first(where: { $0.path == path }) { return file }
        return gallery.primaryFile(for: title)
    }
}

// MARK: - Shared bits

struct IOSProgressBar: View {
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

struct IOSGeneratedPoster: View {
    let title: String

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: iosPalette(title), startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "film")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(3)
                .padding(8)
        }
    }
}

/// The generated-poster gradient for a title, as an array for gradients.
func iosPalette(_ seed: String) -> [Color] {
    let colors = GalleryPalette.colors(for: seed)
    return [colors.0, colors.1]
}
