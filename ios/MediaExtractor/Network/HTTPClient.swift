@preconcurrency import Foundation

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse)
    func download(for request: URLRequest) async throws -> (URL, HTTPURLResponse)
}

private final class RedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

    public init(cookieStore: HTTPCookieStorage = .shared) {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = cookieStore
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = true
        let delegate = RedirectBlockingDelegate()
        self.redirectDelegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let (bytes, rawResponse) = try await session.bytes(for: request)
        guard let response = rawResponse as? HTTPURLResponse else { throw NetworkError.invalidResponse }
        if response.expectedContentLength > Int64(maximumBytes) {
            throw NetworkError.responseTooLarge(maximumBytes)
        }
        var data = Data()
        data.reserveCapacity(min(maximumBytes, max(0, Int(response.expectedContentLength))))
        for try await byte in bytes {
            if data.count >= maximumBytes { throw NetworkError.responseTooLarge(maximumBytes) }
            data.append(byte)
        }
        return (data, response)
    }

    public func download(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        let (fileURL, response) = try await session.download(for: request)
        guard let response = response as? HTTPURLResponse else { throw NetworkError.invalidResponse }
        return (fileURL, response)
    }
}

public actor HTTPClient {
    public static let mobileSafariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    public static let imageAccept = "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"

    private let transport: any HTTPTransport
    private let safetyPolicy: URLSafetyPolicy
    private let defaultRetryPolicy: RetryPolicy

    public init(
        transport: any HTTPTransport = URLSessionTransport(),
        safetyPolicy: URLSafetyPolicy = .init(),
        retryPolicy: RetryPolicy = .init()
    ) {
        self.transport = transport
        self.safetyPolicy = safetyPolicy
        self.defaultRetryPolicy = retryPolicy
    }

    public func send(
        _ request: HTTPRequest,
        retryPolicy: RetryPolicy? = nil
    ) async throws -> HTTPResponse {
        let policy = retryPolicy ?? defaultRetryPolicy
        var currentURL = try safetyPolicy.validate(request.url, purpose: request.purpose, platform: request.platform)
        var chain: [RedirectHop] = []
        var visited: Set<String> = [currentURL.absoluteString]

        for hop in 0...request.maximumRedirects {
            try Task.checkCancellation()
            if request.platform == .xiaohongshu,
               request.purpose == .page,
               let embedded = URLSafetyPolicy.xiaohongshuRedirectPathTarget(currentURL) {
                currentURL = try safetyPolicy.validate(embedded, purpose: .page, platform: .xiaohongshu)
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

    private func performDataRequest(
        _ request: HTTPRequest,
        url: URL,
        retryPolicy: RetryPolicy
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var attempt = 1
        while true {
            do {
                let urlRequest = Self.makeURLRequest(request, url: url)
                let (data, response) = try await transport.data(
                    for: urlRequest,
                    maximumBytes: request.maximumBodyBytes
                )
                if retryPolicy.retryableStatusCodes.contains(response.statusCode), attempt < retryPolicy.maximumAttempts {
                    let delay = retryPolicy.delayNanoseconds(
                        for: attempt,
                        retryAfter: Self.header("Retry-After", from: response)
                    )
                    try await Task.sleep(nanoseconds: delay)
                    attempt += 1
                    continue
                }
                return (data, response)
            } catch is CancellationError {
                throw NetworkError.cancelled
            } catch {
                guard retryPolicy.shouldRetry(error: error, attempt: attempt) else {
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                        throw NetworkError.timeout
                    }
                    if error is NetworkError { throw error }
                    throw NetworkError.connection(error.localizedDescription)
                }
                try await Task.sleep(nanoseconds: retryPolicy.delayNanoseconds(for: attempt))
                attempt += 1
            }
        }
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

    private static func makeURLRequest(_ request: HTTPRequest, url: URL) -> URLRequest {
        var result = URLRequest(url: url, timeoutInterval: request.timeout)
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
