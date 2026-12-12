@preconcurrency import Foundation

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse)
    func download(
        for request: URLRequest,
        maximumBytes: Int,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (URL, HTTPURLResponse)
}

public struct HTTPTransportDiagnosticState: Sendable {
    public var networkSessionIdentity: String
    public var cookieStoreReadyState: String
    public var cookieCount: Int
}

public protocol HTTPTransportDiagnostics: Sendable {
    func diagnosticState(for url: URL) -> HTTPTransportDiagnosticState
}

private final class TransferControl: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var progressTask: Task<Void, Never>?
    private var cancelled = false
    private var exceededLimit = false

    func start(_ task: URLSessionTask, progressTask: Task<Void, Never>? = nil) {
        lock.lock()
        self.task = task
        self.progressTask = progressTask
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled { task.cancel() } else { task.resume() }
    }

    func finish() -> Bool {
        lock.lock()
        let poller = progressTask
        let tooLarge = exceededLimit
        progressTask = nil
        task = nil
        lock.unlock()
        poller?.cancel()
        return tooLarge
    }

    func cancel(overLimit: Bool = false) {
        lock.lock()
        cancelled = true
        exceededLimit = exceededLimit || overLimit
        let transfer = task
        let poller = progressTask
        lock.unlock()
        transfer?.cancel()
        poller?.cancel()
    }
}

