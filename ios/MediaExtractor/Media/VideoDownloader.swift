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
        maximumBytes: Int = 2 * 1024 * 1024 * 1024,
        progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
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
                    maximumRedirects: 5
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
