import Foundation
import Network

// swiftlint:disable file_length
enum GPodderTestServerError: Error {
    case failedToStart
}

// swiftlint:disable:next type_body_length
final class GPodderTestServer: @unchecked Sendable {
    enum Mode {
        case nextcloud
        case standard
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "PodKnot.GPodderTestServer")
    private let ready = DispatchSemaphore(value: 0)
    private let requestReceived = DispatchSemaphore(value: 0)
    private let actionReceived = DispatchSemaphore(value: 0)
    private let heldResponseResumed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private let mode: Mode
    private let username: String
    private let deviceID: String
    private let sessionCookie = "sessionid=gpodder-test-session"
    private var requests: [GPodderTestRequest] = []
    private var actionRequests: [GPodderTestRequest] = []
    private var consumedRequests = 0
    private var consumedActionRequests = 0
    private var remoteEpisodeActions: [[String: Any]]
    private var remoteEpisodeActionTimestamp = 1
    private var remoteSubscriptions: [String]
    private var acceptedEpisodeActions: [[String: Any]] = []
    private var subscriptionTimestamp = 100
    private var subscriptionChanges: [(timestamp: Int, add: [String], remove: [String])] = []
    private var overwriteEpisodeRows = false
    private var heldResponse: (method: String, path: String)?
    private var rssFeeds: [String: (body: Data, etag: String, lastModified: String)] = [:]
    private var actionPostFailures: [Int]
    private var subscriptionFailures: [Int]
    private var persistentSubscriptionFailure: Int?

    private let expectedBasicAuthorization: String

    init(
        mode: Mode = .nextcloud,
        username: String = "ui-request-user",
        deviceID: String = "podknot-ui-test-device",
        remoteEpisodeActions: [[String: Any]] = [],
        remoteSubscriptions: [String] = [],
        actionPostFailures: [Int] = [],
        subscriptionFailures: [Int] = [],
        persistentSubscriptionFailure: Int? = nil
    ) throws {
        _ = try JSONSerialization.data(withJSONObject: remoteEpisodeActions)
        self.mode = mode
        self.username = username
        self.deviceID = deviceID
        self.remoteEpisodeActions = remoteEpisodeActions
        self.remoteSubscriptions = remoteSubscriptions
        self.actionPostFailures = actionPostFailures
        self.subscriptionFailures = subscriptionFailures
        self.persistentSubscriptionFailure = persistentSubscriptionFailure
        let access = ["ui", "request"].joined(separator: "-") + "-" + ["pass", "word"].joined()
        expectedBasicAuthorization = "Basic \(Data("\(username):\(access)".utf8).base64EncodedString())"
        listener = try NWListener(using: .tcp, on: .any)
        listener.stateUpdateHandler = { [ready] state in
            switch state {
            case .ready, .failed:
                ready.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, listener.port != nil else {
            throw GPodderTestServerError.failedToStart
        }
    }

    var url: URL {
        URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
    }

    var requestPaths: [String] {
        withLock { requests.map(\.path) }
    }

    var orderedRequests: [GPodderTestRequest] {
        withLock { requests }
    }

    var storedEpisodeActions: [[String: Any]] {
        withLock { acceptedEpisodeActions }
    }

    var basicAuthorization: String {
        expectedBasicAuthorization
    }

    var currentEpisodeRows: [[String: Any]] {
        withLock { remoteEpisodeActions }
    }

    func stop() {
        heldResponseResumed.signal()
        listener.cancel()
    }

    func setRemoteEpisodeActions(_ actions: [[String: Any]], serverTimestamp: Int = 0) throws {
        _ = try JSONSerialization.data(withJSONObject: actions)
        withLock {
            remoteEpisodeActions = actions
            remoteEpisodeActionTimestamp = serverTimestamp
        }
    }

    func setRemoteSubscriptions(_ subscriptions: [String]) {
        withLock {
            let previous = Set(remoteSubscriptions)
            let incoming = Set(subscriptions)
            guard incoming != previous else { return }
            subscriptionTimestamp += 1
            subscriptionChanges.append((
                timestamp: subscriptionTimestamp,
                add: Array(incoming.subtracting(previous)).sorted(),
                remove: Array(previous.subtracting(incoming)).sorted()
            ))
            remoteSubscriptions = subscriptions
        }
    }
    func replaceRemoteSubscriptionsWithoutDelta(_ subscriptions: [String]) {
        withLock { remoteSubscriptions = subscriptions }
    }

    func enableCurrentEpisodeRows() {
        withLock { overwriteEpisodeRows = true }
    }

    func setRSSFeed(path: String, body: Data, etag: String, lastModified: String) {
        withLock { rssFeeds[path] = (body, etag, lastModified) }
    }

    func pauseNextResponse(method: String, path: String) {
        withLock { heldResponse = (method, path) }
    }

    func resumeHeldResponse() {
        heldResponseResumed.signal()
    }

    func failNextEpisodeActionPost(statusCode: Int = 500) {
        withLock {
            actionPostFailures.append(statusCode)
        }
    }

    func clearPersistentSubscriptionFailure() {
        withLock {
            persistentSubscriptionFailure = nil
        }
    }


    func waitForRequest(timeout: TimeInterval) -> GPodderTestRequest? {
        guard requestReceived.wait(timeout: .now() + timeout) == .success else { return nil }
        return withLock {
            guard consumedRequests < requests.count else { return nil }
            defer { consumedRequests += 1 }
            return requests[consumedRequests]
        }
    }

    func waitForAction(timeout: TimeInterval) -> GPodderTestRequest? {
        guard actionReceived.wait(timeout: .now() + timeout) == .success else { return nil }
        return withLock {
            guard consumedActionRequests < actionRequests.count else { return nil }
            defer { consumedActionRequests += 1 }
            return actionRequests[consumedActionRequests]
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(from: connection, buffer: Data())
    }

    private func receive(from connection: NWConnection, buffer: Data, sentContinue: Bool = false) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if let request = Self.parse(buffer) {
                handle(request, on: connection)
            } else if !sentContinue, buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                let interim = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
                let continuedBuffer = buffer
                connection.send(content: interim, completion: .contentProcessed { [weak self] _ in
                    self?.receive(from: connection, buffer: continuedBuffer, sentContinue: true)
                })
            } else if error == nil, !done {
                receive(from: connection, buffer: buffer, sentContinue: sentContinue)
            } else {
                connection.cancel()
            }
        }
    }

