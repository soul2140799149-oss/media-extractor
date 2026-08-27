import Foundation
import Testing
@testable import MediaExtractorKit

private actor AttemptRecorder {
    var URLs: [URL] = []
    func append(_ url: URL) { URLs.append(url) }
}

private actor DownloadSequenceTransport: HTTPTransport {
    private var statuses: [Int]
    private(set) var URLs: [URL] = []

    init(statuses: [Int]) { self.statuses = statuses }

    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        throw NetworkError.invalidResponse
    }

    func download(
        for request: URLRequest,
        maximumBytes: Int,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (URL, HTTPURLResponse) {
        URLs.append(request.url!)
        let status = statuses.removeFirst()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([0, 0, 0, 24] + Array("ftypisom".utf8) + [0, 0, 0, 0]).write(to: file)
        return (
            file,
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/octet-stream"]
            )!
        )
    }
}

private actor RefreshCounter {
    private(set) var count = 0
    func next(_ variants: [VideoVariant]) -> [VideoVariant] {
        count += 1
        return variants
    }
}

@Test func fallsBackFrom403ToNextCandidateInOrder() async throws {
    let candidates = [
        ImageCandidate(id: "first", url: URL(string: "https://p3.douyinpic.com/first?token=secret")!, priority: 10, sourceField: "first"),
        ImageCandidate(id: "second", url: URL(string: "https://p3.douyinpic.com/second")!, priority: 20, sourceField: "second"),
    ]
    let recorder = AttemptRecorder()
    let result = try await MediaCandidateResolver().resolve(candidates) { candidate, _ in
        await recorder.append(candidate.url)
        if candidate.id == "first" { throw NetworkError.httpStatus(403, "text/html") }
        return "ok"
    }
    #expect(result.value == "ok")
    #expect(result.candidate.id == "second")
    #expect(result.failures.count == 1)
    #expect(result.failures[0].safeURL == "https://p3.douyinpic.com/first")
    #expect(await recorder.URLs == candidates.map(\.url))
}

@Test func duplicateCandidateURLIsAttemptedOnlyOnce() async {
    let url = URL(string: "https://sns-img-bd.xhscdn.com/same")!
    let candidates = [
        ImageCandidate(id: "a", url: url, priority: 10, sourceField: "a"),
        ImageCandidate(id: "b", url: url, priority: 20, sourceField: "b"),
    ]
    let recorder = AttemptRecorder()
    await #expect(throws: MediaError.self) {
        _ = try await MediaCandidateResolver().resolve(candidates) { candidate, _ in
            await recorder.append(candidate.url)
            throw MediaError.mediaValidation("invalid")
        } as CandidateResolution<String, ImageCandidate>
    }
    #expect(await recorder.URLs.count == 1)
}

@Test func refreshesMetadataOnlyAfterDirectCandidatesAreExhausted() async throws {
    let stale = VideoVariant(
        id: "stale",
        url: URL(string: "https://v3.douyinvod.com/stale?token=old")!,
        sourceField: "video.play_addr",
        watermarkRisk: .cleanPreferred,
        sourceTrust: .originalProbable,
        sourceStrategy: "direct_cdn"
    )
    let fresh = VideoVariant(
        id: "fresh",
        url: URL(string: "https://v6.douyinvod.com/fresh?token=new")!,
        sourceField: "video.play_addr_h264",
        watermarkRisk: .cleanPreferred,
        sourceTrust: .originalStrong,
        sourceStrategy: "direct_cdn"
    )
    let transport = DownloadSequenceTransport(statuses: [403, 200])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0))
    let refresh = RefreshCounter()
    let result = try await VideoDownloader(client: client).download(
        variants: [stale],
        platform: .douyin,
        refreshMetadata: { await refresh.next([stale, fresh]) }
    )
    defer { try? FileManager.default.removeItem(at: result.value.fileURL) }
    #expect(result.candidate.id == "fresh")
    #expect(result.metadataRefreshed)
    #expect(result.candidate.metadataRevision == 1)
    #expect(await refresh.count == 1)
    #expect(await transport.URLs == [stale.url, fresh.url])
}

@Test func resolvedImageCacheKeepsPreviewAndSaveOnSameCandidateAndInvalidatesVersion() async {
    let candidate = ImageCandidate(
        id: "chosen",
        url: URL(string: "https://sns-img-bd.xhscdn.com/notes_pre_post/item")!,
        sourceField: "token.sns-img-bd"
    )
    let image = DownloadedImage(
        data: Data([1, 2, 3]),
        contentType: "image/jpeg",
        sourceURL: candidate.url,
        candidate: candidate
    )
    let cache = ImageResolutionCache()
    let version2 = ImageAsset(id: "asset", index: 0, candidates: [candidate], candidateVersion: "2")
    await cache.insert(image, for: version2)
    #expect(await cache.value(for: version2)?.candidate.id == "chosen")
    let version3 = ImageAsset(id: "asset", index: 0, candidates: [candidate], candidateVersion: "3")
    #expect(await cache.value(for: version3)?.candidate.id == nil)
}

