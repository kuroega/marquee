import SwiftUI

/// A movie or show page: backdrop, title and facts, a full-width Play
/// button, then the overview, versions or episodes, and cast.
struct IOSTitleDetailView: View {
    @ObservedObject var gallery: GalleryViewModel
    let title: GalleryTitle
    let focusPath: String?

    @State private var movieDetail: TMDBMovieDetail?
    @State private var showDetail: TMDBShowDetail?
    @State private var season: Int?
    @State private var seasonDetail: TMDBSeasonDetail?
    /// The movie version the Play button plays, when there is more than one.
    @State private var selectedVersion: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isRegular: Bool { sizeClass == .regular }

    var body: some View {
        let info = gallery.card(for: title)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(info)
                VStack(alignment: .leading, spacing: 22) {
                    actionButtons
                    if let overview, !overview.isEmpty {
                        Text(overview)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 720, alignment: .leading)
                    }
                    switch title {
                    case let .movie(id):
                        if let movie = gallery.catalog.movie(id) { versions(movie) }
                    case let .show(id):
                        if let show = gallery.catalog.show(id) { episodes(show) }
                    }
                    if let cast, !cast.isEmpty {
                        castRow(cast)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(info?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task(id: title) { await load() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    IOSTitleMenu(gallery: gallery, title: title, path: playTarget?.path)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    // MARK: Header

    private func header(_ info: GalleryCardInfo?) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(height: isRegular ? 420 : 300)
                .frame(maxWidth: .infinity)
                .overlay {
                    ArtworkImage(url: info?.backdropURL) {
                        LinearGradient(colors: iosPalette(info?.title ?? ""), startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .clipped()
            LinearGradient(
                stops: [.init(color: .clear, location: 0.25), .init(color: Color(uiColor: .systemBackground), location: 1)],
                startPoint: .top,
                endPoint: .bottom
            )

            HStack(alignment: .bottom, spacing: 16) {
                ArtworkImage(url: info?.posterURL) {
                    IOSGeneratedPoster(title: info?.title ?? "")
                }
                .frame(width: isRegular ? 150 : 96, height: isRegular ? 225 : 144)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 12, y: 6)

                VStack(alignment: .leading, spacing: 6) {
                    if let tagline, !tagline.isEmpty {
                        Text(tagline).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(info?.title ?? "Untitled")
                        .font(isRegular ? .largeTitle.bold() : .title2.bold())
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                    Text(facts.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(16)
        }
    }

    // MARK: Actions

    private var actionButtons: some View {
        let layout = isRegular
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return layout {
            playButton
            // The search button gets a shorter label where the row would wrap.
            ViewThatFits(in: .horizontal) {
                secondaryButtons(search: Label("Search Metadata", systemImage: "magnifyingglass"))
                secondaryButtons(search: Label("Metadata", systemImage: "magnifyingglass"))
                secondaryButtons(search: Image(systemName: "magnifyingglass"))
            }
        }
    }

    private func secondaryButtons(search label: some View) -> some View {
        HStack(spacing: 10) {
            watchedButton
            if case let .movie(id) = title, let movie = gallery.catalog.movie(id), movie.files.count > 1 {
                versionPicker(movie)
            }
            if gallery.hasMetadata { searchMetadataButton(label) }
        }
    }

    @ViewBuilder private var playButton: some View {
        if let file = playTarget {
            let status = gallery.status(file.path)
            Button {
                gallery.play(file)
            } label: {
                Label(playLabel(file: file, status: status), systemImage: "play.fill")
                    .font(.headline)
                    .frame(maxWidth: isRegular ? nil : .infinity)
                    .padding(.horizontal, isRegular ? 18 : 0)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private var watchedButton: some View {
        let paths = gallery.paths(for: title)
        let watched = !paths.isEmpty && paths.allSatisfy { gallery.status($0) == .watched }
        return Button {
            gallery.setWatched(!watched, paths: paths)
        } label: {
            Label(watched ? "Watched" : "Mark Watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func searchMetadataButton(_ label: some View) -> some View {
        Button { gallery.searchMetadata(for: title) } label: { label }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityLabel("Search Metadata")
        .accessibilityIdentifier("gallery.detail.search-metadata")
    }

    /// Chooses which file of a movie the Play button plays.
    private func versionPicker(_ movie: GalleryMovie) -> some View {
        let current = playTarget?.path ?? movie.files.first?.path ?? ""
        return Menu {
            Picker("Version", selection: Binding(get: { current }, set: { selectedVersion = $0 })) {
                ForEach(movie.files) { file in
                    Text(versionLabel(file)).tag(file.path)
                }
            }
        } label: {
            Label("Version", systemImage: "square.stack")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func versionLabel(_ file: LibraryFile) -> String {
        let qualities = file.parsed.qualities
        return qualities.isEmpty ? (file.path as NSString).lastPathComponent : "\(qualities.joined(separator: " · ")) — \(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))"
    }

    private func playLabel(file: LibraryFile, status: WatchStatus) -> String {
        var label = status.fraction == nil ? "Play" : "Resume"
        if case let .show(id) = title, let episode = gallery.catalog.show(id)?.episodes.first(where: { $0.path == file.path }) {
            label += " \(episode.code)"
        }
        return label
    }

    private var playTarget: LibraryFile? {
        let files = gallery.videos(for: title)
        if let selectedVersion, let file = files.first(where: { $0.path == selectedVersion }) { return file }
        if let focusPath, let file = files.first(where: { $0.path == focusPath }) { return file }
        return gallery.primaryFile(for: title)
    }

    // MARK: Movie

    @ViewBuilder private func versions(_ movie: GalleryMovie) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(movie.files.count > 1 ? "Versions" : "File").font(.title3.bold())
            VStack(spacing: 0) {
                ForEach(movie.files) { file in
                    IOSFileRow(
                        gallery: gallery,
                        file: file,
                        title: (file.path as NSString).lastPathComponent,
                        detail: fileDetail(file),
                        still: nil,
                        isSelected: movie.files.count > 1 && file.path == playTarget?.path
                    )
                    if file != movie.files.last { Divider().padding(.leading, 14) }
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: Show

    @ViewBuilder private func episodes(_ show: GalleryShow) -> some View {
        let seasons = show.seasons
        let selected = season ?? defaultSeason(show)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Episodes").font(.title3.bold())
                Spacer()
                if seasons.count > 1 {
                    Picker("Season", selection: Binding(get: { selected }, set: { season = $0 })) {
                        ForEach(seasons, id: \.self) { number in
                            Text(number == 0 ? "Specials" : "Season \(number)").tag(number)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
            VStack(spacing: 0) {
                let list = show.episodes(inSeason: selected)
                ForEach(list) { episode in
                    let meta = seasonDetail?.episodes?.first { $0.episodeNumber == episode.episode && $0.seasonNumber == episode.season }
                    IOSFileRow(
                        gallery: gallery,
                        file: episode.file,
                        title: "\(episode.episode). \(meta?.name ?? (episode.file.name as NSString).deletingPathExtension)",
                        detail: [meta?.overview, GalleryFormat.runtime(minutes: meta?.runtime)].compactMap { $0 }.first ?? fileDetail(episode.file),
                        still: TMDBImage.url(meta?.stillPath, size: .still),
                        isSelected: false
                    )
                    .contextMenu {
                        let pending = gallery.unwatchedEpisodes(through: episode, in: show)
                        if !pending.isEmpty {
                            Button("Mark This and Earlier as Watched") { gallery.setWatched(true, paths: pending.map(\.path)) }
                        }
                    }
                    if episode != list.last { Divider().padding(.leading, 14) }
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .task(id: selected) { await loadSeason(show: show, number: selected) }
    }

    private func defaultSeason(_ show: GalleryShow) -> Int {
        if let focusPath, let episode = show.episodes.first(where: { $0.path == focusPath }) { return episode.season }
        return gallery.nextEpisode(in: show)?.season ?? show.seasons.first ?? 1
    }

    // MARK: Cast

    private func castRow(_ cast: [TMDBCredits.Cast]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cast").font(.title3.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(cast.prefix(20), id: \.id) { member in
                        VStack(spacing: 5) {
                            ArtworkImage(url: TMDBImage.url(member.profilePath, size: .profile)) {
                                Image(systemName: "person.fill").font(.title2).foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.quaternary)
                            }
                            .frame(width: 64, height: 64)
                            .clipShape(Circle())
                            Text(member.name).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(member.character ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 80)
                    }
                }
            }
        }
    }

    // MARK: Data

    private var overview: String? {
        switch title {
        case let .movie(id): movieDetail?.overview ?? gallery.catalog.movie(id)?.overview
        case let .show(id): showDetail?.overview ?? gallery.catalog.show(id)?.overview
        }
    }

    private var tagline: String? { movieDetail?.tagline ?? showDetail?.tagline }

    private var cast: [TMDBCredits.Cast]? { movieDetail?.credits?.cast ?? showDetail?.credits?.cast }

    private var facts: [String] {
        var parts: [String] = []
        switch title {
        case let .movie(id):
            if let year = gallery.catalog.movie(id)?.year { parts.append(String(year)) }
            if let runtime = GalleryFormat.runtime(minutes: movieDetail?.runtime) { parts.append(runtime) }
            if let rating = GalleryFormat.rating(movieDetail?.voteAverage ?? gallery.catalog.movie(id)?.rating) { parts.append("★ \(rating)") }
            if let genres = movieDetail?.genres?.prefix(2).map(\.name), !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
        case let .show(id):
            if let show = gallery.catalog.show(id) {
                if let year = show.year { parts.append(String(year)) }
                let seasons = show.seasons.filter { $0 != 0 }.count
                parts.append(seasons > 1 ? "\(seasons) Seasons" : "\(show.episodes.count) Episodes")
            }
            if let rating = GalleryFormat.rating(showDetail?.voteAverage) { parts.append("★ \(rating)") }
            if let genres = showDetail?.genres?.prefix(2).map(\.name), !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
        }
        return parts
    }

    private func fileDetail(_ file: LibraryFile) -> String {
        var parts = file.parsed.qualities
        parts.append(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    private func load() async {
        switch title {
        case let .movie(id):
            guard let tmdbID = gallery.catalog.movie(id)?.tmdbID else { return }
            movieDetail = gallery.cachedMovieDetail(tmdbID)
            if movieDetail == nil { movieDetail = await gallery.movieDetail(tmdbID) }
        case let .show(id):
            guard let tmdbID = gallery.catalog.show(id)?.tmdbID else { return }
            showDetail = gallery.cachedShowDetail(tmdbID)
            if showDetail == nil { showDetail = await gallery.showDetail(tmdbID) }
        }
    }

    private func loadSeason(show: GalleryShow, number: Int) async {
        guard let tmdbID = show.tmdbID else { seasonDetail = nil; return }
        if seasonDetail?.seasonNumber != number { seasonDetail = nil }
        seasonDetail = await gallery.seasonDetail(showID: tmdbID, season: number)
    }
}

/// A playable file or episode row: still, name, detail and watch status.
/// Tapping it plays the file.
struct IOSFileRow: View {
    @ObservedObject var gallery: GalleryViewModel
    let file: LibraryFile
    let title: String
    let detail: String
    let still: URL?
    let isSelected: Bool
    @Environment(\.iosActions) private var actions

    var body: some View {
        let status = gallery.status(file.path)
        Button {
            gallery.play(file)
        } label: {
            HStack(spacing: 12) {
                if let still {
                    ArtworkImage(url: still) { Color.secondary.opacity(0.2) }
                        .frame(width: 112, height: 63)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(alignment: .bottom) {
                            if let fraction = status.fraction { IOSProgressBar(fraction: fraction).padding(4) }
                        }
                        .overlay {
                            Image(systemName: "play.fill").font(.body).foregroundStyle(.white).shadow(radius: 4)
                        }
                } else {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "play.circle")
                        .font(.title2)
                        .foregroundStyle(isSelected ? Theme.accent : .secondary)
                        .frame(width: 30)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if still == nil, let fraction = status.fraction {
                        IOSProgressBar(fraction: fraction).frame(width: 120).padding(.top, 2)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                IOSDownloadBadge(path: file.path)
                switch status {
                case .watched:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                case let .inProgress(_, remaining):
                    Text(GalleryFormat.remaining(remaining)).font(.caption2).foregroundStyle(.secondary)
                case .unwatched:
                    Circle().fill(Theme.accent).frame(width: 8, height: 8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { gallery.play(file) } label: { Label("Play", systemImage: "play.fill") }
            Button {
                gallery.setWatched(status != .watched, paths: [file.path])
            } label: {
                Label(status == .watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: "checkmark.circle")
            }
            if status.fraction != nil {
                Button { gallery.clearProgress(path: file.path) } label: {
                    Label("Clear Resume Point", systemImage: "arrow.counterclockwise")
                }
            }
            IOSDownloadMenuItems(object: file.object)
            Button { actions.reveal(file.object) } label: { Label("Show in Files", systemImage: "folder") }
            if gallery.canExclude(file.path) {
                Button(role: .destructive) { gallery.exclude([file.path]) } label: {
                    Label("Exclude from Library", systemImage: "eye.slash")
                }
            }
        }
    }
}
