import Foundation
// swiftlint:disable file_length
actor GPodderClient {
    private enum API: Equatable {
        case nextcloud
        case gpodder
    }
    private let configuration: GPodderConfiguration
    private let password: String
    private let session: URLSession
    private let baseURL: URL?
    private let basicAuthorization: String
    private var detectedAPI: API?
    private var sessionCookie: String?
    private var isAuthenticated = false
    private var isDeviceRegistered = false
    init(
        configuration: GPodderConfiguration,
        password: String,
        session: URLSession? = nil
    ) {
        self.configuration = configuration
        self.password = password
        self.session = session ?? Self.makeSession()
        baseURL = Self.normalizedBaseURL(configuration.serverURL)
        basicAuthorization = "Basic \(Data("\(configuration.username):\(password)".utf8).base64EncodedString())"
    }
    func testConnection() async throws {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
    }
    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let data = try await get(subscriptionURL(for: api, since: since))
        return try decodeSubscriptionPullResult(data)
    }
    func pushSubscriptions(
        add: [String],
        remove: [String]
    ) async throws -> GPodderSubscriptionPushResult {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let body = try JSONEncoder().encode(SubscriptionChange(add: add, remove: remove))
        let data = try await request(
            subscriptionPushURL(for: api),
            method: api == .gpodder ? "PUT" : "POST",
            body: body
        ).data
        let response = try decodeMutationResponse(data)
        return GPodderSubscriptionPushResult(
            rewrites: response.rewrites,
            serverTimestamp: response.timestamp?.value
        )
    }
    func pullEpisodeActions(since: Int) async throws -> GPodderEpisodeActionPullResult {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let data = try await get(episodeActionPullURL(for: api, since: since))
        return try decodeEpisodeActionPullResult(data)
    }
    func pushEpisodeActions(_ actions: [GPodderEpisodeAction]) async throws -> GPodderEpisodeActionPushResult {
        guard !actions.isEmpty else {
            return GPodderEpisodeActionPushResult(rewrites: [], serverTimestamp: nil)
        }
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let rejectedActions = api == .nextcloud ? actions.filter {
            $0.action != "play" && $0.action != "new"
        } : []
        let payload = actions.compactMap { action -> GPodderEpisodeAction? in
            switch api {
            case .gpodder:
                return GPodderEpisodeAction(
                    podcast: action.podcast, episode: action.episode, guid: action.guid, action: action.action,
                    timestamp: action.timestamp, position: action.action == "play" ? action.position : nil,
                    started: action.action == "play" ? action.started : nil,
                    total: action.action == "play" ? action.total : nil, device: action.device
                )
            case .nextcloud:
                guard action.action == "play" || action.action == "new" else { return nil }
                guard action.action == "new" else { return action }
                return GPodderEpisodeAction(
                    podcast: action.podcast, episode: action.episode, guid: action.guid, action: "play",
                    timestamp: action.timestamp, position: 0, started: action.started, total: action.total,
                    device: action.device
                )
            }
        }
        guard !payload.isEmpty else {
            return GPodderEpisodeActionPushResult(
                rewrites: [], serverTimestamp: nil, rejectedActions: rejectedActions
            )
        }
        let data = try await post(episodeActionPushURL(for: api), body: JSONEncoder().encode(payload))
        let response = try decodeMutationResponse(data)
        return GPodderEpisodeActionPushResult(
            rewrites: response.rewrites,
            serverTimestamp: response.timestamp?.value,
            rejectedActions: rejectedActions
        )
    }
    private func detectAPI() async throws -> API {
        if let detectedAPI {
            return detectedAPI
        }
        do {
            let data = try await get(nextcloudSubscriptionURL(since: 0))
            _ = try decodeSubscriptionPullResult(data)
            detectedAPI = .nextcloud
        } catch GPodderError.http(let statusCode) where statusCode == 404 || statusCode == 405 {
            detectedAPI = .gpodder
        }

        guard let detectedAPI else {
            throw GPodderError.malformedResponse
        }
        return detectedAPI
    }
    private func ensureAuthenticated(for api: API) async throws {
        guard api == .gpodder else { return }

        if !isAuthenticated {
            let body = try JSONEncoder().encode(Login(username: configuration.username, password: password))
            let result = try await request(
                loginURL(),
                method: "POST",
                body: body
            )
            let response = result.response
            guard let cookie = response.value(forHTTPHeaderField: "Set-Cookie")?
                .split(separator: ";", maxSplits: 1)
                .first,
                !cookie.isEmpty
            else {
                throw GPodderError.malformedResponse
            }
            sessionCookie = String(cookie)
            isAuthenticated = true
        }

        guard !isDeviceRegistered else { return }
        let body = try JSONEncoder().encode(Device(caption: "PodKnot", type: "mobile"))
        _ = try await post(deviceURL(), body: body)
        isDeviceRegistered = true
    }

    nonisolated static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(
            configuration: configuration,
            delegate: GPodderRedirectDelegate(),
            delegateQueue: nil
        )
    }

    nonisolated static func permitsRedirect(from source: URL, to destination: URL) -> Bool {
        guard let sourceComponents = URLComponents(url: source, resolvingAgainstBaseURL: false),
              let destinationComponents = URLComponents(url: destination, resolvingAgainstBaseURL: false),
              let sourceScheme = sourceComponents.scheme?.lowercased(),
              let destinationScheme = destinationComponents.scheme?.lowercased(),
              let sourceHost = sourceComponents.host?.lowercased(),
              let destinationHost = destinationComponents.host?.lowercased(),
              allowsTransport(scheme: sourceScheme, host: sourceHost),
              allowsTransport(scheme: destinationScheme, host: destinationHost),
              sourceScheme == destinationScheme,
              sourceHost == destinationHost
        else {
            return false
        }
        return (sourceComponents.port ?? defaultPort(for: sourceScheme))
            == (destinationComponents.port ?? defaultPort(for: destinationScheme))
    }

    nonisolated static func redirectedRequest(
        from sourceRequest: URLRequest?,
        response: HTTPURLResponse,
        to destinationRequest: URLRequest
    ) -> URLRequest? {
        guard let source = response.url,
              let destination = destinationRequest.url,
              !isLoginURL(destination),
              permitsRedirect(from: source, to: destination)
        else {
            return nil
        }
        var redirectedRequest = destinationRequest
        for field in ["Authorization", "Cookie"] {
            if let value = sourceRequest?.value(forHTTPHeaderField: field) {
                redirectedRequest.setValue(value, forHTTPHeaderField: field)
            }
        }
        return redirectedRequest
    }

    nonisolated static func isLoginURL(_ url: URL) -> Bool {
        url.pathComponents.last?.lowercased() == "login"
    }

    nonisolated private static func allowsTransport(scheme: String, host: String) -> Bool {
        guard scheme == "http" else { return scheme == "https" }
#if DEBUG
        if host == "localhost" || host == "::1" {
            return true
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4,
              octets.allSatisfy({ Int($0).map { (0 ... 255).contains($0) } ?? false })
        else {
            return false
        }
        return Int(octets[0]) == 127
#else
        return false
#endif
    }

    nonisolated private static func defaultPort(for scheme: String) -> Int? {
        switch scheme {
        case "http":
            80
        case "https":
            443
        default:
            nil
        }
    }
}

