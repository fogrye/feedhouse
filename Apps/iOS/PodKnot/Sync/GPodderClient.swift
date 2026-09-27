import Foundation
// swiftlint:disable file_length
actor GPodderClient {
    private enum API: Equatable {
        case nextcloud
        case standard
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
        session: URLSession? = nil,
        persistedCapabilities: GPodderServerCapabilities? = nil
    ) {
        self.configuration = configuration
        self.password = password
        self.session = session ?? Self.makeSession()
        baseURL = Self.normalizedBaseURL(configuration.serverURL)
        basicAuthorization = "Basic \(Data("\(configuration.username):\(password)".utf8).base64EncodedString())"
        if let persistedCapabilities {
            detectedAPI = persistedCapabilities.kind == .nextcloud ? .nextcloud : .standard
        }
    }
    func testConnection() async throws -> GPodderServerCapabilities {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        return capabilities(for: api)
    }
    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let data = try await get(currentSubscriptionURL(for: api))
        let result = try decodeSubscriptionPullResult(data, requiresCursor: false)
        let removed = Set(result.remove)
        return GPodderSubscriptionPullResult(
            add: result.add.filter { !removed.contains($0) }, remove: [], timestamp: result.timestamp
        )
    }
    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let data = try await get(subscriptionURL(for: api, since: since))
        return try decodeSubscriptionPullResult(data, requiresCursor: true)
    }
    func pushSubscriptions(body: Data) async throws -> GPodderSubscriptionPushResult {
        guard let changes = try? JSONDecoder().decode(SubscriptionChange.self, from: body),
              changes.add.count + changes.remove.count <= 100,
              (changes.add + changes.remove).allSatisfy(Self.validAddress)
        else { throw GPodderError.malformedResponse }
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let data = try await post(subscriptionPushURL(for: api), body: body)
        let response = try decodeMutationResponse(data, for: api)
        return GPodderSubscriptionPushResult(
            rewrites: response.rewrites,
            serverTimestamp: response.timestamp?.value
        )
    }
    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult {
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let result = try await request(episodeActionPullURL(for: api, query: query), method: "GET")
        let date = result.response.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate)
        let requiresCursor: Bool
        if case .incremental = query { requiresCursor = true } else { requiresCursor = false }
        return try decodeEpisodeActionPullResult(result.data, httpDate: date, requiresCursor: requiresCursor)
    }
    func pushEpisodeActions(body: Data) async throws -> GPodderEpisodeActionPushResult {
        guard let actions = try? JSONDecoder().decode([GPodderEpisodeAction].self, from: body),
              !actions.isEmpty, actions.count <= 100,
              actions.allSatisfy({
                  Self.validAddress($0.podcast) && Self.validAddress($0.episode)
                      && $0.timestamp != nil && ($0.action == "play" || $0.action == "new")
              })
        else { throw GPodderError.malformedResponse }
        let api = try await detectAPI()
        try await ensureAuthenticated(for: api)
        let data = try await post(episodeActionPushURL(for: api), body: body)
        let response = try decodeMutationResponse(data, for: api)
        return GPodderEpisodeActionPushResult(
            rewrites: response.rewrites,
            serverTimestamp: response.timestamp?.value
        )
    }
    private func capabilities(for api: API) -> GPodderServerCapabilities {
        GPodderServerCapabilities(kind: api == .nextcloud ? .nextcloud : .standard)
    }
    private func detectAPI() async throws -> API {
        if let detectedAPI { return detectedAPI }
        do {
            let data = try await get(nextcloudSubscriptionURL(since: 0))
            _ = try decodeSubscriptionPullResult(data)
            detectedAPI = .nextcloud
        } catch GPodderError.http(let statusCode) where statusCode == 404 || statusCode == 405 {
            detectedAPI = .standard
        }
        guard let detectedAPI else { throw GPodderError.malformedResponse }
        return detectedAPI
    }
    private func ensureAuthenticated(for api: API) async throws {
        guard api == .standard else { return }
        if !isAuthenticated {
            let body = try JSONEncoder().encode(Login(username: configuration.username, password: password))
            let result = try await request(loginURL(), method: "POST", body: body)
            guard let cookie = result.response.value(forHTTPHeaderField: "Set-Cookie")?
                .split(separator: ";", maxSplits: 1).first, !cookie.isEmpty else {
                throw GPodderError.malformedResponse
            }
            sessionCookie = String(cookie)
            isAuthenticated = true
        }
        guard !isDeviceRegistered else { return }
        _ = try await post(deviceURL(), body: JSONEncoder().encode(Device(caption: "PodKnot", type: "mobile")))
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
              destinationComponents.user == nil, destinationComponents.password == nil,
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
    private func currentSubscriptionURL(for api: API) throws -> URL {
        switch api {
        case .nextcloud:
            return try nextcloudSubscriptionURL(since: 0)
        case .standard:
            return try endpoint(["subscriptions", "\(configuration.username).json"])
        }
    }
    private func subscriptionURL(for api: API, since: Int) throws -> URL {
        switch api {
        case .nextcloud:
            return try nextcloudSubscriptionURL(since: since)
        case .standard:
            return try endpoint(
                ["api", "2", "subscriptions", configuration.username, "\(configuration.deviceID).json"],
                queryItems: [URLQueryItem(name: "since", value: String(since))]
            )
        }
    }
    private func subscriptionPushURL(for api: API) throws -> URL {
        switch api {
        case .nextcloud:
            return try endpoint(
                ["index.php", "apps", "gpoddersync", "subscription_change", "create"],
                queryItems: [URLQueryItem(name: "deviceid", value: configuration.deviceID)]
            )
        case .standard:
            return try endpoint(["api", "2", "subscriptions", configuration.username, "\(configuration.deviceID).json"])
        }
    }
    private func episodeActionPullURL(for api: API, query: GPodderEpisodeActionQuery) throws -> URL {
        switch api {
        case .nextcloud:
            let since: Int
            switch query {
            case .incremental(let value): since = value
            case .full: since = 0
            }
            return try endpoint(["index.php", "apps", "gpoddersync", "episode_action"],
                                queryItems: [URLQueryItem(name: "since", value: String(since))])
        case .standard:
            let items: [URLQueryItem]
            switch query {
            case .incremental(let since):
                items = [URLQueryItem(name: "since", value: String(since))]
            case .full:
                items = []
            }
            return try endpoint(["api", "2", "episodes", "\(configuration.username).json"], queryItems: items)
        }
    }
    private func episodeActionPushURL(for api: API) throws -> URL {
        switch api {
        case .nextcloud: return try endpoint(["index.php", "apps", "gpoddersync", "episode_action", "create"])
        case .standard: return try endpoint(["api", "2", "episodes", "\(configuration.username).json"])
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
        let usedCookie = sessionCookie != nil
        let credentialHeader = usedCookie ? "Cookie" : "Authorization"
        request.setValue(sessionCookie ?? basicAuthorization, forHTTPHeaderField: credentialHeader)
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            let (data, response) = try await session.data(for: request)
            do {
                return try validatedResponse(response, data: data)
            } catch GPodderError.authentication {
                guard usedCookie, let http = response as? HTTPURLResponse,
                      http.statusCode == 401 ||
                        ((300 ... 399).contains(http.statusCode) &&
                         http.value(forHTTPHeaderField: "Location").flatMap {
                            URL(string: $0, relativeTo: http.url)?.absoluteURL
                         }.map(Self.isLoginURL) == true)
                else { throw GPodderError.authentication }
                sessionCookie = nil
                isAuthenticated = false
                isDeviceRegistered = false
                try await ensureAuthenticated(for: .standard)
                return try await requestOnce(url, method: method, body: body)
            }
        } catch let error as GPodderError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw GPodderError.transport(error.localizedDescription)
        }
    }

    func requestOnce(_ url: URL, method: String, body: Data?) async throws -> (data: Data, response: HTTPURLResponse) {
        var replay = URLRequest(url: url)
        replay.httpMethod = method
        replay.setValue("PodKnot/1.0", forHTTPHeaderField: "User-Agent")
        replay.setValue(sessionCookie, forHTTPHeaderField: "Cookie")
        replay.httpBody = body
        if body != nil { replay.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: replay)
        return try validatedResponse(response, data: data)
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
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               ["error", "errors"].contains(where: { key in
                   guard let value = object[key] else { return false }
                   return !(value is NSNull)
               }) {
                throw GPodderError.malformedResponse
            }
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
            if let date = Self.retryDate(from: response) {
                throw GPodderError.retryAfter(statusCode: 429, date: date)
            }
            throw GPodderError.rateLimited
        case 400 ... 499:
            throw GPodderError.http(response.statusCode)
        case 500 ... 599:
            if response.statusCode == 503, let date = Self.retryDate(from: response) {
                throw GPodderError.retryAfter(statusCode: 503, date: date)
            }
            throw GPodderError.server(response.statusCode)
        default:
            throw GPodderError.http(response.statusCode)
        }
    }

    func decodeSubscriptionPullResult(_ data: Data, requiresCursor: Bool = false) throws -> GPodderSubscriptionPullResult {
        let decoder = JSONDecoder()
        if let response = try? decoder.decode(SubscriptionResponse.self, from: data) {
            guard (response.add + response.remove).allSatisfy(Self.validAddress),
                  !requiresCursor || response.timestamp != nil
            else { throw GPodderError.malformedResponse }
            return GPodderSubscriptionPullResult(add: response.add, remove: response.remove,
                                                  timestamp: response.timestamp?.value ?? 0)
        }
        if !requiresCursor, let urls = try? decoder.decode([String].self, from: data),
           urls.allSatisfy(Self.validAddress) {
            return GPodderSubscriptionPullResult(add: urls, remove: [], timestamp: 0)
        }
        if !requiresCursor, let subscriptions = try? decoder.decode([Subscription].self, from: data),
           subscriptions.allSatisfy({ Self.validAddress($0.url) }) {
            return GPodderSubscriptionPullResult(add: subscriptions.map(\.url), remove: [], timestamp: 0)
        }
        throw GPodderError.malformedResponse
    }

    func decodeEpisodeActionPullResult(
        _ data: Data, httpDate: Date? = nil, requiresCursor: Bool = false
    ) throws -> GPodderEpisodeActionPullResult {
        let decoder = JSONDecoder()
        if !requiresCursor, let actions = try? decoder.decode([GPodderEpisodeAction].self, from: data) {
            return GPodderEpisodeActionPullResult(actions: actions, serverTimestamp: nil,
                                                   responseServerTime: httpDate)
        }
        guard let response = try? decoder.decode(EpisodeActionResponse.self, from: data),
              let actions = response.actions ?? response.data,
              !requiresCursor || response.timestamp != nil
        else { throw GPodderError.malformedResponse }
        return GPodderEpisodeActionPullResult(
            actions: actions, serverTimestamp: response.timestamp?.value,
            responseServerTime: response.timestamp.map { Date(timeIntervalSince1970: Double($0.value)) } ?? httpDate
        )
    }

    private func decodeMutationResponse(_ data: Data, for api: API) throws -> MutationResponse {
        guard let response = try? JSONDecoder().decode(MutationResponse.self, from: data),
              response.timestamp != nil,
              api == .nextcloud || response.updateURLs != nil
        else { throw GPodderError.malformedResponse }
        return response
    }

    static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }

    static func retryDate(from response: HTTPURLResponse, now: Date = Date()) -> Date? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }
        return httpDate(value)
    }


    static func validAddress(_ text: String) -> Bool {
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { return false }
        return true
    }
    static func normalizedBaseURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              allowsTransport(scheme: scheme, host: host),
              components.user == nil, components.password == nil
        else {
            return nil
        }
        components.scheme = scheme
        components.host = host
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        let appSuffix = "index.php/apps/gpoddersync"
        var path = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(appSuffix) {
            path.removeLast(appSuffix.count)
        }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = path.isEmpty ? "" : "/\(path)"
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