@Test func staleCleanCandidateRefreshesToCleanWithoutRequestingWatermarkedFallback() async throws {
    let staleClean = VideoVariant(
        id: "clean-a", url: URL(string: "https://v3.douyinvod.com/clean-a")!,
        sourceField: "video.bit_rate[0].play_addr", watermarkRisk: .cleanPreferred, sourceTrust: .originalStrong
    )
    let watermarked = VideoVariant(
        id: "watermarked-b", url: URL(string: "https://v6.douyinvod.com/mps/logo/b")!,
        sourceField: "video.download_addr", watermarkRisk: .watermarkedKnown, sourceTrust: .watermarkedKnown
    )
    let freshClean = VideoVariant(
        id: "clean-c", url: URL(string: "https://v9.douyinvod.com/clean-c")!,
        sourceField: "video.bit_rate[0].play_addr", watermarkRisk: .cleanPreferred, sourceTrust: .originalStrong
    )
    let transport = DownloadSequenceTransport(statuses: [403, 200])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0))
    let result = try await VideoDownloader(client: client).download(
        variants: [staleClean, watermarked],
        platform: .douyin,
        refreshMetadata: { [watermarked, freshClean] }
    )
    defer { try? FileManager.default.removeItem(at: result.value.fileURL) }
    #expect(result.candidate.id == "clean-c")
    #expect(result.metadataRefreshed)
    #expect(await transport.URLs == [staleClean.url, freshClean.url])
}

@Test func onlyWatermarkedCandidateFailsBeforeNetworkRequest() async {
    let watermarked = VideoVariant(
        id: "watermarked", url: URL(string: "https://v6.douyinvod.com/mps/logo/b")!,
        sourceField: "video.download_addr", watermarkRisk: .watermarkedKnown, sourceTrust: .watermarkedKnown
    )
    let transport = DownloadSequenceTransport(statuses: [])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0))
    await #expect(throws: MediaError.noCleanVideo) {
        _ = try await VideoDownloader(client: client).download(variants: [watermarked], platform: .douyin)
    }
    #expect(await transport.URLs.isEmpty)
}

@Test func previewAndSavePolicyKeepsSelectedCleanSourceAndDropsKnownWatermarked() {
    let selected = VideoVariant(
        id: "selected", url: URL(string: "https://v3.douyinvod.com/selected")!,
        sourceField: "video.bit_rate[0].play_addr", watermarkRisk: .cleanPreferred, sourceTrust: .originalStrong
    )
    let watermarked = VideoVariant(
        id: "watermarked", url: URL(string: "https://v6.douyinvod.com/mps/logo/b")!,
        sourceField: "video.download_addr", watermarkRisk: .watermarkedKnown, sourceTrust: .watermarkedKnown
    )
    let candidates = VideoCandidatePolicy.preferredForSave(
        selectedPreview: selected,
        candidates: [watermarked, selected],
        platform: .douyin
    )
    #expect(candidates.map(\.id) == ["selected"])
}

@Test func strictDouyinSavePolicyDropsUnmarkedDownloadAddr() {
    let candidate = VideoVariant(
        id: "download", url: URL(string: "https://v3.douyinvod.com/download?token=opaque")!,
        sourceField: "video.download_addr", watermarkRisk: .unknown,
        provenance: .douyinDownloadAddr
    )
    #expect(VideoCandidatePolicy.saveable([candidate], platform: .douyin).isEmpty)
    #expect(VideoCandidatePolicy.previewable([candidate], platform: .douyin).map(\.id) == ["download"])
}

@Test func strictXHSImagePolicyKeepsOriginalAndGeneratedOnly() {
    let generated = ImageCandidate(
        id: "generated", url: URL(string: "https://sns-img-bd.xhscdn.com/notes_pre_post/a")!,
        sourceField: "token.sns-img-bd", isOriginal: true,
        sourceTrust: .originalStrong,
        provenance: .xhsGeneratedSNS
    )
    let display = ImageCandidate(
        id: "display", url: URL(string: "https://sns-webpic-qc.xhscdn.com/notes_pre_post/a!preview")!,
        sourceField: "urlDefault", provenance: .xhsURLDefault
    )
    #expect(ImageCandidatePolicy.saveable([generated, display], platform: .xiaohongshu).map(\.id) == ["generated"])
    #expect(ImageCandidatePolicy.previewable([generated, display], platform: .xiaohongshu).map(\.id) == ["generated", "display"])
}

@Test func XHSVideoMaster403FallsBackToBackupMirror() async throws {
    let master = VideoVariant(
        id: "master", url: URL(string: "https://sns-video-bd.xhscdn.com/master.mp4")!,
        sourceField: "video.media.stream.origin.masterUrl", watermarkRisk: .cleanPreferred, sourceTrust: .originalStrong,
        provenance: .xhsStreamOrigin, mirrorGroupID: "origin-0", mirrorIndex: 0
    )
    let backup = VideoVariant(
        id: "backup", url: URL(string: "https://sns-video-hw.xhscdn.com/backup.mp4")!,
        sourceField: "video.media.stream.origin.backupUrls", watermarkRisk: .cleanPreferred, sourceTrust: .originalStrong,
        provenance: .xhsStreamOrigin, mirrorGroupID: "origin-0", mirrorIndex: 1
    )
    let transport = DownloadSequenceTransport(statuses: [403, 200])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0))
    let result = try await VideoDownloader(client: client).download(
        variants: [master, backup], platform: .xiaohongshu
    )
    defer { try? FileManager.default.removeItem(at: result.value.fileURL) }
    #expect(result.candidate.id == "backup")
    #expect(await transport.URLs == [master.url, backup.url])
}