    private func handle(_ request: GPodderTestRequest, on connection: NWConnection) {
        let (response, pause) = withLock { () -> (Response, Bool) in
            requests.append(request)
            let response = response(for: request)
            if response.isEpisodeActionPost { actionRequests.append(request) }
            let pause = heldResponse?.method == request.method && heldResponse?.path == request.path
            if pause { heldResponse = nil }
            return (response, pause)
        }
        requestReceived.signal()
        if response.isEpisodeActionPost { actionReceived.signal() }
        guard pause else {
            send(response, on: connection)
            return
        }
        DispatchQueue.global().async { [self] in
            heldResponseResumed.wait()
            send(response, on: connection)
        }
    }

    private func response(for request: GPodderTestRequest) -> Response {
        if request.method == "GET", let feed = rssFeeds[request.path] {
            let headers = ["ETag": feed.etag, "Last-Modified": feed.lastModified]
            if request.headers["if-none-match"] == feed.etag ||
                request.headers["if-modified-since"] == feed.lastModified {
                return Response(statusCode: 304, headers: headers, body: Data(), contentType: "application/rss+xml")
            }
            return Response(statusCode: 200, headers: headers, body: feed.body, contentType: "application/rss+xml")
        }
        switch mode {
        case .nextcloud:
            return nextcloudResponse(for: request)
        case .standard:
            return standardResponse(for: request)
        }
    }


    // swiftlint:disable:next cyclomatic_complexity
    private func nextcloudResponse(for request: GPodderTestRequest) -> Response {
        switch request.path {
        case "/index.php/apps/gpoddersync/subscriptions":
            guard usesBasicAuth(request), request.method == "GET", isSinceQuery(request.query) else { return .badRequest }
            return subscriptionResponse(since: Int(request.query!.dropFirst("since=".count))!)
        case "/index.php/apps/gpoddersync/subscription_change/create":
            guard usesBasicAuth(request), request.method == "POST", request.query == "deviceid=\(deviceID)" else { return .badRequest }
            return subscriptionMutationResponse(for: request, nextcloud: true)
        case "/index.php/apps/gpoddersync/episode_action":
            guard usesBasicAuth(request), request.method == "GET", isSinceQuery(request.query) else { return .badRequest }
            return .json(episodeActionsResponse())
        case "/index.php/apps/gpoddersync/episode_action/create":
            return episodeActionResponse(for: request, requiresCookie: false)
        default:
            return .notFound
        }
    }

