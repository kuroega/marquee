import SwiftUI

/// A movie or show page: backdrop header, actions, overview, and for shows a
/// season picker with an episode list.
struct MacTitleDetailView: View {
    @ObservedObject var gallery: GalleryViewModel
    let title: GalleryTitle
    let focusPath: String?

    @State private var movieDetail: TMDBMovieDetail?
    @State private var showDetail: TMDBShowDetail?
    @State private var season: Int?
    @State private var seasonDetail: TMDBSeasonDetail?
    @Environment(\.macActions) private var actions

    var body: some View {
        let info = gallery.card(for: title)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(info)
                VStack(alignment: .leading, spacing: 24) {
                    if let overview, !overview.isEmpty {
                        Text(overview)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 760, alignment: .leading)
                            .textSelection(.enabled)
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
                .padding(24)
            }
        }
        .navigationTitle(info?.title ?? "")
        .task(id: title) { await load() }
        .toolbar {
            ToolbarItem {
                Menu {
                    MacTitleMenu(gallery: gallery, title: title, path: focusPath)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    // MARK: Header

    private func header(_ info: GalleryCardInfo?) -> some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkImage(url: info?.backdropURL) {
                LinearGradient(colors: macPalette(info?.title ?? ""), startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .frame(height: 380)
            .frame(maxWidth: .infinity)
            .clipped()
            LinearGradient(stops: [.init(color: .clear, location: 0.2), .init(color: Color(nsColor: .windowBackgroundColor), location: 1)], startPoint: .top, endPoint: .bottom)

            HStack(alignment: .bottom, spacing: 22) {
                ArtworkImage(url: info?.posterURL) {
                    MacGeneratedPoster(title: info?.title ?? "")
                }
                .frame(width: 150, height: 225)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)

                VStack(alignment: .leading, spacing: 8) {
                    if let tagline, !tagline.isEmpty {
                        Text(tagline).font(.headline).foregroundStyle(.secondary)
                    }
                    Text(info?.title ?? "Untitled")
                        .font(.system(size: 34, weight: .bold))
                        .lineLimit(2)
                    Text(facts.joined(separator: "  ·  "))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        playButton
                        watchedButton
                        if gallery.hasMetadata {
                            Button { gallery.searchMetadata(for: title) } label: {
                                Label("Search Metadata", systemImage: "magnifyingglass")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .help("Search TMDB for the right title")
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .padding(24)
        }
    }

    @ViewBuilder private var playButton: some View {
        if let file = playTarget {
            let status = gallery.status(file.path)
            Button {
                gallery.play(file)
            } label: {
                Label(playLabel(file: file, status: status), systemImage: "play.fill")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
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

    private func playLabel(file: LibraryFile, status: WatchStatus) -> String {
        var label = status.fraction == nil ? "Play" : "Resume"
        if case let .show(id) = title, let episode = gallery.catalog.show(id)?.episodes.first(where: { $0.path == file.path }) {
            label += " \(episode.code)"
        }
        return label
    }

    private var playTarget: LibraryFile? {
        if let focusPath, let file = gallery.videos(for: title).first(where: { $0.path == focusPath }) { return file }
        return gallery.primaryFile(for: title)
    }

    // MARK: Movie

    @ViewBuilder private func versions(_ movie: GalleryMovie) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(movie.files.count > 1 ? "Versions" : "File").font(.title3.bold())
            VStack(spacing: 0) {
                ForEach(movie.files) { file in
                    MacFileRow(gallery: gallery, file: file, title: (file.path as NSString).lastPathComponent, detail: fileDetail(file), still: nil)
                    if file != movie.files.last { Divider() }
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .fixedSize()
                }
            }
            VStack(spacing: 0) {
                let list = show.episodes(inSeason: selected)
                ForEach(list) { episode in
                    let meta = seasonDetail?.episodes?.first { $0.episodeNumber == episode.episode && $0.seasonNumber == episode.season }
                    MacFileRow(
                        gallery: gallery,
                        file: episode.file,
                        title: "\(episode.episode). \(meta?.name ?? (episode.file.name as NSString).deletingPathExtension)",
                        detail: [meta?.overview, GalleryFormat.runtime(minutes: meta?.runtime)].compactMap { $0 }.first ?? fileDetail(episode.file),
                        still: TMDBImage.url(meta?.stillPath, size: .still)
                    )
                    .contextMenu {
                        let pending = gallery.unwatchedEpisodes(through: episode, in: show)
                        if !pending.isEmpty {
                            Button("Mark This and Earlier as Watched") { gallery.setWatched(true, paths: pending.map(\.path)) }
                        }
                    }
                    if episode != list.last { Divider() }
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                HStack(alignment: .top, spacing: 14) {
                    ForEach(cast.prefix(20), id: \.id) { member in
                        VStack(spacing: 6) {
                            ArtworkImage(url: TMDBImage.url(member.profilePath, size: .profile)) {
                                Image(systemName: "person.fill").font(.title).foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.quaternary)
                            }
                            .frame(width: 72, height: 72)
                            .clipShape(Circle())
                            Text(member.name).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(member.character ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 92)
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
            if let genres = movieDetail?.genres?.prefix(3).map(\.name), !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
        case let .show(id):
            if let show = gallery.catalog.show(id) {
                if let year = show.year { parts.append(String(year)) }
                let seasons = show.seasons.filter { $0 != 0 }.count
                parts.append(seasons > 1 ? "\(seasons) Seasons" : "\(show.episodes.count) Episodes")
            }
            if let rating = GalleryFormat.rating(showDetail?.voteAverage) { parts.append("★ \(rating)") }
            if let genres = showDetail?.genres?.prefix(3).map(\.name), !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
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
struct MacFileRow: View {
    @ObservedObject var gallery: GalleryViewModel
    let file: LibraryFile
    let title: String
    let detail: String
    let still: URL?
    @State private var hovering = false
    @Environment(\.macActions) private var actions

    var body: some View {
        let status = gallery.status(file.path)
        HStack(spacing: 14) {
            if let still {
                ArtworkImage(url: still) { Color.secondary.opacity(0.2) }
                    .frame(width: 128, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(alignment: .bottom) {
                        if let fraction = status.fraction { MacProgressBar(fraction: fraction).padding(5) }
                    }
                    .overlay {
                        if hovering {
                            Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).shadow(radius: 4)
                        }
                    }
            } else {
                Image(systemName: hovering ? "play.circle.fill" : "film")
                    .font(.title2)
                    .foregroundStyle(hovering ? Theme.accent : .secondary)
                    .frame(width: 32)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(1)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if still == nil, let fraction = status.fraction {
                    MacProgressBar(fraction: fraction).frame(width: 160).padding(.top, 2)
                }
            }
            Spacer(minLength: 12)
            switch status {
            case .watched:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).help("Watched")
            case let .inProgress(_, remaining):
                Text(GalleryFormat.remaining(remaining)).font(.caption).foregroundStyle(.secondary)
            case .unwatched:
                Circle().fill(Theme.accent).frame(width: 8, height: 8).help("Unwatched")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(hovering ? Color.white.opacity(0.06) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { gallery.play(file) }
        .contextMenu {
            Button("Play") { gallery.play(file) }
            Button(status == .watched ? "Mark as Unwatched" : "Mark as Watched") {
                gallery.setWatched(status != .watched, paths: [file.path])
            }
            if status.fraction != nil {
                Button("Clear Resume Point") { gallery.clearProgress(path: file.path) }
            }
            Divider()
            Button("Show in Browse") { actions.reveal(file.object) }
            if gallery.canExclude(file.path) {
                Button("Exclude from Library", role: .destructive) { gallery.exclude([file.path]) }
            }
        }
    }
}
