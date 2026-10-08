import Foundation

/// The cloud model connected in Settings, which makes chapters when the device can't (or always, when asked).
/// Choices stay on this device in UserDefaults (they are not in `SyncedSettings`); keys and tokens are in the
/// Keychain.
enum CloudModelPreferences {
    /// `CloudModelKind`; absent when nothing is connected.
    static let kindKey = "cloudModel.kind"
    static let baseURLKey = "cloudModel.baseURL"
    static let modelKey = "cloudModel.model"
    /// Use the cloud model even when the device could make the chapters itself.
    static let alwaysUseKey = "cloudModel.alwaysUse"
    static let keys = [kindKey, baseURLKey, modelKey, alwaysUseKey]
    static let chatGPTBaseURL = URL(string: "https://api.openai.com/v1")!
}

enum CloudModelKind: String, Sendable {
    /// Sign in with ChatGPT: requests count against the listener's ChatGPT plan.
    case chatGPT
    /// Any OpenAI-compatible server with a key: OpenAI, OpenRouter, a server on the network.
    case apiKey
}

struct CloudModelConnection: Equatable, Sendable {
    let kind: CloudModelKind
    let baseURL: URL
    let model: String
    let alwaysUse: Bool

    /// The connection, or nil when none is set up or it has no model chosen yet.
    static func current(_ defaults: UserDefaults = .standard) -> CloudModelConnection? {
        guard let kind = defaults.string(forKey: CloudModelPreferences.kindKey).flatMap(CloudModelKind.init),
              let model = defaults.string(forKey: CloudModelPreferences.modelKey), !model.isEmpty
        else {
            return nil
        }
        let baseURL = kind == .chatGPT ? CloudModelPreferences.chatGPTBaseURL
            : defaults.string(forKey: CloudModelPreferences.baseURLKey).flatMap(URL.init(string:))
        guard let baseURL else { return nil }
        return CloudModelConnection(kind: kind, baseURL: baseURL, model: model,
                                    alwaysUse: defaults.bool(forKey: CloudModelPreferences.alwaysUseKey))
    }
}

enum CloudModelError: LocalizedError, Equatable {
    case notConnected
    /// The key was refused, or the ChatGPT sign-in expired and couldn't be renewed: connect again in Settings.
    case unauthorized
    /// Rate limited, or the ChatGPT plan's allowance is used up for now.
    case limitReached
    /// Network or server trouble that passes.
    case temporary
    /// The server turned the request down, for example an unknown model.
    case rejected(String)
    /// The reply wasn't what was asked for.
    case unusableReply

    /// Errors after which the same request may succeed later, so nothing is saved.
    var passes: Bool {
        switch self {
        case .unauthorized, .limitReached, .temporary: true
        case .notConnected, .rejected, .unusableReply: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notConnected: "No cloud model is connected."
        case .unauthorized: "The cloud model needs signing in again."
        case .limitReached: "The cloud model’s limit is reached for now."
        case .temporary: "The cloud model couldn’t be reached."
        case .rejected(let message): "The cloud model refused the request: \(message)"
        case .unusableReply: "The cloud model’s reply couldn’t be read."
        }
    }
}

