import Foundation

actor AListClient: AListAPI, SubtitleGateway, MetadataGateway {
    private let baseURL: URL
    private let clientID: String
    private let tokenProvider: @Sendable () -> String?
    private let session: URLSession
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        baseURL: URL,
        clientID: String,
        tokenProvider: @escaping @Sendable () -> String?,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.clientID = clientID
        self.tokenProvider = tokenProvider
        self.session = session
    }

    func login(username: String, password: String, otpCode: String?) async throws -> LoginData {
        try await send(
            path: "/api/auth/login",
            method: "POST",
            body: LoginRequest(username: username, password: password, otpCode: otpCode),
            authenticated: false
        )
    }

    func currentUser() async throws -> CurrentUser {
        try await send(path: "/api/me", method: "GET", bodyData: nil, authenticated: true)
    }

    func list(path: String, page: Int, perPage: Int, refresh: Bool) async throws -> DirectoryPage {
        try await send(
            path: "/api/fs/list",
            method: "POST",
            body: ListRequest(path: path, page: page, perPage: perPage, refresh: refresh),
            authenticated: true
        )
    }

    func get(path: String) async throws -> FileDetail {
        try await send(
            path: "/api/fs/get",
            method: "POST",
            body: GetRequest(path: path),
            authenticated: true
        )
    }

    func rename(path: String, name: String) async throws {
        let bodyData: Data
        do {
            bodyData = try encoder.encode(RenameRequest(path: path, name: name, overwrite: false))
        } catch {
            throw AListAPIError.invalidResponse
        }
        // AList answers a rename with `data: null`.
        _ = try await envelope(path: "/api/fs/rename", method: "POST", bodyData: bodyData, authenticated: true) as APIEnvelope<EmptyPayload>
    }

    func subtitleServices() async throws -> [OnlineSubtitleService] {
        let reply: SubtitleServicesReply = try await send(path: "/api/subtitles/services", method: "GET", bodyData: nil, authenticated: true)
        return reply.services.compactMap(OnlineSubtitleService.init(serverName:))
    }

    func callSubtitleService(_ service: OnlineSubtitleService, path: String, percentEncodedQuery: String?, body: Data?) async throws -> SubtitleServiceReply {
        let envelope: APIEnvelope<SubtitleCallReply> = try await envelope(
            path: "/api/subtitles/\(service.serverName)/\(path)",
            percentEncodedQuery: percentEncodedQuery,
            method: body == nil ? "GET" : "POST",
            bodyData: body,
            authenticated: true
        )
        guard let reply = envelope.data else { throw AListAPIError.invalidResponse }
        return SubtitleServiceReply(data: Data(reply.body.utf8), status: reply.status, retryAfter: reply.retryAfter, file: reply.file.map { SubtitleFile(name: reply.name ?? "Subtitle.srt", data: $0) })
    }

    func sharedMetadata<Payload: Decodable & Sendable>(
        kind: String, language: String, known: [String: Int64], as type: Payload.Type
    ) async throws -> SharedMetadataPage<Payload> {
        try await send(
            path: "/api/media_metadata/get",
            method: "POST",
            body: MetadataGetRequest(kind: kind, language: language, known: known),
            authenticated: true
        )
    }

    func saveSharedMetadata<Payload: Codable & Sendable>(
        kind: String, language: String, entries: [String: SharedMetadataChange<Payload>], force: Bool
    ) async throws -> SharedMetadataReceipt<Payload> {
        try await send(
            path: "/api/media_metadata/save",
            method: "POST",
            body: MetadataSaveRequest(kind: kind, language: language, force: force, entries: entries),
            authenticated: true
        )
    }

    func clearSharedMetadata() async throws {
        _ = try await envelope(path: "/api/media_metadata/clear", method: "POST", bodyData: nil, authenticated: true) as APIEnvelope<EmptyPayload>
    }

    private func send<Response: Decodable, Body: Encodable>(
        path: String,
        method: String,
        body: Body,
        authenticated: Bool
    ) async throws -> Response {
        let bodyData: Data
        do {
            bodyData = try encoder.encode(body)
        } catch {
            throw AListAPIError.invalidResponse
        }
        return try await send(path: path, method: method, bodyData: bodyData, authenticated: authenticated)
    }

    private func send<Response: Decodable>(
        path: String,
        method: String,
        bodyData: Data?,
        authenticated: Bool
    ) async throws -> Response {
        let envelope: APIEnvelope<Response> = try await envelope(path: path, method: method, bodyData: bodyData, authenticated: authenticated)
        guard let payload = envelope.data else {
            throw AListAPIError.server(code: envelope.code, message: envelope.message)
        }
        return payload
    }

    /// A successful reply's envelope, whose `data` may be empty.
    private func envelope<Response: Decodable>(
        path: String,
        percentEncodedQuery: String? = nil,
        method: String,
        bodyData: Data?,
        authenticated: Bool
    ) async throws -> APIEnvelope<Response> {
        let request = try makeRequest(
            path: path,
            percentEncodedQuery: percentEncodedQuery,
            method: method,
            bodyData: bodyData,
            authenticated: authenticated
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as AListAPIError {
            throw error
        } catch {
            throw AListAPIError.transport(message: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AListAPIError.invalidResponse
        }
        if let mapped = Self.mappedError(code: http.statusCode, message: "") {
            throw mapped
        }

        let envelope: APIEnvelope<Response>
        do {
            envelope = try decoder.decode(APIEnvelope<Response>.self, from: data)
        } catch {
            throw AListAPIError.invalidResponse
        }

        if let mapped = Self.mappedError(code: envelope.code, message: envelope.message) {
            throw mapped
        }
        guard (200 ... 299).contains(http.statusCode), envelope.code == 200 else {
            let code = envelope.code == 200 ? http.statusCode : envelope.code
            throw AListAPIError.server(code: code, message: envelope.message)
        }
        return envelope
    }

    private func makeRequest(
        path: String,
        percentEncodedQuery: String?,
        method: String,
        bodyData: Data?,
        authenticated: Bool
    ) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else {
            throw AListAPIError.invalidServerURL
        }
        guard ServerURLValidator.isAllowedConnection(scheme: components.scheme, host: host) else {
            throw AListAPIError.insecureURL
        }
        let prefix = components.path == "/" ? "" : components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + ([prefix, path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))]
            .filter { !$0.isEmpty }
            .joined(separator: "/"))
        components.percentEncodedQuery = percentEncodedQuery
        components.fragment = nil
        guard let url = components.url else {
            throw AListAPIError.invalidServerURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(clientID, forHTTPHeaderField: "Client-Id")
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if authenticated, let token = tokenProvider(), !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func mappedError(code: Int, message: String) -> AListAPIError? {
        switch code {
        case 200 ... 299:
            return nil
        case 401:
            return .unauthorized
        case 402:
            return .otpRequired
        case 429:
            return .rateLimited
        default:
            return message.isEmpty ? nil : .server(code: code, message: message)
        }
    }
}

private struct MetadataGetRequest: Encodable {
    let kind: String
    let language: String
    let known: [String: Int64]
}

private struct MetadataSaveRequest<Payload: Encodable & Sendable>: Encodable {
    let kind: String
    let language: String
    let force: Bool
    let entries: [String: SharedMetadataChange<Payload>]
}

private struct SubtitleServicesReply: Decodable { let services: [String] }

private struct SubtitleCallReply: Decodable {
    let status: Int
    let body: String
    let retryAfter: Int?
    let name: String?
    /// Base64 in the reply.
    let file: Data?

    enum CodingKeys: String, CodingKey {
        case status, body, name, file
        case retryAfter = "retry_after"
    }
}