private extension GPodderClient {
    private func subscriptionURL(for api: API, since: Int) throws -> URL {
        switch api {
        case .nextcloud:
            try nextcloudSubscriptionURL(since: since)
        case .gpodder:
            try endpoint(
                ["api", "2", "subscriptions", configuration.username, "\(configuration.deviceID).json"],
                queryItems: [URLQueryItem(name: "since", value: String(since))]
            )
        }
    }

    private func subscriptionPushURL(for api: API) throws -> URL {
        switch api {
        case .nextcloud:
            try endpoint(
                ["index.php", "apps", "gpoddersync", "subscription_change", "create"],
                queryItems: [URLQueryItem(name: "deviceid", value: configuration.deviceID)]
            )
        case .gpodder:
            try endpoint(["api", "2", "subscriptions", configuration.username, "\(configuration.deviceID).json"])
        }
    }

    private func episodeActionPullURL(for api: API, since: Int) throws -> URL {
        switch api {
        case .nextcloud:
            try endpoint(
                ["index.php", "apps", "gpoddersync", "episode_action"],
                queryItems: [URLQueryItem(name: "since", value: "0")]
            )
        case .gpodder:
            try endpoint(
                ["api", "2", "episodes", "\(configuration.username).json"],
                queryItems: [URLQueryItem(name: "since", value: String(since))]
            )
        }
    }

