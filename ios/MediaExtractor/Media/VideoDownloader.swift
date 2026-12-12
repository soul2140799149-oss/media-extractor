import Foundation

public actor VideoDownloader {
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
        variants: [VideoVariant],
        platform: Platform,
        requestID: String? = nil,
        maximumBytes: Int = 2 * 1024 * 1024 * 1024,
        refreshMetadata: (@Sendable () async throws -> [VideoVariant])? = nil,
        progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws -> CandidateResolution<DownloadedVideo, VideoVariant> {
        let recorder = ParseTraceRecorder(requestID: requestID ?? UUID().uuidString)
        let traceID = recorder.requestID
        let initialCandidates = VideoCandidatePolicy.saveable(variants, platform: platform)
        if platform == .douyin, initialCandidates.isEmpty, !variants.isEmpty {
            throw MediaError.noCleanVideo
        }
        let initialURLs = Set(initialCandidates.map { $0.url.absoluteString })
        do {
            var result = try await resolve(
                variants: initialCandidates,
                platform: platform,
                requestID: traceID,
                recorder: recorder,
                maximumBytes: maximumBytes,
                progress: progress
            )
            result.attempts = await recorder.snapshot()
            return result
        } catch let error as MediaError {
            guard case let .candidateExhausted(reasons) = error,
                  !reasons.isEmpty,
                  reasons.allSatisfy({ ["HTTP 403", "HTTP 404", "HTTP 410"].contains($0) }),
                  let refreshMetadata
            else { throw error }
            try Task.checkCancellation()
            var refreshedCandidates = VideoCandidatePolicy.saveable(try await refreshMetadata(), platform: platform)
            let nextRevision = (initialCandidates.map(\.metadataRevision).max() ?? 0) + 1
            for index in refreshedCandidates.indices {
                refreshedCandidates[index].metadataRevision = nextRevision
            }
            let refreshed = refreshedCandidates.filter {
                !initialURLs.contains($0.url.absoluteString)
            }
            guard !refreshed.isEmpty else { throw error }
            var result = try await resolve(
                variants: refreshed,
                platform: platform,
                requestID: traceID,
                recorder: recorder,
                maximumBytes: maximumBytes,
                progress: progress
            )
            result.metadataRefreshed = true
            result.attempts = await recorder.snapshot()
            return result
        }
    }

    private func resolve(
        variants: [VideoVariant],
        platform: Platform,
        requestID: String,
        recorder: ParseTraceRecorder,
        maximumBytes: Int,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> CandidateResolution<DownloadedVideo, VideoVariant> {
        let count = variants.count
        return try await resolver.resolve(variants) { candidate, candidateIndex in
            let downloaded = try await self.client.download(
                HTTPRequest(
                    url: candidate.url,
                    headers: candidate.headers,
                    timeout: 60,
                    purpose: .download,
                    platform: platform,
                    maximumBodyBytes: maximumBytes,
                    maximumRedirects: 5,
                    trace: NetworkTraceContext(
                        requestID: requestID,
                        phase: "video_candidate",
                        candidateIndex: candidateIndex,
                        candidateSource: candidate.sourceField,
                        recorder: recorder
                    )
                ),
                progress: { bytes, expected in
                    progress(DownloadProgress(
                        candidateIndex: candidateIndex,
                        candidateCount: count,
                        bytesWritten: bytes,
                        totalBytesExpected: expected
                    ))
                }
            )
            do {
                try Task.checkCancellation()
                try self.validator.validateVideoFile(downloaded.fileURL, contentType: downloaded.contentType)
                let lowerType = downloaded.contentType?.lowercased()
                if downloaded.finalURL.pathExtension.lowercased() == "m3u8"
                    || lowerType == "application/vnd.apple.mpegurl"
                    || lowerType == "application/x-mpegurl" {
                    throw MediaError.mediaValidation("HLS 候选仅用于 AVPlayer 预览，保存时继续尝试可落盘的视频候选。")
                }
                let destination = try Self.moveToOwnedTemporaryFile(
                    downloaded.fileURL,
                    contentType: downloaded.contentType,
                    sourceURL: downloaded.finalURL
                )
                return DownloadedVideo(
                    fileURL: destination,
                    contentType: downloaded.contentType,
                    sourceURL: downloaded.finalURL,
                    candidate: candidate
                )
            } catch {
                try? FileManager.default.removeItem(at: downloaded.fileURL)
                throw error
            }
        }
    }

    private static func moveToOwnedTemporaryFile(
        _ source: URL,
        contentType: String?,
        sourceURL: URL
    ) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaExtractor", isDirectory: true)
            .appendingPathComponent("videos", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let extensionName: String
        switch contentType?.lowercased() {
        case "video/quicktime": extensionName = "mov"
        case "application/vnd.apple.mpegurl", "application/x-mpegurl": extensionName = "m3u8"
        default:
            let observed = sourceURL.pathExtension.lowercased()
            extensionName = ["mp4", "mov", "m4v"].contains(observed) ? observed : "mp4"
        }
        let destination = directory.appendingPathComponent(UUID().uuidString + "." + extensionName)
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }
}
