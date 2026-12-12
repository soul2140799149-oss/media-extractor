import Foundation
import CoreGraphics

struct GalleryThumbnail: Sendable {
    let image: CGImage
    let sourceURL: URL
}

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
        try await resolve(candidates: candidates, platform: platform, purpose: purpose,
                          requestID: requestID, maximumBytes: maximumBytes) { response, candidate, original in
            let data = purpose == .preview ? try ImageProcessor().previewData(response.body) : response.body
            let validation = purpose == .preview
                ? try self.validator.validateImage(data: data, contentType: "image/jpeg") : original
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
    }

    // Display the decoded thumbnail directly. No intermediate JPEG encode/decode on the UI thread.
    func thumbnail(candidates: [ImageCandidate], platform: Platform, requestID: String?) async throws
        -> CandidateResolution<GalleryThumbnail, ImageCandidate> {
        try await resolve(candidates: candidates, platform: platform, purpose: .preview,
                          requestID: requestID, maximumBytes: 12 * 1024 * 1024) { response, _, _ in
            guard let image = ImageProcessor().downsample(
                data: response.body, maximumPixelSize: CGFloat(ImagePreviewPolicy.maximumPixelSize)
            ) else { throw MediaError.mediaValidation("无法生成图片预览。") }
            return GalleryThumbnail(image: image, sourceURL: response.finalURL)
        }
    }

    func original(for asset: ImageAsset, platform: Platform, requestID: String?,
                  cache: ImageResolutionCache) async throws -> DownloadedImage {
        try Task.checkCancellation()
        if let cached = await cache.value(for: asset),
           !ImageCandidatePolicy.saveable([cached.candidate], platform: platform).isEmpty {
            return cached
        }
        let resolution = try await download(candidates: asset.candidates, platform: platform,
                                            purpose: .save, requestID: requestID)
        try Task.checkCancellation()
        await cache.insert(resolution.value, for: asset)
        return resolution.value
    }

    private func resolve<Value: Sendable>(
        candidates: [ImageCandidate], platform: Platform, purpose: Purpose, requestID: String?,
        maximumBytes: Int,
        transform: @escaping @Sendable (HTTPResponse, ImageCandidate, ImageValidationResult) throws -> Value
    ) async throws -> CandidateResolution<Value, ImageCandidate> {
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
            try Task.checkCancellation()
            let validation = try self.validator.validateImage(data: response.body, contentType: response.contentType)
            return try transform(response, candidate, validation)
        }
        resolution.attempts = await recorder.snapshot()
        return resolution
    }
}