/// Sends one prompt to the connected cloud model and returns its text. API-key servers get Chat Completions, which
/// every OpenAI-compatible server speaks; a ChatGPT sign-in gets the streamed Responses API its plan usage requires.
actor CloudModelClient {
    enum SecretKey {
        static let apiKey = "apiKey"
        static let accessToken = "chatGPT.accessToken"
        static let refreshToken = "chatGPT.refreshToken"
        /// Seconds since 1970 when the access token expires.
        static let expiresAt = "chatGPT.expiresAt"
        /// The `oaiapp_…` client ID OpenAI issued on the first sign-in, reused afterwards.
        static let clientID = "chatGPT.clientID"
        /// A `urn:uuid:…` naming this install to OpenAI, made on the first sign-in.
        static let hostID = "chatGPT.hostID"
    }

    static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!

    nonisolated let secrets: any GPodderSecretStoring
    /// The UserDefaults suite holding the choices; nil for the standard one. A name, since UserDefaults isn't
    /// Sendable.
    private nonisolated let defaultsSuite: String?
    private let session: URLSession

    init(
        secrets: any GPodderSecretStoring = GPodderKeychain(service: "xyz.kuvshynov.FeedHouse.cloudModel"),
        defaultsSuite: String? = nil,
        session: URLSession = .shared
    ) {
        self.secrets = secrets
        self.defaultsSuite = defaultsSuite
        self.session = session
    }

    private nonisolated var defaults: UserDefaults {
        defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    nonisolated var connection: CloudModelConnection? {
        CloudModelConnection.current(defaults)
    }

    /// The model's text reply to `input`, following `instructions`.
    func complete(instructions: String, input: String) async throws -> String {
        guard let connection else { throw CloudModelError.notConnected }
        switch connection.kind {
        case .apiKey:
            guard let key = try secrets.value(for: SecretKey.apiKey) else { throw CloudModelError.unauthorized }
            return try await chatCompletion(connection, key: key, instructions: instructions, input: input)
        case .chatGPT:
            do {
                return try await response(connection, token: try await accessToken(), instructions: instructions,
                                          input: input)
            } catch CloudModelError.unauthorized {
                // The token may have been revoked before it expired; renew it once.
                return try await response(connection, token: try await accessToken(forceRefresh: true),
                                          instructions: instructions, input: input)
            }
        }
    }

    /// The models the server offers, for the picker in Settings.
    func listModels(kind: CloudModelKind, baseURL: URL) async throws -> [String] {
        struct List: Decodable {
            struct Model: Decodable {
                let id: String
                let visibility: String?
            }
            let data: [Model]
        }
        var request = URLRequest(url: baseURL.appending(path: "models"))
        switch kind {
        case .apiKey:
            if let key = try secrets.value(for: SecretKey.apiKey) {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        case .chatGPT:
            request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        }
        let data = try await send(request)
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw CloudModelError.unusableReply }
        // A ChatGPT account lists models it can't pick; those it can are marked "list".
        return list.data.filter { ($0.visibility ?? "list") == "list" }.map(\.id).sorted()
    }

    func connectAPIKey(baseURL: URL, key: String) throws {
        try secrets.set(key, for: SecretKey.apiKey)
        defaults.set(baseURL.absoluteString, forKey: CloudModelPreferences.baseURLKey)
        defaults.set(CloudModelKind.apiKey.rawValue, forKey: CloudModelPreferences.kindKey)
    }

    /// Saves the tokens of a finished ChatGPT sign-in.
    func connectChatGPT(_ tokens: TokenResponse, clientID: String) throws {
        try store(tokens)
        try secrets.set(clientID, for: SecretKey.clientID)
        defaults.set(CloudModelKind.chatGPT.rawValue, forKey: CloudModelPreferences.kindKey)
    }

    /// Forgets the connection and its secrets. The ChatGPT client and host IDs are kept for the next sign-in.
    func disconnect() throws {
        for key in [SecretKey.apiKey, SecretKey.accessToken, SecretKey.refreshToken, SecretKey.expiresAt] {
            try secrets.removeValue(for: key)
        }
        for key in CloudModelPreferences.keys where key != CloudModelPreferences.alwaysUseKey {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: ChatGPT tokens

    struct TokenResponse: Decodable, Sendable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: TimeInterval?
        let scope: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case scope
        }
    }

    /// Posts a form to OpenAI's token endpoint: the code exchange at sign-in, or a refresh.
    func requestToken(_ form: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // `+` would read as a space in a form body.
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let data = try await send(request)
        guard let tokens = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw CloudModelError.unusableReply
        }
        return tokens
    }

    private var refreshing: Task<String, any Error>?

    /// A current access token, renewed when it is about to expire. Concurrent callers share one renewal, since
    /// each renewal replaces the refresh token.
    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let token = try secrets.value(for: SecretKey.accessToken),
           let expiresAt = try secrets.value(for: SecretKey.expiresAt).flatMap(TimeInterval.init),
           expiresAt - 60 > Date.now.timeIntervalSince1970 {
            return token
        }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh() async throws -> String {
        guard let refreshToken = try secrets.value(for: SecretKey.refreshToken),
              let clientID = try secrets.value(for: SecretKey.clientID)
        else {
            throw CloudModelError.unauthorized
        }
        let tokens: TokenResponse
        do {
            tokens = try await requestToken([
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
                "client_id": clientID,
                "resource": CloudModelPreferences.chatGPTBaseURL.absoluteString
            ])
        } catch CloudModelError.rejected {
            // The refresh token expired (30 days unused) or was revoked.
            throw CloudModelError.unauthorized
        }
        try store(tokens)
        return tokens.accessToken
    }

    private func store(_ tokens: TokenResponse) throws {
        try secrets.set(tokens.accessToken, for: SecretKey.accessToken)
        if let refreshToken = tokens.refreshToken {
            try secrets.set(refreshToken, for: SecretKey.refreshToken)
        }
        let expiresAt = Date.now.timeIntervalSince1970 + (tokens.expiresIn ?? 3_600)
        try secrets.set(String(expiresAt), for: SecretKey.expiresAt)
    }

    // MARK: Requests

    private func chatCompletion(
        _ connection: CloudModelConnection, key: String, instructions: String, input: String
    ) async throws -> String {
        struct Reply: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            let choices: [Choice]
        }
        var request = URLRequest(url: connection.baseURL.appending(path: "chat/completions"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": connection.model,
            "messages": [["role": "system", "content": instructions], ["role": "user", "content": input]],
            "response_format": ["type": "json_object"]
        ])
        let data = try await send(request)
        guard let content = (try? JSONDecoder().decode(Reply.self, from: data))?.choices.first?.message.content else {
            throw CloudModelError.unusableReply
        }
        return content
    }

    /// The Responses API as ChatGPT plan usage requires it: streamed and not stored. The text counts only once the
    /// stream reports the response completed.
    private func response(
        _ connection: CloudModelConnection, token: String, instructions: String, input: String
    ) async throws -> String {
        var request = URLRequest(url: connection.baseURL.appending(path: "responses"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": connection.model,
            "instructions": instructions,
            "input": input,
            "store": false,
            "stream": true
        ])
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudModelError.temporary
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes.prefix(4_096) { body.append(byte) }
            throw Self.error(status: http.statusCode, body: body)
        }
        var text = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data:"),
                  let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any],
                  let type = event["type"] as? String
            else {
                continue
            }
            switch type {
            case "response.output_text.delta":
                text += event["delta"] as? String ?? ""
            case "response.completed":
                return text
            case "response.failed", "error":
                let failure = (event["response"] as? [String: Any])?["error"] as? [String: Any] ?? event
                throw Self.error(code: failure["code"] as? String, message: failure["message"] as? String)
            default:
                continue
            }
        }
        throw CloudModelError.temporary
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudModelError.temporary
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Self.error(status: http.statusCode, body: data)
        }
        return data
    }

    static func error(status: Int, body: Data) -> CloudModelError {
        let detail = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"]
        let fields = detail as? [String: Any]
        let message = fields?["message"] as? String ?? detail as? String ?? "HTTP \(status)"
        switch status {
        case 401, 403: return .unauthorized
        case 429: return .limitReached
        case 408, 500...: return .temporary
        default: return error(code: fields?["code"] as? String, message: message)
        }
    }

    static func error(code: String?, message: String?) -> CloudModelError {
        switch code {
        case "rate_limit", "rate_limit_exceeded", "subscription_sharing_usage_limit_exceeded",
             "subscription_sharing_usage_unavailable":
            return .limitReached
        case "invalid_api_key", "invalid_token":
            return .unauthorized
        case "server_error":
            return .temporary
        default:
            return .rejected(message ?? code ?? "unknown error")
        }
    }
}