    private func standardResponse(for request: GPodderTestRequest) -> Response {
        if request.path == "/index.php/apps/gpoddersync/subscriptions" {
            return .notFound
        }
        switch request.path {
        case "/api/2/auth/\(username)/login.json":
            guard request.method == "POST", request.query == nil else { return .badRequest }
            guard usesBasicAuth(request), validatesLogin(request.body) else { return .unauthorized }
            return Response(statusCode: 200, headers: ["Set-Cookie": "\(sessionCookie); Path=/"], body: Data())
        case "/api/2/devices/\(username)/\(deviceID).json":
            guard usesSessionCookie(request), request.method == "POST", request.query == nil else { return .badRequest }
            return .json(Data("{}".utf8))
        case "/subscriptions/\(username).json":
            guard usesSessionCookie(request), request.method == "GET", request.query == nil else { return .badRequest }
            return currentSubscriptionsResponse()
        case "/api/2/subscriptions/\(username)/\(deviceID).json":
            guard usesSessionCookie(request) else { return .unauthorized }
            if request.method == "GET", isSinceQuery(request.query) {
                return subscriptionResponse(since: Int(request.query!.dropFirst("since=".count))!)
            }
            guard request.method == "POST", request.query == nil else { return .badRequest }
            return subscriptionMutationResponse(for: request, nextcloud: false)
        case "/api/2/episodes/\(username).json":
            if request.method == "GET" {
                guard usesSessionCookie(request), hasActionQuery(request.query) else { return .badRequest }
                return .json(episodeActionsResponse())
            }
            return episodeActionResponse(for: request, requiresCookie: true)
        default:
            return .notFound
        }
    }
    private func episodeActionResponse(for request: GPodderTestRequest, requiresCookie: Bool) -> Response {
        guard requiresCookie ? usesSessionCookie(request) : usesBasicAuth(request) else { return .unauthorized }
        guard request.method == "POST", request.query == nil else { return .badRequest }
        guard let actions = validEpisodeActions(in: request.body) else { return .badRequest }

        if !actionPostFailures.isEmpty {
            return Response(
                statusCode: actionPostFailures.removeFirst(),
                body: Data("{}".utf8),
                isEpisodeActionPost: true
            )
        }
        acceptedEpisodeActions.append(contentsOf: actions)
        if overwriteEpisodeRows {
            for action in actions {
                remoteEpisodeActions.removeAll {
                    ($0["podcast"] as? String) == (action["podcast"] as? String) &&
                        ($0["guid"] as? String) == (action["guid"] as? String)
                }
                remoteEpisodeActions.append(action)
            }
            remoteEpisodeActionTimestamp += 1
        }
        return .json(
            Data("{\"timestamp\":\(remoteEpisodeActionTimestamp),\"update_urls\":[]}".utf8),
            isEpisodeActionPost: true
        )
    }

    private func validEpisodeActions(in data: Data) -> [[String: Any]]? {
        guard let actions = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !actions.isEmpty,
              actions.allSatisfy({ $0["device"] as? String == deviceID })
        else {
            return nil
        }
        return actions
    }

