import Foundation

/// What the server keeps under one key.
struct SharedMetadataEntry<Payload: Decodable & Sendable>: Decodable, Sendable {
    /// Changes with every save. It is the time of the save, in microseconds since 1970.
    let revision: Int64
    /// Nil when this version of the app can't read it.
    let payload: Payload?

    private enum CodingKeys: String, CodingKey { case revision, payload }

    init(revision: Int64, payload: Payload?) {
        self.revision = revision
        self.payload = payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        revision = try container.decode(Int64.self, forKey: .revision)
        payload = try? container.decode(Payload.self, forKey: .payload)
    }

    var savedAt: Date { Date(timeIntervalSince1970: Double(revision) / 1_000_000) }
}

struct SharedMetadataPage<Payload: Decodable & Sendable>: Decodable, Sendable {
    /// Entries whose revision differs from the one the app named.
    let entries: [String: SharedMetadataEntry<Payload>]
    /// Keys the server has nothing for.
    let missing: [String]
}

struct SharedMetadataChange<Payload: Encodable & Sendable>: Encodable, Sendable {
    /// The revision this replaces, 0 for none.
    let base: Int64
    let payload: Payload
}

struct SharedMetadataReceipt<Payload: Decodable & Sendable>: Decodable, Sendable {
    /// The revision of everything just saved.
    let revision: Int64
    /// Entries another device changed since `base`; the server kept those.
    let conflicts: [String: SharedMetadataEntry<Payload>]
}

/// A server that keeps TMDB metadata for every device signed in to it.
protocol MetadataGateway: Sendable {
    /// `known` holds the revision this device has of each key, 0 for none.
    func sharedMetadata<Payload: Decodable & Sendable>(
        kind: String, language: String, known: [String: Int64], as type: Payload.Type
    ) async throws -> SharedMetadataPage<Payload>
    /// `force` replaces entries whatever their revision.
    func saveSharedMetadata<Payload: Codable & Sendable>(
        kind: String, language: String, entries: [String: SharedMetadataChange<Payload>], force: Bool
    ) async throws -> SharedMetadataReceipt<Payload>
    /// Removes everything, in every language. Only administrators may.
    func clearSharedMetadata() async throws
}

/// The metadata a server keeps for all its devices: which TMDB entry each
/// title is, and the details, seasons and genres fetched for them. Stock AList
/// servers have no such store; metadata then stays on the device.
actor SharedMetadataStore {
    /// What is stored. Bump a version when its payload changes shape, so older
    /// and newer apps keep apart.
    enum Kind {
        static let match = "match.v\(GalleryMatcher.version)"
        static let movie = "movie.v1"
        static let show = "show.v1"
        static let season = "season.v1"
        static let genres = "genres.v1"
    }

    struct Matches: Sendable {
        /// Each carries the server's revision.
        var found: [String: GalleryMatch] = [:]
        var missing = Set<String>()
    }

    struct Saved: Sendable {
        let saved: Set<String>
        let revision: Int64
        /// The server's matches for the keys it did not save.
        let conflicts: [String: GalleryMatch]
    }

    /// The server takes up to 1000 entries at once.
    static let batchSize = 500

    private let gateway: any MetadataGateway
    private var isSupported = true

    init(gateway: any MetadataGateway) {
        self.gateway = gateway
    }

    /// Asks a server that had no store again, in case it has been updated.
    func recheckSupport() { isSupported = true }

    /// The server's matches that differ from the revisions in `known`; nil
    /// when the server keeps none.
    func matches(known: [String: Int64], language: String) async throws -> Matches? {
        var result = Matches()
        for batch in Self.batches(known) {
            guard let page = try await call({ try await $0.sharedMetadata(kind: Kind.match, language: language, known: batch, as: GalleryMatch.self) }) else { return nil }
            result.found.merge(Self.matches(in: page.entries)) { $1 }
            result.missing.formUnion(page.missing)
        }
        return result
    }

    /// `bases` holds the server revision each match replaces, if any. A match
    /// another device changed since is not saved but returned as a conflict.
    func save(_ matches: [String: GalleryMatch], replacing bases: [String: Int64], force: Bool, language: String) async throws -> [Saved] {
        var results: [Saved] = []
        for batch in Self.batches(matches) {
            let entries = batch.reduce(into: [String: SharedMetadataChange<GalleryMatch>]()) { entries, element in
                var match = element.value
                match.revision = nil
                entries[element.key] = SharedMetadataChange(base: bases[element.key] ?? 0, payload: match)
            }
            guard let receipt = try await call({ try await $0.saveSharedMetadata(kind: Kind.match, language: language, entries: entries, force: force) }) else { return [] }
            results.append(Saved(
                saved: Set(batch.keys).subtracting(receipt.conflicts.keys), revision: receipt.revision, conflicts: Self.matches(in: receipt.conflicts)
            ))
        }
        return results
    }

    /// One stored document, such as a movie's details, and when it was saved.
    func document<Value: Decodable & Sendable>(_ type: Value.Type, kind: String, key: String, language: String) async -> (value: Value, savedAt: Date)? {
        let page = try? await call { try await $0.sharedMetadata(kind: kind, language: language, known: [key: 0], as: type) }
        guard let entry = page?.entries[key], let value = entry.payload else { return nil }
        return (value, entry.savedAt)
    }

    func save<Value: Codable & Sendable>(_ value: Value, kind: String, key: String, language: String) async {
        let entries = [key: SharedMetadataChange(base: 0, payload: value)]
        _ = try? await call { try await $0.saveSharedMetadata(kind: kind, language: language, entries: entries, force: true) }
    }

    func clear() async throws {
        // Always ask: what a server kept unnoticed would come back later.
        isSupported = true
        _ = try await call { try await $0.clearSharedMetadata() }
    }

    /// Nil when the server has no store. AList answers unknown addresses with
    /// its web page, which can't be decoded.
    private func call<Reply: Sendable>(_ request: (any MetadataGateway) async throws -> Reply) async throws -> Reply? {
        guard isSupported else { return nil }
        do {
            return try await request(gateway)
        } catch AListAPIError.invalidResponse {
            isSupported = false
            return nil
        }
    }

    private static func matches(in entries: [String: SharedMetadataEntry<GalleryMatch>]) -> [String: GalleryMatch] {
        entries.compactMapValues { entry in
            guard var match = entry.payload else { return nil }
            match.revision = entry.revision
            return match
        }
    }

    private static func batches<Value>(_ entries: [String: Value]) -> [[String: Value]] {
        let all = Array(entries)
        return stride(from: 0, to: all.count, by: batchSize).map { start in
            Dictionary(uniqueKeysWithValues: all[start ..< min(start + batchSize, all.count)].map { ($0.key, $0.value) })
        }
    }
}