    private func episodeActionPushURL(for api: API) throws -> URL {
        switch api {
        case .nextcloud:
            try endpoint(["index.php", "apps", "gpoddersync", "episode_action", "create"])
        case .gpodder:
            try endpoint(["api", "2", "episodes", "\(configuration.username).json"])
        }
    }

    func nextcloudSubscriptionURL(since: Int) throws -> URL {
        try endpoint(
            ["index.php", "apps", "gpoddersync", "subscriptions"],
            queryItems: [URLQueryItem(name: "since", value: String(since))]
        )
    }

    func loginURL() throws -> URL {
        try endpoint(["api", "2", "auth", configuration.username, "login.json"])
    }

    func deviceURL() throws -> URL {
        try endpoint(["api", "2", "devices", configuration.username, "\(configuration.deviceID).json"])
    }

    func endpoint(_ pathComponents: [String], queryItems: [URLQueryItem] = []) throws -> URL {
        guard var url = baseURL else {
            throw GPodderError.invalidServerURL
        }
        for component in pathComponents {
            url.appendPathComponent(component)
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw GPodderError.invalidServerURL
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw GPodderError.invalidServerURL
        }
        return url
    }

    func get(_ url: URL) async throws -> Data {
        let result = try await request(url, method: "GET")
        return result.data
    }

    func post(_ url: URL, body: Data) async throws -> Data {
        let result = try await request(url, method: "POST", body: body)
        return result.data
    }