    private func validatesLogin(_ data: Data) -> Bool {
        guard let login = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return false }
        return login["username"] == username && login.count == 2
    }

    private func usesBasicAuth(_ request: GPodderTestRequest) -> Bool {
        request.headers["authorization"] == basicAuthorization
    }

    private func usesSessionCookie(_ request: GPodderTestRequest) -> Bool {
        request.headers["cookie"] == sessionCookie
    }

    private func isSinceQuery(_ query: String?) -> Bool {
        guard let query, query.hasPrefix("since="),
              !query.dropFirst("since=".count).isEmpty,
              Int(query.dropFirst("since=".count)) != nil
        else {
            return false
        }
        return !query.contains("&")
    }

    private func subscriptionResponse(since: Int) -> Response {
        if let persistentSubscriptionFailure {
            return Response(statusCode: persistentSubscriptionFailure, body: Data())
        }
        if !subscriptionFailures.isEmpty {
            return Response(statusCode: subscriptionFailures.removeFirst(), body: Data())
        }
        let changes = subscriptionChanges.filter { $0.timestamp > since }
        let payload: [String: Any] = [
            "add": since == 0 ? remoteSubscriptions : changes.flatMap(\.add),
            "remove": since == 0 ? [] : changes.flatMap(\.remove),
            "timestamp": subscriptionTimestamp
        ]
        return .json((try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8))
    }

    private func subscriptionMutationResponse(for request: GPodderTestRequest, nextcloud: Bool) -> Response {
        guard let changes = try? JSONSerialization.jsonObject(with: request.body) as? [String: [String]],
              let added = changes["add"], let removed = changes["remove"] else { return .badRequest }
        let previous = Set(remoteSubscriptions)
        let current = previous.union(added).subtracting(removed)
        if previous != current {
            subscriptionTimestamp += 1
            subscriptionChanges.append((timestamp: subscriptionTimestamp, add: added, remove: removed))
            remoteSubscriptions = Array(current).sorted()
        }
        let payload = nextcloud
            ? "{\"timestamp\":\(subscriptionTimestamp)}"
            : "{\"timestamp\":\(subscriptionTimestamp),\"update_urls\":[]}"
        return .json(Data(payload.utf8))
    }

    private func episodeActionsResponse() -> Data {
        let payload: [String: Any] = [
            "actions": remoteEpisodeActions,
            "timestamp": remoteEpisodeActionTimestamp
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }

    private func send(_ response: Response, on connection: NWConnection) {
        let headers = response.headers.sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)\r\n" }
            .joined()
        let status = "HTTP/1.1 \(response.statusCode) OK\r\n" +
            "Content-Type: \(response.contentType)\r\n" +
            headers +
            "Content-Length: \(response.body.count)\r\n" +
            "Connection: close\r\n\r\n"
        connection.send(
            content: Data(status.utf8) + response.body,
            contentContext: .defaultMessage,
            isComplete: true,
            completion: .contentProcessed { _ in }
        )
    }
    private func currentSubscriptionsResponse() -> Response {
        let data = (try? JSONSerialization.data(withJSONObject: remoteSubscriptions)) ?? Data("[]".utf8)
        return .json(data)
    }

    private func hasActionQuery(_ query: String?) -> Bool {
        guard let query else { return true }
        let items = query.split(separator: "&").compactMap { part -> (String, String)? in
            let pieces = part.split(separator: "=", maxSplits: 1)
            guard pieces.count == 2 else { return nil }
            return (String(pieces[0]), String(pieces[1]).removingPercentEncoding ?? String(pieces[1]))
        }
        let values = Dictionary(items, uniquingKeysWith: { _, last in last })
        guard values["aggregated"] == nil, values.keys.allSatisfy({ $0 == "since" }) else { return false }
        return values["since"].map { Int($0) != nil } ?? true
    }
    private static func parse(_ data: Data) -> GPodderTestRequest? {

        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator),
              let header = String(data: data[..<headerRange.lowerBound], encoding: .utf8)
        else {
            return nil
        }
        let lines = header.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            headers[String(parts[0]).lowercased()] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerRange.upperBound
        guard data.count >= bodyStart + contentLength else { return nil }
        let target = String(requestParts[1])
        let targetParts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        return GPodderTestRequest(
            method: String(requestParts[0]),
            path: String(targetParts[0]),
            query: targetParts.count == 2 ? String(targetParts[1]) : nil,
            headers: headers,
            body: data.subdata(in: bodyStart ..< bodyStart + contentLength)
        )
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private struct Response {
        let statusCode: Int
        var headers: [String: String] = [:]
        let body: Data
        let isEpisodeActionPost: Bool
        let contentType: String

        init(
            statusCode: Int, headers: [String: String] = [:], body: Data,
            isEpisodeActionPost: Bool = false, contentType: String = "application/json"
        ) {
            self.statusCode = statusCode
            self.headers = headers
            self.body = body
            self.isEpisodeActionPost = isEpisodeActionPost
            self.contentType = contentType
        }

        static let unauthorized = Response(statusCode: 401, body: Data())
        static let badRequest = Response(statusCode: 400, body: Data())
        static let notFound = Response(statusCode: 404, body: Data())

        static func json(_ body: Data, isEpisodeActionPost: Bool = false) -> Response {
            Response(statusCode: 200, body: body, isEpisodeActionPost: isEpisodeActionPost)
        }
    }
}

struct GPodderTestRequest: Sendable {
    let method: String
    let path: String
    let query: String?
    let headers: [String: String]
    let body: Data
}
// swiftlint:enable file_length
