import Foundation

// Decoded with `.convertFromSnakeCase`, so `poster_path` arrives as `posterPath`
// and `iso_639_1` as `iso6391`.

struct TMDBPage<Result: Decodable & Sendable>: Decodable, Sendable {
    let results: [Result]
}

struct TMDBGenre: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
}

struct TMDBGenreList: Decodable, Sendable {
    let genres: [TMDBGenre]
}

struct TMDBMovieResult: Decodable, Sendable {
    let id: Int
    let title: String?
    let originalTitle: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let genreIds: [Int]?
    let releaseDate: String?
    let voteAverage: Double?
    let voteCount: Int?
    let popularity: Double?
}

struct TMDBShowResult: Decodable, Sendable {
    let id: Int
    let name: String?
    let originalName: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let genreIds: [Int]?
    let firstAirDate: String?
    let voteAverage: Double?
    let voteCount: Int?
    let popularity: Double?
}

struct TMDBCredits: Codable, Sendable {
    struct Cast: Codable, Sendable, Identifiable {
        let id: Int
        let name: String
        let character: String?
        let profilePath: String?
    }

    struct Crew: Codable, Sendable {
        let id: Int
        let name: String
        let job: String?
        let profilePath: String?
    }

    let cast: [Cast]?
    let crew: [Crew]?
}

struct TMDBImageSet: Codable, Sendable {
    struct Image: Codable, Sendable {
        let filePath: String
        let iso6391: String?
        let aspectRatio: Double?
        let voteAverage: Double?
    }

    let logos: [Image]?
    let posters: [Image]?
    let backdrops: [Image]?
}

struct TMDBMovieDetail: Codable, Sendable {
    struct ReleaseDates: Codable, Sendable {
        struct Country: Codable, Sendable {
            struct Release: Codable, Sendable { let certification: String? }
            let iso31661: String
            let releaseDates: [Release]
        }
        let results: [Country]
    }

    let id: Int
    let title: String?
    let originalTitle: String?
    let overview: String?
    let tagline: String?
    let runtime: Int?
    let releaseDate: String?
    let voteAverage: Double?
    let genres: [TMDBGenre]?
    let posterPath: String?
    let backdropPath: String?
    var credits: TMDBCredits?
    var images: TMDBImageSet?
    var releaseDates: ReleaseDates?
}

struct TMDBShowDetail: Codable, Sendable {
    struct Season: Codable, Sendable {
        let seasonNumber: Int
        let name: String?
        let episodeCount: Int?
        let posterPath: String?
        let airDate: String?
    }

    struct ContentRatings: Codable, Sendable {
        struct Rating: Codable, Sendable {
            let iso31661: String
            let rating: String?
        }
        let results: [Rating]
    }

    struct Network: Codable, Sendable { let name: String }

    let id: Int
    let name: String?
    let originalName: String?
    let overview: String?
    let tagline: String?
    let firstAirDate: String?
    let lastAirDate: String?
    let episodeRunTime: [Int]?
    let numberOfSeasons: Int?
    let status: String?
    let voteAverage: Double?
    let genres: [TMDBGenre]?
    let posterPath: String?
    let backdropPath: String?
    let seasons: [Season]?
    let networks: [Network]?
    var credits: TMDBCredits?
    var images: TMDBImageSet?
    let contentRatings: ContentRatings?
}

struct TMDBSeasonDetail: Codable, Sendable {
    struct Episode: Codable, Sendable {
        let episodeNumber: Int
        let seasonNumber: Int
        let name: String?
        let overview: String?
        let stillPath: String?
        let runtime: Int?
        let airDate: String?
    }

    let seasonNumber: Int
    let name: String?
    let overview: String?
    let posterPath: String?
    let episodes: [Episode]?
}

extension TMDBImageSet {
    /// Best-rated image in the first language that has one.
    static func best(_ images: [Image]?, languages: [String?]) -> String? {
        guard let images, !images.isEmpty else { return nil }
        for language in languages {
            let matching = images.filter { $0.iso6391 == language && !$0.filePath.hasSuffix(".svg") }
            if let best = matching.max(by: { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) }) { return best.filePath }
        }
        return images.first?.filePath
    }

    /// Prefers a title treatment in the viewer's language, then English, then
    /// a language-neutral one; within each, the best-rated wide logo.
    func preferredLogo(language: String) -> String? {
        guard let logos, !logos.isEmpty else { return nil }
        let primary = String(language.prefix(2))
        for candidate in [primary, "en", nil] as [String?] {
            let matching = logos.filter { $0.iso6391 == candidate && !$0.filePath.hasSuffix(".svg") }
            if let best = matching.max(by: { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) }) {
                return best.filePath
            }
        }
        return nil
    }
}

// MARK: - Sharing

// TMDB's full answers run to hundreds of kilobytes, mostly artwork lists and
// crew. The server keeps only what the detail pages show.

extension TMDBCredits {
    /// The cast a page lists, and the director.
    var trimmed: TMDBCredits {
        TMDBCredits(cast: cast.map { Array($0.prefix(30)) }, crew: crew?.filter { $0.job == "Director" })
    }
}

extension TMDBImageSet {
    /// Only the title logo a viewer in `language` sees.
    func trimmed(language: String) -> TMDBImageSet {
        let logo = preferredLogo(language: language)
        return TMDBImageSet(logos: logos?.filter { $0.filePath == logo }, posters: nil, backdrops: nil)
    }
}

extension TMDBMovieDetail {
    func trimmed(language: String) -> TMDBMovieDetail {
        var detail = self
        detail.credits = credits?.trimmed
        detail.images = images?.trimmed(language: language)
        detail.releaseDates = releaseDates.map { dates in
            ReleaseDates(results: dates.results.compactMap { country in
                let rated = country.releaseDates.filter { $0.certification?.isEmpty == false }
                return rated.isEmpty ? nil : .init(iso31661: country.iso31661, releaseDates: Array(rated.prefix(1)))
            })
        }
        return detail
    }
}

extension TMDBShowDetail {
    func trimmed(language: String) -> TMDBShowDetail {
        var detail = self
        detail.credits = credits?.trimmed
        detail.images = images?.trimmed(language: language)
        return detail
    }
}
