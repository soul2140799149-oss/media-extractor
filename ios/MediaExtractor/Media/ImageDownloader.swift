import Foundation

public actor ImageDownloader {
    private let client: HTTPClient
    private let resolver: MediaCandidateResolver
    private let validator: MediaValidator

    public init(
        client: HTTPClient,
        resolver: MediaCandidateResolver = .init(),
        validator: MediaValidator = .init()
    ) {
        self.client = client
        self.resolver = resolver
        self.validator = validator
    }

    public func download(
        candidates: [ImageCandidate],
        platform: Platform,
        maximumBytes: Int = 100 * 1024 * 1024
    ) async throws -> CandidateResolution<DownloadedImage, ImageCandidate> {
        try await resolver.resolve(candidates) { candidate, _ in
            let response = try await self.client.send(
                HTTPRequest(
                    url: candidate.url,
                    headers: candidate.headers,
                    purpose: .image,
                    platform: platform,
                    maximumBodyBytes: maximumBytes,
                    maximumRedirects: 5
                )
            )
            try self.validator.validateImage(data: response.body, contentType: response.contentType)
            return DownloadedImage(
                data: response.body,
                contentType: response.contentType,
                sourceURL: response.finalURL,
                candidate: candidate
            )
        }
    }
}
