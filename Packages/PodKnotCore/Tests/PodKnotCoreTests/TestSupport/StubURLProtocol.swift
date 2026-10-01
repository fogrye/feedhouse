import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct TestRoute: Sendable {
    let session: URLSession
    let token: String
}

/// Runs `operation` against a session whose requests are answered by `handler`,
/// and always removes the route afterwards, even when the operation throws.
@MainActor
func withRoute<Result>(
    _ handler: @escaping @Sendable (URLRequest) -> StubURLProtocol.Response,
    operation: (TestRoute) async throws -> Result
) async throws -> Result {
    let route = await makeSession(handler)
    do {
        let result = try await operation(route)
        await StubURLProtocol.remove(token: route.token)
        return result
    } catch {
        await StubURLProtocol.remove(token: route.token)
        throw error
    }
}

/// The value of the first query item called `name` in `url`.
func queryValue(_ name: String, in url: URL?) -> String? {
    guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    return components.queryItems?.first { $0.name == name }?.value
}

private func makeSession(_ handler: @escaping @Sendable (URLRequest) -> StubURLProtocol.Response) async -> TestRoute {
    let token = UUID().uuidString
    await StubURLProtocol.install(token: token, handler: handler)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    configuration.httpAdditionalHeaders = ["X-PodKnot-Test-Route": token]
    return TestRoute(session: URLSession(configuration: configuration), token: token)
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Response: Sendable {
        case response(Int, String, url: URL? = nil, headers: [String: String] = [:])
        case chunks(Int, [Data], headers: [String: String])
        case failure(URLError)
    }

    private static let routes = RouteRegistry()
    private lazy var loading = Loading(urlProtocol: self)

    static func install(
        token: String,
        handler: @escaping @Sendable (URLRequest) -> Response
    ) async {
        await routes.install(token: token, handler: handler)
    }

    static func requests(for token: String) async -> [URLRequest] {
        await routes.requests(for: token)
    }

    static func remove(token: String) async {
        await routes.remove(token: token)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-PodKnot-Test-Route") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = request
        guard let token = request.value(forHTTPHeaderField: "X-PodKnot-Test-Route") else {
            return
        }
        let routes = Self.routes
        let callback = loading
        Task { [routes, callback, request, token] in
            let result = await routes.respond(to: request, token: token)
            callback.complete(result, for: request)
        }
    }

    override func stopLoading() {
        loading.cancel()
    }

    // The lock serializes cancellation against the non-Sendable URLProtocol callback lifecycle.
    private final class Loading: @unchecked Sendable {
        private let lock = NSLock()
        private var urlProtocol: StubURLProtocol?
        private var isFinished = false

        init(urlProtocol: StubURLProtocol) {
            self.urlProtocol = urlProtocol
        }

        func cancel() {
            lock.lock()
            isFinished = true
            urlProtocol = nil
            lock.unlock()
        }

        func complete(_ result: Response, for request: URLRequest) {
            lock.lock()
            guard !isFinished, let urlProtocol, let client = urlProtocol.client else {
                lock.unlock()
                return
            }
            isFinished = true
            self.urlProtocol = nil
            lock.unlock()

            switch result {
            case .response(let statusCode, let body, let responseURL, let headers):
                let url = responseURL ?? request.url!
                let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: headers)!
                client.urlProtocol(urlProtocol, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(urlProtocol, didLoad: Data(body.utf8))
                client.urlProtocolDidFinishLoading(urlProtocol)
            case .chunks(let statusCode, let chunks, let headers):
                let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: headers)!
                client.urlProtocol(urlProtocol, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks {
                    client.urlProtocol(urlProtocol, didLoad: chunk)
                }
                client.urlProtocolDidFinishLoading(urlProtocol)
            case .failure(let error):
                client.urlProtocol(urlProtocol, didFailWithError: error)
            }
        }
    }

    private actor RouteRegistry {
        private var handlers = [String: @Sendable (URLRequest) -> Response]()
        private var recordedRequests = [String: [URLRequest]]()

        func install(token: String, handler: @escaping @Sendable (URLRequest) -> Response) {
            handlers[token] = handler
            recordedRequests[token] = []
        }

        func requests(for token: String) -> [URLRequest] {
            recordedRequests[token, default: []]
        }
        func remove(token: String) {
            handlers[token] = nil
            recordedRequests[token] = nil
        }

        func respond(to request: URLRequest, token: String) -> Response {
            recordedRequests[token, default: []].append(request)
            return handlers[token]?(request) ?? .failure(URLError(.badServerResponse))
        }
    }
}
