import Foundation
@preconcurrency import AVFoundation

public struct MotionInspection: Sendable {
    public var duration: Double
    public var videoTrackCount: Int
    public var audioTrackCount: Int
}

public protocol MotionAssetInspecting: Sendable {
    func inspect(_ url: URL) async throws -> MotionInspection
}

public struct MotionAssetInspector: MotionAssetInspecting {
    public init() {}
    public func inspect(_ url: URL) async throws -> MotionInspection {
        let asset = AVURLAsset(url: url)
        do {
            let videos = try await asset.loadTracks(withMediaType: .video)
            guard !videos.isEmpty else { throw MediaError.mediaValidation("MOTION NO VIDEO TRACK") }
            let duration = try await asset.load(.duration).seconds
            let playable = try await asset.load(.isPlayable)
            guard duration.isFinite, duration > 0, playable else { throw MediaError.mediaValidation("MOTION AVASSET FAILED") }
            let audio = try await asset.loadTracks(withMediaType: .audio)
            return .init(duration: duration, videoTrackCount: videos.count, audioTrackCount: audio.count)
        } catch is CancellationError { throw CancellationError() }
        catch let error as MediaError { throw error }
        catch { throw MediaError.mediaValidation("MOTION AVASSET FAILED") }
    }
}

public struct MotionProbeResult: Sendable {
    public var fileURL: URL
    public var inspection: MotionInspection
    public var byteCount: Int
    public var httpStatus: Int
    public var candidate: VideoVariant
    public var refreshed: Bool

    public func cleanup() {
        guard fileURL.deletingLastPathComponent().standardizedFileURL == MotionProbe.directory.standardizedFileURL,
              UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent) != nil else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Separate from regular video saving: unknown download_addr candidates are diagnostic-only.
public actor MotionProbe {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MediaExtractorMotionProbe", isDirectory: true)
    private let client: HTTPClient
    private let inspector: any MotionAssetInspecting

    public init(client: HTTPClient, inspector: any MotionAssetInspecting = MotionAssetInspector()) {
        self.client = client
        self.inspector = inspector
    }

    public func download(candidates: [VideoVariant], platform: Platform,
                         refresh: (@Sendable () async throws -> [VideoVariant])? = nil) async throws -> MotionProbeResult {
        var current = candidates
        for round in 0...1 {
            do {
                let safe = VideoCandidatePolicy.previewable(current, platform: platform).filter {
                    $0.progressive != false && $0.url.pathExtension.lowercased() != "m3u8"
                }
                let resolution = try await MediaCandidateResolver().resolve(safe) { candidate, _ in
                    try await self.attempt(candidate, platform: platform)
                }
                var result = resolution.value
                result.refreshed = round == 1
                return result
            } catch let error as MediaError {
                guard round == 0, let refresh, case let .candidateExhausted(reasons) = error,
                      reasons.contains(where: { ["HTTP 403", "HTTP 404"].contains($0) }) else { throw error }
                try Task.checkCancellation()
                current = try await refresh() // Exactly once; never cache a motion URL indefinitely.
            }
        }
        throw MediaError.mediaValidation("MOTION DOWNLOAD FAILED")
    }

    private func attempt(_ candidate: VideoVariant, platform: Platform) async throws -> MotionProbeResult {
        let file = try await client.download(HTTPRequest(
            url: candidate.url, headers: candidate.headers, timeout: 15, purpose: .download,
            platform: platform, maximumBodyBytes: 200 * 1024 * 1024,
            cacheMode: .reloadIgnoringCache
        ), retryPolicy: .init(maximumAttempts: 1))
        defer { try? FileManager.default.removeItem(at: file.fileURL) }
        try Task.checkCancellation()
        guard [200, 206].contains(file.statusCode),
              let bytes = try file.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes >= 512 else {
            throw MediaError.mediaValidation("MOTION DOWNLOAD FAILED")
        }
        let handle = try FileHandle(forReadingFrom: file.fileURL)
        let prefix = try handle.read(upToCount: 512) ?? Data()
        try handle.close()
        let text = String(decoding: prefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.hasPrefix("<"), !text.hasPrefix("{"), !text.hasPrefix("["),
              file.contentType != "text/html", !text.hasPrefix("#extm3u") else {
            throw MediaError.mediaValidation("MOTION DOWNLOAD FAILED")
        }
        if let length = file.headers.first(where: { $0.key.lowercased() == "content-length" }).flatMap({ Int($0.value) }), length <= 0 {
            throw MediaError.mediaValidation("MOTION DOWNLOAD FAILED")
        }
        let inspection = try await inspector.inspect(file.fileURL)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let output = Self.directory.appendingPathComponent(UUID().uuidString + ".mp4")
        try FileManager.default.moveItem(at: file.fileURL, to: output)
        return .init(fileURL: output, inspection: inspection, byteCount: bytes,
                     httpStatus: file.statusCode, candidate: candidate, refreshed: false)
    }

    public static func status(for error: Error) -> String {
        if error is CancellationError || (error as? MediaError) == .cancelled { return "MOTION CANCELLED" }
        let reasons: [String]
        if let media = error as? MediaError, case let .candidateExhausted(values) = media { reasons = values }
        else { reasons = [error.localizedDescription] }
        if reasons.contains(where: { $0.contains("MOTION NO VIDEO TRACK") }) { return "MOTION NO VIDEO TRACK" }
        if reasons.contains(where: { $0.contains("MOTION AVASSET FAILED") }) { return "MOTION AVASSET FAILED" }
        if !reasons.isEmpty, reasons.allSatisfy({ $0 == "HTTP 403" }) { return "MOTION 403" }
        return "MOTION DOWNLOAD FAILED"
    }
}

public enum MotionRefreshMatching {
    public static func candidates(for image: ImageAsset, original: MediaResult, refreshed: MediaResult) -> [VideoVariant] {
        guard original.platform == refreshed.platform,
              let id = original.metadata["contentID"], !id.isEmpty,
              id == refreshed.metadata["contentID"] else { return [] }
        let matches = refreshed.images.filter { candidate in
            guard image.sourceIndex == candidate.sourceIndex else { return false }
            if let a = image.resourceID, let b = candidate.resourceID { return a == b }
            return image.candidates.contains { old in candidate.candidates.contains { new in
                old.url.host == new.url.host && old.url.path == new.url.path
            } }
        }
        return matches.count == 1 ? matches[0].motion?.candidates ?? [] : []
    }
}
