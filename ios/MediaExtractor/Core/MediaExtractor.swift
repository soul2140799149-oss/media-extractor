import Foundation

public actor MediaExtractor {
    private let urlExtractor: URLExtractor
    private let router: PlatformRouter
    private let registry: ParserRegistry

    public init(
        registry: ParserRegistry,
        urlExtractor: URLExtractor = .init(),
        router: PlatformRouter = .init()
    ) {
        self.registry = registry
        self.urlExtractor = urlExtractor
        self.router = router
    }

    public func extract(from sourceText: String, requestID: String? = nil) async throws -> MediaResult {
        try Task.checkCancellation()
        let sourceURL = try urlExtractor.extractFirstURL(from: sourceText)
        let provider = try router.route(sourceURL, registry: registry)
        return try await provider.parse(sourceText: sourceText, sourceURL: sourceURL, requestID: requestID)
    }
}
