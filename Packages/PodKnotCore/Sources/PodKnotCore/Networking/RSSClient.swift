import Foundation
#if canImport(FoundationNetworking)
@preconcurrency import FoundationNetworking
#endif

public struct RSSClient: Sendable {
    private let session: URLSession
    private let parser: RSSFeedParser

    public init(session: URLSession = .shared, parser: RSSFeedParser = RSSFeedParser()) {
        self.session = session
        self.parser = parser
    }

    public func preview(url rawURL: String) async throws -> FeedPreviewOutcome {
        previewOutcome(from: try await fetch(url: rawURL))
    }

    public func preview(url requestedURL: URL) async throws -> FeedPreviewOutcome {
        previewOutcome(from: try await fetch(url: requestedURL))
    }

    public func fetch(
        url rawURL: String,
        validators: FeedRequestValidators = FeedRequestValidators(),
        now: Date = Date(),
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> FeedFetchOutcome {
        guard let requestedURL = FeedURLNormalizer.normalize(rawURL) else {
            return .failure(.invalidInput)
        }
        return try await fetch(url: requestedURL, validators: validators, now: now, cachePolicy: cachePolicy)
    }

    public func fetch(
        url requestedURL: URL,
        validators: FeedRequestValidators = FeedRequestValidators(),
        now: Date = Date(),
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> FeedFetchOutcome {
        guard let requestedURL = FeedURLNormalizer.normalize(requestedURL) else {
            return .failure(.invalidInput)
        }

        var request = URLRequest(url: requestedURL, cachePolicy: cachePolicy)
        if let etag = validators.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified = validators.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        do {
            let (data, response) = try await receive(request)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else {
                return .failure(.transport(.badServerResponse))
            }

            let metadata = responseMetadata(for: response, now: now)
            if response.statusCode == 304 {
                return .notModified(metadata)
            }
            guard (200..<300).contains(response.statusCode) else {
                return .failure(.httpStatus(response.statusCode), metadata)
            }
            guard let effectiveURL = FeedURLNormalizer.normalize(response.url) else {
                return .failure(.invalidInput)
            }

            switch parser.parse(data, requestedURL: requestedURL, effectiveURL: effectiveURL) {
            case .success(let podcast):
                return .modified(podcast, metadata)
            case .failure(let error):
                return .failure(error)
            }
        } catch is FeedSizeExceeded {
            if Task.isCancelled { throw CancellationError() }
            return .failure(.invalidFeed)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        } catch let error as URLError {
            return .failure(.transport(error.code))
        } catch {
            return .failure(.transport(.unknown))
        }
    }

    private func previewOutcome(from outcome: FeedFetchOutcome) -> FeedPreviewOutcome {
        switch outcome {
        case .modified(let podcast, _):
            return .success(podcast)
        case .notModified:
            return .failure(.httpStatus(304))
        case .failure(let error, _):
            return .failure(error)
        }
    }

    private func receive(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let receiver = BoundedFeedReceiver()
        let transfer = URLSession(configuration: session.configuration, delegate: receiver, delegateQueue: nil)
        defer { transfer.finishTasksAndInvalidate() }
        let task = transfer.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.start(continuation)
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func headerValue(_ name: String, from response: HTTPURLResponse) -> String? {
        response.value(forHTTPHeaderField: name)
    }

    private func responseMetadata(for response: HTTPURLResponse, now: Date) -> FeedResponseMetadata {
        let cacheControl = headerValue("Cache-Control", from: response)
        let expires = headerValue("Expires", from: response)
        return FeedResponseMetadata(
            etag: headerValue("ETag", from: response),
            lastModified: headerValue("Last-Modified", from: response),
            cacheExpiration: cacheExpiration(cacheControl: cacheControl, expires: expires, now: now),
            retryAfter: retryAfter(from: headerValue("Retry-After", from: response), now: now)
        )
    }

    private func cacheExpiration(cacheControl: String?, expires: String?, now: Date) -> Date? {
        guard let cacheControl else {
            return httpDate(from: expires)
        }

        for directive in cacheControl.split(separator: ",", omittingEmptySubsequences: false) {
            let components = directive.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard components.first?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("max-age") == .orderedSame else {
                continue
            }
            guard components.count == 2,
                  let seconds = Int64(components[1].trimmingCharacters(in: .whitespacesAndNewlines)),
                  seconds >= 0
            else {
                return nil
            }
            return now.addingTimeInterval(TimeInterval(seconds))
        }

        return httpDate(from: expires)
    }

    private func retryAfter(from value: String?, now: Date) -> Date? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if let seconds = Int64(value), seconds >= 0 {
            return now.addingTimeInterval(TimeInterval(seconds))
        }
        return httpDate(from: value)
    }

    private func httpDate(from value: String?) -> Date? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}

private struct FeedSizeExceeded: Error {}

private final class BoundedFeedReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var response: URLResponse?
    private var data = Data()

    func start(_ continuation: CheckedContinuation<(Data, URLResponse), Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        self.response = response
        let oversized = response.expectedContentLength > Int64(RSSFeedParser.maximumFeedByteCount)
        lock.unlock()
        if oversized {
            finish(.failure(FeedSizeExceeded()))
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        let oversized = chunk.count > RSSFeedParser.maximumFeedByteCount - data.count
        if !oversized {
            data.append(chunk)
        }
        lock.unlock()
        if oversized {
            finish(.failure(FeedSizeExceeded()))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let result: Result<(Data, URLResponse), Error>
        if let error {
            result = .failure(error)
        } else if let response {
            result = .success((data, response))
        } else {
            result = .failure(URLError(.badServerResponse))
        }
        lock.unlock()
        finish(result)
    }

    private func finish(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