private struct SubscriptionChange: Codable {
    let add: [String]
    let remove: [String]
}

private struct SubscriptionResponse: Decodable {
    let add: [String]
    let remove: [String]
    let timestamp: GPodderTimestamp?

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.add) || container.contains(.remove) else {
            throw DecodingError.dataCorruptedError(forKey: .add, in: container, debugDescription: "Missing subscription changes")
        }
        add = try container.contains(.add) ? container.decode([String].self, forKey: .add) : []
        remove = try container.contains(.remove) ? container.decode([String].self, forKey: .remove) : []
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

private struct EpisodeActionTimestamp: Decodable {
    let timestamp: GPodderTimestamp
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
        (updateURLs ?? []).map { GPodderURLRewrite(oldURL: $0[0], newURL: $0[1]) }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        updateURLs = try container.decodeIfPresent([[String]].self, forKey: .updateURLs)
        if let updateURLs, updateURLs.contains(where: { $0.count != 2 }) {
            throw DecodingError.dataCorruptedError(forKey: .updateURLs, in: container,
                                                   debugDescription: "Invalid URL rewrite")
        }
        timestamp = try container.decodeIfPresent(GPodderTimestamp.self, forKey: .timestamp)
    }

    private enum CodingKeys: String, CodingKey {
        case updateURLs = "update_urls"
        case timestamp
    }
}
// swiftlint:enable file_length
