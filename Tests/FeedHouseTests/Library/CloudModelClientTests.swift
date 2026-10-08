import Foundation
import XCTest
@testable import FeedHouse

/// The cloud model client speaks Chat Completions to API-key servers and streamed Responses to a ChatGPT sign-in,
/// renewing the sign-in's token as it expires.
final class CloudModelClientTests: XCTestCase {
    private var defaults: UserDefaults!
    private var secrets: InMemorySecrets!
    private var client: CloudModelClient!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let suite = UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        secrets = InMemorySecrets()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudStubProtocol.self]
        client = CloudModelClient(secrets: secrets, defaultsSuite: suite,
                                  session: URLSession(configuration: configuration))
        defaults.set("test-model", forKey: CloudModelPreferences.modelKey)
    }

    override func tearDown() {
        CloudStubProtocol.reset()
        super.tearDown()
    }

    func testAnAPIKeyServerGetsChatCompletions() async throws {
        try await client.connectAPIKey(baseURL: URL(string: "https://llm.example.test/v1")!, key: "sk-test")
        CloudStubProtocol.reply { _ in
            (200, #"{"choices":[{"message":{"content":"{\"chapters\":[]}"}}]}"#)
        }
        let reply = try await client.complete(instructions: "Chapters", input: "[00:00] Hi")
        XCTAssertEqual(reply, #"{"chapters":[]}"#)
        let request = try XCTUnwrap(CloudStubProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://llm.example.test/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "test-model")
    }

    func testRefusedKeysLimitsAndOutagesAreTold() async throws {
        try await client.connectAPIKey(baseURL: URL(string: "https://llm.example.test/v1")!, key: "sk-test")
        for (status, expected) in [(401, CloudModelError.unauthorized), (429, .limitReached), (503, .temporary)] {
            CloudStubProtocol.reply { _ in (status, #"{"error":{"message":"no"}}"#) }
            do {
                _ = try await client.complete(instructions: "", input: "")
                XCTFail("HTTP \(status) succeeded")
            } catch {
                XCTAssertEqual(error as? CloudModelError, expected, "HTTP \(status)")
            }
        }
    }

    func testAChatGPTSignInStreamsAnUnstoredResponse() async throws {
        try await signIn(expiresIn: 3_600)
        CloudStubProtocol.reply { _ in
            (200, Self.events([
                #"{"type":"response.output_text.delta","delta":"{\"chap"}"#,
                #"{"type":"response.output_text.delta","delta":"ters\":[]}"}"#,
                #"{"type":"response.completed","response":{}}"#
            ]))
        }
        let reply = try await client.complete(instructions: "Chapters", input: "[00:00] Hi")
        XCTAssertEqual(reply, #"{"chapters":[]}"#)
        let request = try XCTUnwrap(CloudStubProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
    }

    func testAUsedUpPlanIsALimit() async throws {
        try await signIn(expiresIn: 3_600)
        CloudStubProtocol.reply { _ in
            (200, Self.events([
                #"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#
            ]))
        }
        do {
            _ = try await client.complete(instructions: "", input: "")
            XCTFail("a failed response succeeded")
        } catch {
            XCTAssertEqual(error as? CloudModelError, .limitReached)
        }
    }

    func testAnExpiringTokenIsRenewedFirst() async throws {
        try await signIn(expiresIn: 30)
        CloudStubProtocol.reply { request in
            if request.url == CloudModelClient.tokenURL {
                return (200, #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":3600,"scope":"x"}"#)
            }
            return (200, Self.events([#"{"type":"response.completed","response":{}}"#]))
        }
        _ = try await client.complete(instructions: "", input: "")
        let requests = CloudStubProtocol.requests
        XCTAssertEqual(requests.map(\.url), [CloudModelClient.tokenURL, URL(string: "https://api.openai.com/v1/responses")])
        let form = String(decoding: requests[0].body, as: UTF8.self)
        XCTAssertTrue(form.contains("grant_type=refresh_token"))
        XCTAssertTrue(form.contains("refresh_token=refresh-1"))
        XCTAssertTrue(form.contains("client_id=oaiapp_test"))
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer access-2")
        XCTAssertEqual(try secrets.value(for: CloudModelClient.SecretKey.refreshToken), "refresh-2")
    }

    func testDisconnectingForgetsTheConnection() async throws {
        try await client.connectAPIKey(baseURL: URL(string: "https://llm.example.test/v1")!, key: "sk-test")
        XCTAssertNotNil(client.connection)
        try await client.disconnect()
        XCTAssertNil(client.connection)
        XCTAssertNil(try secrets.value(for: CloudModelClient.SecretKey.apiKey))
    }

    func testThePKCEChallengeIsTheVerifiersDigest() {
        XCTAssertEqual(ChatGPTSignIn.challenge(for: "abc"), "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0")
    }

    private func signIn(expiresIn: TimeInterval) async throws {
        let tokens = try JSONDecoder().decode(CloudModelClient.TokenResponse.self, from: Data("""
            {"access_token":"access-1","refresh_token":"refresh-1","expires_in":\(expiresIn),
             "scope":"openid chatgpt.tokens.use.direct"}
            """.utf8))
        try await client.connectChatGPT(tokens, clientID: "oaiapp_test")
    }

    private static func events(_ lines: [String]) -> String {
        lines.map { "data: \($0)\n\n" }.joined()
    }
}

/// Answers every request with `reply`'s status and body, and records the requests with their bodies.
private final class CloudStubProtocol: URLProtocol, @unchecked Sendable {
    struct Recorded {
        let request: URLRequest
        let body: Data
        var url: URL? { request.url }
        func value(forHTTPHeaderField field: String) -> String? { request.value(forHTTPHeaderField: field) }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (URLRequest) -> (Int, String) = { _ in (500, "") }
    nonisolated(unsafe) private static var recorded: [Recorded] = []

    static var requests: [Recorded] { lock.withLock { recorded } }

    static func reply(_ handler: @escaping (URLRequest) -> (Int, String)) {
        lock.withLock {
            self.handler = handler
            recorded = []
        }
    }

    static func reset() {
        lock.withLock {
            handler = { _ in (500, "") }
            recorded = []
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
        }
        let (status, text) = Self.lock.withLock {
            Self.recorded.append(Recorded(request: request, body: body))
            return Self.handler(request)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
