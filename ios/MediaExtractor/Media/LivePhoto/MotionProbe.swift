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
        var videoCount: Int?, audioCount: Int?, seconds: Double?
        do {
            let videos = try await asset.loadTracks(withMediaType: .video)
            videoCount = videos.count
            let audio = try await asset.loadTracks(withMediaType: .audio)
            audioCount = audio.count
            guard !videos.isEmpty else { throw MediaError.mediaValidation("MOTION NO VIDEO TRACK") }
            let duration = try await asset.load(.duration).seconds
            seconds = duration.isFinite ? duration : nil
            let playable = try await asset.load(.isPlayable)
            guard duration.isFinite, duration > 0, playable else { throw MediaError.mediaValidation("MOTION AVASSET FAILED") }
            return .init(duration: duration, videoTrackCount: videos.count, audioTrackCount: audio.count)
        } catch is CancellationError { throw CancellationError() }
        catch {
            throw MotionInspectionFailure(status: videoCount == 0 ? "MOTION NO VIDEO TRACK" : "MOTION AVASSET FAILED",
                detail: MotionErrorDetail.describe(error), videoTracks: videoCount, audioTracks: audioCount, duration: seconds)
        }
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
                         diagnostics: (@Sendable (MotionProbeDiagnostic) async -> Void)? = nil,
                         refresh: (@Sendable () async throws -> [VideoVariant])? = nil) async throws -> MotionProbeResult {
        var current = candidates
        for round in 0...1 {
            do {
                let safe = VideoCandidatePolicy.previewable(current, platform: platform).filter {
                    $0.progressive != false && $0.url.pathExtension.lowercased() != "m3u8"
                }
                let resolution = try await MediaCandidateResolver().resolve(safe) { candidate, _ in
                    try await self.attempt(candidate, platform: platform, diagnostics: diagnostics)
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

    private func attempt(_ candidate: VideoVariant, platform: Platform,
                         diagnostics: (@Sendable (MotionProbeDiagnostic) async -> Void)?) async throws -> MotionProbeResult {
        var report = MotionProbeDiagnostic()
        report.motionSource = candidate.sourceField
        report.originalHost = candidate.url.host ?? ""
        var ownedURL: URL?
        var completed = false
        defer { if !completed, let ownedURL { try? FileManager.default.removeItem(at: ownedURL) } }
        do {
            let file = try await client.download(HTTPRequest(
                url: candidate.url, headers: candidate.headers, timeout: 15, purpose: .download,
                platform: platform, maximumBodyBytes: 200 * 1024 * 1024,
                cacheMode: .reloadIgnoringCache
            ), retryPolicy: .init(maximumAttempts: 1), allowHTTPErrorResponse: true)
            defer { try? FileManager.default.removeItem(at: file.fileURL) }
            try Task.checkCancellation()
            report.httpStatus = file.statusCode
            report.finalHost = file.finalURL.host ?? ""
            report.redirectCount = file.redirectChain.count
            report.contentType = file.contentType ?? "unknown"
            report.contentLength = file.headers.first { $0.key.lowercased() == "content-length" }.flatMap { Int($0.value) }
            let bytes = try file.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            report.downloadedBytes = bytes
            guard [200, 206].contains(file.statusCode) else {
                report.status = "MOTION HTTP \(file.statusCode)"
                throw NetworkError.httpStatus(file.statusCode, file.contentType)
            }
            let handle = try FileHandle(forReadingFrom: file.fileURL)
            let prefix = try handle.read(upToCount: 512) ?? Data()
            try handle.close()
            let text = String(decoding: prefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if file.contentType == "text/html" || text.hasPrefix("<") {
                report.status = "MOTION HTML RESPONSE"; throw MediaError.mediaValidation(report.status)
            }
            if text.hasPrefix("{") || text.hasPrefix("[") || text.hasPrefix("#extm3u") {
                report.status = "MOTION NOT VIDEO"; throw MediaError.mediaValidation(report.status)
            }
            let signature = prefix.prefix(64)
            guard signature.range(of: Data("ftyp".utf8)) != nil else {
                report.signature = "ftyp MISSING"
                report.status = "MOTION INVALID CONTAINER"; throw MediaError.mediaValidation(report.status)
            }
            report.signature = "ftyp"
            guard bytes >= 512, report.contentLength != 0 else {
                report.status = "MOTION INCOMPLETE FILE"; throw MediaError.mediaValidation(report.status)
            }
            let encoded = file.headers.contains { $0.key.lowercased() == "content-encoding" }
            if !encoded, let length = report.contentLength, length != bytes {
                report.status = "MOTION INCOMPLETE FILE"; throw MediaError.mediaValidation(report.status)
            }
            if let range = file.headers.first(where: { $0.key.lowercased() == "content-range" })?.value,
               let total = range.split(separator: "/").last.flatMap({ Int($0) }), total != bytes {
                report.status = "MOTION INCOMPLETE FILE"; throw MediaError.mediaValidation(report.status)
            }
            let isMOV = file.contentType == "video/quicktime" || file.finalURL.pathExtension.lowercased() == "mov"
                || signature.range(of: Data("qt  ".utf8)) != nil
            report.fileExtension = isMOV ? ".mov" : ".mp4"
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let output = Self.directory.appendingPathComponent(UUID().uuidString + report.fileExtension)
            try FileManager.default.moveItem(at: file.fileURL, to: output)
            ownedURL = output
            let inspection = try await inspector.inspect(output)
            report.videoTracks = inspection.videoTrackCount; report.audioTracks = inspection.audioTrackCount
            report.duration = inspection.duration; report.assetError = "none"
            report.status = "MOTION AVASSET OK"
            try Task.checkCancellation()
            await diagnostics?(report)
            completed = true
            return .init(fileURL: output, inspection: inspection, byteCount: bytes,
                         httpStatus: file.statusCode, candidate: candidate, refreshed: false)
        } catch {
            if let failure = error as? MotionInspectionFailure {
                report.status = failure.status; report.assetError = failure.detail
                report.videoTracks = failure.videoTracks; report.audioTracks = failure.audioTracks; report.duration = failure.duration
            } else if report.status == "MOTION DOWNLOADING" {
                report.status = Self.status(for: error)
                report.assetError = "not reached; " + MotionErrorDetail.describe(error)
            }
            await diagnostics?(report)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if error is NetworkError { throw error }
            throw MediaError.mediaValidation(report.status)
        }
    }

    public static func status(for error: Error) -> String {
        if let failure = error as? MotionInspectionFailure { return failure.status }
        if let network = error as? NetworkError, case let .httpStatus(code, _) = network { return "MOTION HTTP \(code)" }
        if error is CancellationError || (error as? MediaError) == .cancelled { return "MOTION CANCELLED" }
        let reasons: [String]
        if let media = error as? MediaError, case let .candidateExhausted(values) = media { reasons = values }
        else { reasons = [error.localizedDescription] }
        if reasons.contains(where: { $0.contains("MOTION NO VIDEO TRACK") }) { return "MOTION NO VIDEO TRACK" }
        if reasons.contains(where: { $0.contains("MOTION AVASSET FAILED") }) { return "MOTION AVASSET FAILED" }
        for status in ["MOTION HTML RESPONSE", "MOTION NOT VIDEO", "MOTION INVALID CONTAINER", "MOTION INCOMPLETE FILE"] {
            if reasons.contains(where: { $0.contains(status) }) { return status }
        }
        if let first = reasons.first, first.hasPrefix("HTTP "), reasons.allSatisfy({ $0 == first }) {
            return "MOTION " + first
        }
        return "MOTION DOWNLOAD FAILED"
    }
}

public enum MotionRefreshMatching {
    static func hasSaveableMotion(_ result: MediaResult) -> Bool {
        result.images.contains {
            !VideoCandidatePolicy.saveable($0.motion?.candidates ?? [], platform: result.platform).isEmpty
        }
    }

    static func merge(_ refreshed: MediaResult, into original: MediaResult) -> MediaResult {
        var updated = original
        for index in original.images.indices where VideoCandidatePolicy.saveable(
            original.images[index].motion?.candidates ?? [], platform: original.platform
        ).isEmpty {
            let found = candidates(for: original.images[index], original: original, refreshed: refreshed)
            guard !VideoCandidatePolicy.saveable(found, platform: original.platform).isEmpty else { continue }
            updated.images[index].motion = .init(candidates: found, matchingEvidence: "refreshed_work_and_image_identity")
        }
        return updated
    }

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