    func request(
        _ url: URL,
        method: String,
        body: Data? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("PodKnot/1.0", forHTTPHeaderField: "User-Agent")
        let credentialHeader = sessionCookie == nil ? "Authorization" : "Cookie"
        request.setValue(sessionCookie ?? basicAuthorization, forHTTPHeaderField: credentialHeader)
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            let (data, response) = try await session.data(for: request)
            return try validatedResponse(response, data: data)
        } catch let error as GPodderError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw GPodderError.transport(error.localizedDescription)
        }
    }

    func validatedResponse(
        _ response: URLResponse,
        data: Data
    ) throws -> (data: Data, response: HTTPURLResponse) {
        guard let response = response as? HTTPURLResponse else {
            throw GPodderError.malformedResponse
        }
        switch response.statusCode {
        case 200 ... 299:
            return (data, response)
        case 300 ... 399:
            guard let location = response.value(forHTTPHeaderField: "Location"),
                  let destination = URL(string: location, relativeTo: response.url)?.absoluteURL,
                  Self.isLoginURL(destination)
            else {
                throw GPodderError.http(response.statusCode)
            }
            throw GPodderError.authentication
        case 401, 403:
            throw GPodderError.authentication
        case 429:
            throw GPodderError.rateLimited
        case 500 ... 599:
            throw GPodderError.server(response.statusCode)
        default:
            throw GPodderError.http(response.statusCode)
        }
    }

    func decodeSubscriptionPullResult(_ data: Data) throws -> GPodderSubscriptionPullResult {
        let decoder = JSONDecoder()
        if let response = try? decoder.decode(SubscriptionResponse.self, from: data) {
            return GPodderSubscriptionPullResult(
                add: response.add,
                remove: response.remove,
                timestamp: response.timestamp?.value ?? 0
            )
        }
        if let urls = try? decoder.decode([String].self, from: data) {
            return GPodderSubscriptionPullResult(add: urls, remove: [], timestamp: 0)
        }
        if let subscriptions = try? decoder.decode([Subscription].self, from: data) {
            return GPodderSubscriptionPullResult(add: subscriptions.map(\.url), remove: [], timestamp: 0)
        }
        throw GPodderError.malformedResponse
    }

    func decodeEpisodeActionPullResult(_ data: Data) throws -> GPodderEpisodeActionPullResult {
        let decoder = JSONDecoder()
        if let actions = try? decoder.decode([GPodderEpisodeAction].self, from: data) {
            return GPodderEpisodeActionPullResult(
                actions: actions,
                serverTimestamp: actions.map(\.timestamp).max()
            )
        }
        guard let response = try? decoder.decode(EpisodeActionResponse.self, from: data),
              let actions = response.actions ?? response.data
        else {
            throw GPodderError.malformedResponse
        }
        return GPodderEpisodeActionPullResult(actions: actions, serverTimestamp: response.timestamp?.value)
    }

    func decodeMutationResponse(_ data: Data) throws -> MutationResponse {
        guard !data.isEmpty else {
            return MutationResponse(updateURLs: nil, timestamp: nil)
        }
        guard let response = try? JSONDecoder().decode(MutationResponse.self, from: data) else {
            throw GPodderError.malformedResponse
        }
        return response
    }

    static func normalizedBaseURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              allowsTransport(scheme: scheme, host: host)
        else {
            return nil
        }
        components.scheme = scheme
        components.host = host
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        components.percentEncodedPath = components.percentEncodedPath.trimmingCharacters(
            in: CharacterSet(charactersIn: "/")
        )
        if !components.percentEncodedPath.isEmpty {
            components.percentEncodedPath = "/\(components.percentEncodedPath)"
        }
        return components.url
    }
}

private final class GPodderRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(GPodderClient.redirectedRequest(
            from: task.originalRequest ?? task.currentRequest,
            response: response,
            to: request
        ))
    }
}

private struct Login: Encodable {
    let username: String
    let password: String
}

private struct Device: Encodable {
    let caption: String
    let type: String
}

private struct SubscriptionChange: Encodable {
    let add: [String]
    let remove: [String]
}

private struct SubscriptionResponse: Decodable {
    let add: [String]
    let remove: [String]
    let timestamp: GPodderTimestamp?

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        add = try container.decodeIfPresent([String].self, forKey: .add) ?? []
        remove = try container.decodeIfPresent([String].self, forKey: .remove) ?? []
        timestamp = try container.decodeIfPresent(GPodderTimestamp.self, forKey: .timestamp)
    }

    private enum CodingKeys: String, CodingKey {
        case add
        case remove
        case timestamp
    }
}

private struct Subscription: Decodable {
    let url: String
}

private struct EpisodeActionResponse: Decodable {
    let actions: [GPodderEpisodeAction]?
    let data: [GPodderEpisodeAction]?
    let timestamp: GPodderTimestamp?
}

private struct MutationResponse: Decodable {
    let updateURLs: [[String]]?
    let timestamp: GPodderTimestamp?

    var rewrites: [GPodderURLRewrite] {
        (updateURLs ?? []).compactMap { pair in
            guard pair.count == 2 else { return nil }
            return GPodderURLRewrite(oldURL: pair[0], newURL: pair[1])
        }
    }

    private enum CodingKeys: String, CodingKey {
        case updateURLs = "update_urls"
        case timestamp
    }
}
// swiftlint:enable file_length