private final class RedirectBlockingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Registration can occur on any executor. Only URLSession's serial delegate
    // queue mutates the buffers, so appending a chunk never copies a shared Data.
    private final class Body {
        let limit: Int
        let continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>
        var data = Data()
        var tooLarge = false

        init(limit: Int, continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
            self.limit = limit
            self.continuation = continuation
        }
    }

    private let lock = NSLock()
    private var bodies: [Int: Body] = [:]

    func register(_ task: URLSessionDataTask, limit: Int, continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
        lock.withLock { bodies[task.taskIdentifier] = Body(limit: limit, continuation: continuation) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let body = lock.withLock({ bodies[dataTask.taskIdentifier] }) else {
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(body.limit) {
            body.tooLarge = true
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > 0 {
            body.data.reserveCapacity(min(Int(response.expectedContentLength), 1024 * 1024))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let body = lock.withLock({ bodies[dataTask.taskIdentifier] }), !body.tooLarge else { return }
        guard data.count <= body.limit - body.data.count else {
            body.tooLarge = true
            dataTask.cancel()
            return
        }
        body.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let body = lock.withLock({ bodies.removeValue(forKey: task.taskIdentifier) }) else { return }
        if body.tooLarge {
            body.continuation.resume(throwing: NetworkError.responseTooLarge(body.limit))
        } else if let error {
            body.continuation.resume(throwing: error)
        } else if let response = task.response as? HTTPURLResponse {
            body.continuation.resume(returning: (body.data, response))
        } else {
            body.continuation.resume(throwing: NetworkError.invalidResponse)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let redirectDelegate: RedirectBlockingDelegate
    private let networkSessionIdentity = String(UUID().uuidString.prefix(8))

    public init(cookieStore: HTTPCookieStorage? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        if let cookieStore { configuration.httpCookieStorage = cookieStore }
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = true
        let delegate = RedirectBlockingDelegate()
        self.redirectDelegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard maximumBytes >= 0 else { throw NetworkError.responseTooLarge(maximumBytes) }
        let control = TransferControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                redirectDelegate.register(task, limit: maximumBytes, continuation: continuation)
                control.start(task)
            }
        } onCancel: {
            control.cancel()
        }
    }

    public func download(
        for request: URLRequest,
        maximumBytes: Int,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (URL, HTTPURLResponse) {
        try Task.checkCancellation()
        let box = TransferControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: request) { temporaryURL, rawResponse, error in
                    if box.finish() {
                        continuation.resume(throwing: NetworkError.responseTooLarge(maximumBytes))
                        return
                    }
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let temporaryURL, let response = rawResponse as? HTTPURLResponse else {
                        continuation.resume(throwing: NetworkError.invalidResponse)
                        return
                    }
                    do {
                        let values = try temporaryURL.resourceValues(forKeys: [.fileSizeKey])
                        if let size = values.fileSize, size > maximumBytes {
                            throw NetworkError.responseTooLarge(maximumBytes)
                        }
                        let directory = FileManager.default.temporaryDirectory
                            .appendingPathComponent("MediaExtractorTransport", isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        let stableURL = directory.appendingPathComponent(UUID().uuidString + ".download")
                        try FileManager.default.moveItem(at: temporaryURL, to: stableURL)
                        continuation.resume(returning: (stableURL, response))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                let progressTask = Task.detached {
                    while !Task.isCancelled {
                        let received = task.countOfBytesReceived
                        let expected = task.countOfBytesExpectedToReceive > 0
                            ? task.countOfBytesExpectedToReceive
                            : nil
                        progress(received, expected)
                        if received > Int64(maximumBytes) || (expected ?? 0) > Int64(maximumBytes) {
                            box.cancel(overLimit: true)
                            break
                        }
                        try? await Task.sleep(nanoseconds: 150_000_000)
                    }
                }
                box.start(task, progressTask: progressTask)
            }
        } onCancel: {
            box.cancel()
        }
    }
}

extension URLSessionTransport: HTTPTransportDiagnostics {
    public func diagnosticState(for url: URL) -> HTTPTransportDiagnosticState {
        let cookieStore = session.configuration.httpCookieStorage
        return HTTPTransportDiagnosticState(
            networkSessionIdentity: networkSessionIdentity,
            cookieStoreReadyState: cookieStore == nil ? "notReady" : "ready",
            cookieCount: cookieStore?.cookies(for: url)?.count ?? 0
        )
    }
}

public actor HTTPClient {
    public static let mobileSafariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    public static let imageAccept = "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"

    private let transport: any HTTPTransport
    private let safetyPolicy: URLSafetyPolicy
    private let defaultRetryPolicy: RetryPolicy
    private let diagnosticBuffer: ColdLaunchDiagnosticBuffer?
    public nonisolated let networkSessionIdentity: String

    public init(
        transport: any HTTPTransport = URLSessionTransport(),
        safetyPolicy: URLSafetyPolicy = .init(),
        retryPolicy: RetryPolicy = .init(),
        diagnosticBuffer: ColdLaunchDiagnosticBuffer? = nil
    ) {
        self.transport = transport
        self.safetyPolicy = safetyPolicy
        self.defaultRetryPolicy = retryPolicy
        self.diagnosticBuffer = diagnosticBuffer
        self.networkSessionIdentity = (transport as? any HTTPTransportDiagnostics)?
            .diagnosticState(for: URL(string: "https://localhost/")!)
            .networkSessionIdentity ?? String(UUID().uuidString.prefix(8))
    }

    public func send(
        _ request: HTTPRequest,
        retryPolicy: RetryPolicy? = nil
    ) async throws -> HTTPResponse {
        var request = request
        let policy = retryPolicy ?? defaultRetryPolicy
        var currentURL = try safetyPolicy.validate(request.url, purpose: request.purpose, platform: request.platform)
        var chain: [RedirectHop] = []
        var visited: Set<String> = [currentURL.absoluteString]
        recordNetworkDiagnostic(event: "redirect_started", request: request, url: currentURL, redirectCount: 0)

        for hop in 0...request.maximumRedirects {
            try Task.checkCancellation()
            if request.platform == .xiaohongshu,
               request.purpose == .page,
               let embedded = URLSafetyPolicy.xiaohongshuRedirectPathTarget(currentURL) {
                let target = try safetyPolicy.validate(embedded, purpose: .page, platform: .xiaohongshu)
                Self.adjustHeaders(&request, from: currentURL, to: target)
                currentURL = target
                if !visited.insert(currentURL.absoluteString).inserted { throw NetworkError.redirectLoop }
            }
            let result = try await performDataRequest(
                request,
                url: currentURL,
                retryPolicy: policy
            )
            let status = result.response.statusCode
            if Self.redirectStatusCodes.contains(status) {
                guard hop < request.maximumRedirects else {
                    throw NetworkError.tooManyRedirects(request.maximumRedirects)
                }
                guard let location = Self.header("Location", from: result.response) else {
                    throw NetworkError.missingRedirectLocation
                }
                let nextURL = try safetyPolicy.redirectTarget(
                    currentURL: currentURL,
                    location: location,
                    purpose: request.purpose,
                    platform: request.platform
                )
                guard visited.insert(nextURL.absoluteString).inserted else {
                    throw NetworkError.redirectLoop
                }
                chain.append(.init(statusCode: status, sourceURL: currentURL, targetURL: nextURL))
                Self.adjustHeaders(&request, from: currentURL, to: nextURL)
                currentURL = nextURL
                continue
            }
            let contentType = Self.header("Content-Type", from: result.response)?.lowercased()
            guard (200..<300).contains(status) else {
                throw NetworkError.httpStatus(status, contentType)
            }
            if result.data.count > request.maximumBodyBytes {
                throw NetworkError.responseTooLarge(request.maximumBodyBytes)
            }
            if !request.acceptedContentTypes.isEmpty,
               !request.acceptedContentTypes.contains(where: { contentType?.hasPrefix($0.lowercased()) == true }) {
                throw NetworkError.invalidContentType(contentType)
            }
            recordNetworkDiagnostic(
                event: "redirect_finished",
                request: request,
                url: currentURL,
                statusCode: status,
                redirectCount: chain.count,
                finalHost: PlatformRouter.normalizedHost(currentURL)
            )
            return HTTPResponse(
                finalURL: currentURL,
                statusCode: status,
                headers: Self.stringHeaders(result.response),
                body: result.data,
                redirectChain: chain
            )
        }
        throw NetworkError.tooManyRedirects(request.maximumRedirects)
    }

    public func download(
        _ request: HTTPRequest,
        retryPolicy: RetryPolicy? = nil,
        allowHTTPErrorResponse: Bool = false,
        progress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }
    ) async throws -> HTTPDownloadedFile {
        var request = request
        let policy = retryPolicy ?? defaultRetryPolicy
        var currentURL = try safetyPolicy.validate(request.url, purpose: request.purpose, platform: request.platform)
        var chain: [RedirectHop] = []
        var visited: Set<String> = [currentURL.absoluteString]

        for hop in 0...request.maximumRedirects {
            try Task.checkCancellation()
            let result = try await performDownloadRequest(
                request,
                url: currentURL,
                retryPolicy: policy,
                progress: progress
            )
            let status = result.response.statusCode
            if Self.redirectStatusCodes.contains(status) {
                try? FileManager.default.removeItem(at: result.fileURL)
                guard hop < request.maximumRedirects else {
                    throw NetworkError.tooManyRedirects(request.maximumRedirects)
                }
                guard let location = Self.header("Location", from: result.response) else {
                    throw NetworkError.missingRedirectLocation
                }
                let nextURL = try safetyPolicy.redirectTarget(
                    currentURL: currentURL,
                    location: location,
                    purpose: request.purpose,
                    platform: request.platform
                )
                guard visited.insert(nextURL.absoluteString).inserted else { throw NetworkError.redirectLoop }
                chain.append(.init(statusCode: status, sourceURL: currentURL, targetURL: nextURL))
                Self.adjustHeaders(&request, from: currentURL, to: nextURL)
                currentURL = nextURL
                continue
            }
            let contentType = Self.header("Content-Type", from: result.response)?.lowercased()
            guard (200..<300).contains(status) || allowHTTPErrorResponse else {
                try? FileManager.default.removeItem(at: result.fileURL)
                throw NetworkError.httpStatus(status, contentType)
            }
            return HTTPDownloadedFile(
                fileURL: result.fileURL,
                finalURL: currentURL,
                statusCode: status,
                headers: Self.stringHeaders(result.response),
                redirectChain: chain
            )
        }
        throw NetworkError.tooManyRedirects(request.maximumRedirects)
    }

    private func performDataRequest(
        _ request: HTTPRequest,
        url: URL,
        retryPolicy: RetryPolicy
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var attempt = 1
        while true {
            let startedAt = Date()
            do {
                let urlRequest = Self.makeURLRequest(request, url: url)
                recordNetworkDiagnostic(
                    event: "first_http_request",
                    request: request,
                    url: url,
                    note: "transportAttempt_\(attempt)"
                )
                let (data, response) = try await transport.data(
                    for: urlRequest,
                    maximumBytes: request.maximumBodyBytes
                )
                recordNetworkDiagnostic(
                    event: "first_http_response",
                    request: request,
                    url: url,
                    statusCode: response.statusCode,
                    finalHost: response.url.map(PlatformRouter.normalizedHost),
                    note: "transportAttempt_\(attempt)"
                )
                if retryPolicy.retryableStatusCodes.contains(response.statusCode), attempt < retryPolicy.maximumAttempts {
                    await recordTrace(
                        request: request, url: url, attempt: attempt, startedAt: startedAt,
                        statusCode: response.statusCode,
                        contentType: Self.header("Content-Type", from: response), byteCount: data.count,
                        retryReason: "retryable_http_status", outcome: "retry"
                    )
                    let delay = retryPolicy.delayNanoseconds(
                        for: attempt,
                        retryAfter: Self.header("Retry-After", from: response)
                    )
                    try await Task.sleep(nanoseconds: delay)
                    attempt += 1
                    continue
                }
                await recordTrace(
                    request: request, url: url, attempt: attempt, startedAt: startedAt,
                    statusCode: response.statusCode,
                    contentType: Self.header("Content-Type", from: response), byteCount: data.count,
                    outcome: (200..<300).contains(response.statusCode) ? "success" : "rejected"
                )
                return (data, response)
            } catch is CancellationError {
                recordNetworkDiagnostic(
                    event: "http_failure",
                    request: request,
                    url: url,
                    failureStage: .cancellation,
                    failureErrorType: "CancellationError",
                    note: "transportAttempt_\(attempt)"
                )
                await recordTrace(request: request, url: url, attempt: attempt, startedAt: startedAt, retryReason: "cancelled", outcome: "cancelled")
                throw NetworkError.cancelled
            } catch {
                recordNetworkDiagnostic(
                    event: "http_failure",
                    request: request,
                    url: url,
                    failureStage: ColdLaunchFailureStage.classify(error),
                    failureErrorType: TraceSanitizer.safeReason(error),
                    note: "transportAttempt_\(attempt)"
                )
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    await recordTrace(request: request, url: url, attempt: attempt, startedAt: startedAt, retryReason: "cancelled", outcome: "cancelled")
                    throw NetworkError.cancelled
                }
                guard retryPolicy.shouldRetry(error: error, attempt: attempt) else {
                    await recordTrace(request: request, url: url, attempt: attempt, startedAt: startedAt, retryReason: TraceSanitizer.safeReason(error), outcome: "failed")
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                        throw NetworkError.timeout
                    }
                    if error is NetworkError { throw error }
                    throw NetworkError.connection(error.localizedDescription)
                }
                await recordTrace(request: request, url: url, attempt: attempt, startedAt: startedAt, retryReason: TraceSanitizer.safeReason(error), outcome: "retry")
                try await Task.sleep(nanoseconds: retryPolicy.delayNanoseconds(for: attempt))
                attempt += 1
            }
        }
    }

    private func performDownloadRequest(
        _ request: HTTPRequest,
        url: URL,
        retryPolicy: RetryPolicy,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (fileURL: URL, response: HTTPURLResponse) {
        var attempt = 1
        while true {
            let startedAt = Date()
            do {
                let urlRequest = Self.makeURLRequest(request, url: url)
                let result = try await transport.download(
                    for: urlRequest,
                    maximumBytes: request.maximumBodyBytes,
                    progress: progress
                )
                if retryPolicy.retryableStatusCodes.contains(result.1.statusCode),
                   attempt < retryPolicy.maximumAttempts {
                    let byteCount = try? result.0.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    await recordTrace(
                        request: request, url: url, attempt: attempt, startedAt: startedAt,
                        statusCode: result.1.statusCode,
                        contentType: Self.header("Content-Type", from: result.1), byteCount: byteCount,
                        retryReason: "retryable_http_status", outcome: "retry"
                    )
                    try? FileManager.default.removeItem(at: result.0)
                    let delay = retryPolicy.delayNanoseconds(
                        for: attempt,
                        retryAfter: Self.header("Retry-After", from: result.1)
                    )
                    try await Task.sleep(nanoseconds: delay)
                    attempt += 1
                    continue
                }
                let byteCount = try? result.0.resourceValues(forKeys: [.fileSizeKey]).fileSize
                await recordTrace(
                    request: request, url: url, attempt: attempt, startedAt: startedAt,
                    statusCode: result.1.statusCode,
                    contentType: Self.header("Content-Type", from: result.1), byteCount: byteCount,
                    outcome: (200..<300).contains(result.1.statusCode) ? "success" : "rejected"
                )
                return result
            } catch is CancellationError {
                await recordTrace(request: request, url: url, attempt: attempt, startedAt: startedAt, retryReason: "cancelled", outcome: "cancelled")
                throw NetworkError.cancelled
            } catch {
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    throw NetworkError.cancelled
                }
                guard retryPolicy.shouldRetry(error: error, attempt: attempt) else {
                    await recordTrace(request: request, url: url, attempt: attempt, startedAt: startedAt, retryReason: TraceSanitizer.safeReason(error), outcome: "failed")
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                        throw NetworkError.timeout
                    }
                    if error is NetworkError { throw error }
                    throw NetworkError.connection(error.localizedDescription)
                }
                await recordTrace(request: request, url: url, attempt: attempt, startedAt: startedAt, retryReason: TraceSanitizer.safeReason(error), outcome: "retry")
                try await Task.sleep(nanoseconds: retryPolicy.delayNanoseconds(for: attempt))
                attempt += 1
            }
        }
    }

    private func recordTrace(
        request: HTTPRequest,
        url: URL,
        attempt: Int,
        startedAt: Date,
        statusCode: Int? = nil,
        contentType: String? = nil,
        byteCount: Int? = nil,
        retryReason: String? = nil,
        outcome: String
    ) async {
        guard let trace = request.trace else { return }
        await trace.recorder.record(AttemptTrace(
            requestID: trace.requestID,
            platform: request.platform,
            phase: trace.phase,
            attempt: attempt,
            safeURL: TraceSanitizer.safeURL(url),
            host: PlatformRouter.normalizedHost(url),
            elapsedMilliseconds: max(0, Int(Date().timeIntervalSince(startedAt) * 1_000)),
            statusCode: statusCode,
            contentType: contentType?.components(separatedBy: ";").first,
            byteCount: byteCount,
            retryReason: retryReason,
            outcome: outcome,
            candidateIndex: trace.candidateIndex,
            candidateSource: trace.candidateSource
        ))
    }

    private func recordNetworkDiagnostic(
        event: String,
        request: HTTPRequest,
        url: URL,
        statusCode: Int? = nil,
        redirectCount: Int? = nil,
        finalHost: String? = nil,
        failureStage: ColdLaunchFailureStage? = nil,
        failureErrorType: String? = nil,
        note: String? = nil
    ) {
        guard let diagnosticBuffer else { return }
        let state = (transport as? any HTTPTransportDiagnostics)?.diagnosticState(for: url)
        diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
            event: event,
            taskGenerationID: request.trace?.requestID ?? "untracked",
            supportedHost: PlatformRouter.normalizedHost(url),
            networkSessionIdentity: state?.networkSessionIdentity ?? networkSessionIdentity,
            cookieStoreReadyState: state?.cookieStoreReadyState ?? "notAvailable",
            cookieCount: state?.cookieCount ?? 0,
            requestPhase: request.trace?.phase,
            httpStatusCode: statusCode,
            redirectCount: redirectCount,
            finalHost: finalHost,
            failureStage: failureStage,
            failureErrorType: failureErrorType,
            note: note
        ))
    }

    public static func defaultHeaders(referer: URL? = nil, purpose: URLPurpose = .page) -> [String: String] {
        let accept: String
        switch purpose {
        case .image: accept = imageAccept
        case .video, .download: accept = "video/*,*/*;q=0.8"
        case .page: accept = "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8"
        }
        var headers = [
            "User-Agent": mobileSafariUserAgent,
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
            "Accept": accept,
        ]
        if let referer { headers["Referer"] = referer.absoluteString }
        return headers
    }

    private static let redirectStatusCodes: Set<Int> = [301, 302, 303, 307, 308]

    private static func adjustHeaders(_ request: inout HTTPRequest, from source: URL, to target: URL) {
        guard source.host?.lowercased() != target.host?.lowercased() ||
              source.scheme?.lowercased() != target.scheme?.lowercased() || source.port != target.port else { return }
        // URLSession can still apply the destination's own scoped cookies.
        request.headers = request.headers.filter {
            !["cookie", "authorization", "proxy-authorization"].contains($0.key.lowercased())
        }
    }

    private static func makeURLRequest(_ request: HTTPRequest, url: URL) -> URLRequest {
        let cachePolicy: URLRequest.CachePolicy = request.cacheMode == .reloadIgnoringCache
            ? .reloadIgnoringLocalAndRemoteCacheData
            : .reloadIgnoringLocalCacheData
        var result = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: request.timeout)
        result.httpMethod = request.method.rawValue
        result.httpBody = request.body
        var headers = defaultHeaders(purpose: request.purpose)
        for (name, value) in request.headers { headers[name] = value }
        for (name, value) in headers { result.setValue(value, forHTTPHeaderField: name) }
        return result
    }

    private static func header(_ name: String, from response: HTTPURLResponse) -> String? {
        response.allHeaderFields.first { String(describing: $0.key).caseInsensitiveCompare(name) == .orderedSame }
            .map { String(describing: $0.value) }
    }

    private static func stringHeaders(_ response: HTTPURLResponse) -> [String: String] {
        Dictionary(uniqueKeysWithValues: response.allHeaderFields.map {
            (String(describing: $0.key), String(describing: $0.value))
        })
    }
}
