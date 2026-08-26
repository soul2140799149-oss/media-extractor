import Foundation

public enum HTTPMethod: String, Codable, Sendable {
    case get = "GET"
    case head = "HEAD"
    case post = "POST"
}

public enum HTTPRequestCacheMode: String, Codable, Sendable {
    case standard
    case reloadIgnoringCache
}

public struct HTTPRequest: Sendable {
    public var url: URL
    public var method: HTTPMethod
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval
    public var purpose: URLPurpose
    public var platform: Platform?
    public var maximumBodyBytes: Int
    public var maximumRedirects: Int
    public var acceptedContentTypes: [String]
    public var cacheMode: HTTPRequestCacheMode
    public var trace: NetworkTraceContext?

    public init(
        url: URL,
        method: HTTPMethod = .get,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 15,
        purpose: URLPurpose = .page,
        platform: Platform? = nil,
        maximumBodyBytes: Int = 5 * 1024 * 1024,
        maximumRedirects: Int = 5,
        acceptedContentTypes: [String] = [],
        cacheMode: HTTPRequestCacheMode = .standard,
        trace: NetworkTraceContext? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
        self.purpose = purpose
        self.platform = platform
        self.maximumBodyBytes = maximumBodyBytes
        self.maximumRedirects = maximumRedirects
        self.acceptedContentTypes = acceptedContentTypes
        self.cacheMode = cacheMode
        self.trace = trace
    }
}
