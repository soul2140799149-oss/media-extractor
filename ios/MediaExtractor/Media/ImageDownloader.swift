import Foundation

public actor ImageDownloader {
    public enum Purpose: Sendable {
        case preview
        case save
    }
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
        purpose: Purpose = .preview,
        requestID: String? = nil,
        maximumBytes: Int = 100 * 1024 * 1024
    ) async throws -> CandidateResolution<DownloadedImage, ImageCandidate> {
        let recorder = ParseTraceRecorder(requestID: requestID ?? UUID().uuidString)
        let traceID = recorder.requestID
        let selectable = purpose == .preview
            ? ImagePreviewPolicy.candidates(candidates, platform: platform)
            : ImageCandidatePolicy.saveable(candidates, platform: platform)
        guard !selectable.isEmpty else { throw MediaError.noVerifiedCleanCandidate }
        var resolution = try await resolver.resolve(selectable) { candidate, index in
            let response = try await self.client.send(
                HTTPRequest(
                    url: candidate.url,
                    headers: candidate.headers,
                    purpose: .image,
                    platform: platform,
                    maximumBodyBytes: purpose == .preview ? min(maximumBytes, 12 * 1024 * 1024) : maximumBytes,
                    maximumRedirects: 5,
                    trace: NetworkTraceContext(
                        requestID: traceID,
                        phase: "image_candidate",
                        candidateIndex: index,
                        candidateSource: candidate.sourceField,
                        recorder: recorder
                    )
                )
            )
            try self.validator.validateImage(data: response.body, contentType: response.contentType)
            let data = purpose == .preview ? try ImageProcessor().previewData(response.body) : response.body
            let validation = try self.validator.validateImage(data: data, contentType: purpose == .preview ? "image/jpeg" : response.contentType)
            return DownloadedImage(
                data: data,
                contentType: purpose == .preview ? "image/jpeg" : response.contentType,
                sourceURL: response.finalURL,
                candidate: candidate,
                actualUTI: validation.actualUTI,
                width: validation.width,
                height: validation.height
            )
        }
        resolution.attempts = await recorder.snapshot()
        return resolution
    }
}
