import Foundation

public struct RedirectResolver: Sendable {
    private let client: HTTPClient

    public init(client: HTTPClient) {
        self.client = client
    }

    public func resolve(
        _ url: URL,
        platform: Platform,
        headers: [String: String] = [:],
        maximumBodyBytes: Int = 5 * 1024 * 1024,
        cacheMode: HTTPRequestCacheMode = .standard,
        retryPolicy: RetryPolicy? = nil,
        trace: NetworkTraceContext? = nil
    ) async throws -> HTTPResponse {
        try await client.send(
            HTTPRequest(
                url: url,
                headers: headers,
                purpose: .page,
                platform: platform,
                maximumBodyBytes: maximumBodyBytes,
                maximumRedirects: 5,
                acceptedContentTypes: ["text/html", "application/json", "text/plain"],
                cacheMode: cacheMode,
                trace: trace
            ),
            retryPolicy: retryPolicy
        )
    }
}
