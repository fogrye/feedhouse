import CryptoKit
import Foundation
import Network
import os

/// Sign in with ChatGPT for open-source apps (developers.openai.com/siwc): OAuth with PKCE whose tokens let the
/// Responses API bill the listener's ChatGPT plan. OpenAI accepts only a loopback redirect,
/// `http://127.0.0.1:<port>/auth/callback`, so the app listens there while the sign-in sheet is open; the listener
/// answers the callback with a redirect to `callbackScheme`, which closes the sheet.
struct ChatGPTSignIn: Sendable {
    static let callbackScheme = "feedhouse-auth"
    static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    static let scopes = "openid offline_access resource.invoke chatgpt.tokens.use.direct"
    /// Without this scope the tokens identify the listener but can't use their plan.
    static let planScope = "chatgpt.tokens.use.direct"

    let url: URL
    private let listener: LoopbackCallback
    private let verifier: String
    private let state: String
    private let redirectURI: String
    private let clientID: String

    /// Starts listening and builds the page to open in a web authentication session.
    static func begin(client: CloudModelClient) async throws -> ChatGPTSignIn {
        let listener = try await LoopbackCallback.start()
        let secrets = client.secrets
        let hostID: String
        if let saved = try secrets.value(for: CloudModelClient.SecretKey.hostID) {
            hostID = saved
        } else {
            hostID = "urn:uuid:\(UUID().uuidString.lowercased())"
            try secrets.set(hostID, for: CloudModelClient.SecretKey.hostID)
        }
        // The first sign-in registers the app for this account; later ones reuse the client ID it was issued.
        let clientID = try secrets.value(for: CloudModelClient.SecretKey.clientID) ?? "dynamic_agent_client"
        let verifier = randomString()
        let state = randomString()
        let redirectURI = "http://127.0.0.1:\(listener.port)/auth/callback"
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "agent_name_hint", value: "FeedHouse"),
            URLQueryItem(name: "ext_agent_host_id", value: hostID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "resource", value: CloudModelPreferences.chatGPTBaseURL.absoluteString),
            URLQueryItem(name: "state", value: state),
            // Required by the flow; the ID token it ends up in isn't used, since nothing here needs the identity.
            URLQueryItem(name: "nonce", value: randomString()),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge(for: verifier))
        ]
        return ChatGPTSignIn(url: components.url!, listener: listener, verifier: verifier, state: state,
                             redirectURI: redirectURI, clientID: clientID)
    }

    /// After the sheet closes: checks the callback, exchanges its code for tokens and saves them.
    func finish(client: CloudModelClient) async throws {
        defer { listener.stop() }
        guard let query = listener.received else { throw SignInError.noCallback }
        let fields = Dictionary(query.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard fields["state"] == state else { throw SignInError.stateMismatch }
        if let error = fields["error"] { throw SignInError.denied(error) }
        guard let code = fields["code"] else { throw SignInError.noCallback }
        let issuedClientID = fields["client_id"] ?? clientID
        let tokens = try await client.requestToken([
            "grant_type": "authorization_code",
            "code": code,
            "client_id": issuedClientID,
            "redirect_uri": redirectURI,
            "code_verifier": verifier,
            "resource": CloudModelPreferences.chatGPTBaseURL.absoluteString
        ])
        guard tokens.scope?.split(separator: " ").contains(Substring(Self.planScope)) == true else {
            throw SignInError.planNotShared
        }
        try await client.connectChatGPT(tokens, clientID: issuedClientID)
    }

    func cancel() {
        listener.stop()
    }

    enum SignInError: LocalizedError, Equatable {
        case noCallback
        case stateMismatch
        case denied(String)
        case planNotShared

        var errorDescription: String? {
            switch self {
            case .noCallback, .stateMismatch: "The sign-in didn’t finish. Try again."
            case .denied("access_denied"): "This ChatGPT account can’t share its plan with FeedHouse."
            case .denied(let error): "ChatGPT sign-in failed: \(error)"
            case .planNotShared: "ChatGPT didn’t allow FeedHouse to use the plan. Try again and allow it."
            }
        }
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func randomString() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Listens on 127.0.0.1 for the browser's one callback request, keeps its query, and answers with a redirect to
/// the app's callback scheme. Loopback needs no local network permission.
final class LoopbackCallback: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var query: [URLQueryItem]?
    /// Set once, before `start` returns.
    private(set) var port: UInt16 = 0

    private init(listener: NWListener) {
        self.listener = listener
    }

    var received: [URLQueryItem]? {
        lock.withLock { query }
    }

    static func start() async throws -> LoopbackCallback {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let callback = LoopbackCallback(listener: listener)
        listener.newConnectionHandler = { [weak callback] connection in callback?.handle(connection) }
        callback.port = try await withCheckedThrowingContinuation { continuation in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<UInt16, any Error>?>(initialState: continuation)
            listener.stateUpdateHandler = { state in
                let result: Result<UInt16, any Error>
                switch state {
                case .ready: result = listener.port.map { .success($0.rawValue) } ?? .failure(URLError(.cannotConnectToHost))
                case .failed(let error): result = .failure(error)
                case .cancelled: result = .failure(CancellationError())
                default: return
                }
                pending.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }?.resume(with: result)
            }
            listener.start(queue: .global(qos: .userInitiated))
        }
        return callback
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            // The request line: GET /auth/callback?code=…&state=… HTTP/1.1
            let line = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first ?? ""
            let parts = line.split(separator: " ")
            let target = parts.count > 1 ? URLComponents(string: String(parts[1])) : nil
            let isCallback = target?.path == "/auth/callback"
            if isCallback, let self {
                lock.withLock { query = target?.queryItems ?? [] }
            }
            let reply = isCallback
                ? "HTTP/1.1 302 Found\r\nLocation: \(ChatGPTSignIn.callbackScheme)://done\r\n"
                : "HTTP/1.1 404 Not Found\r\n"
            connection.send(content: Data((reply + "Content-Length: 0\r\nConnection: close\r\n\r\n").utf8),
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
