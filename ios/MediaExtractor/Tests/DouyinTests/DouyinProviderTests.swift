import Foundation
import Testing
@testable import MediaExtractorKit

private func repositoryFixture(_ name: String) throws -> String {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return try String(contentsOf: root.appendingPathComponent("tests/fixtures/\(name)"), encoding: .utf8)
}

private func douyinFixtureResult(_ html: String, finalURL: URL = URL(string: "https://v.douyin.com/abc/")!) throws -> MediaResult {
    let page = DouyinHTMLParser().parse(html: html, pageURL: finalURL)
    let response = HTTPResponse(finalURL: finalURL, statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
    return try DouyinMapper().map(page: page, sourceURL: finalURL, response: response)
}

private actor DouyinPageTransport: HTTPTransport {
    private var bodies: [Data]
    private(set) var requests: [URLRequest] = []

    init(bodies: [Data]) { self.bodies = bodies }

    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let body = bodies.removeFirst()
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"])!)
    }

    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) {
        throw NetworkError.invalidResponse
    }
}

@Test func parsesSharedPythonFixtureWithGalleryOrderParity() throws {
    let result = try douyinFixtureResult(repositoryFixture("douyin.html"))
    #expect(result.title == "测试图文")
    #expect(result.images.count == 3)
    #expect(result.images.map { $0.candidates.first?.url.absoluteString } == [
        "https://p3.douyinpic.com/a.jpg",
        "https://p3.douyinpic.com/a.jpg",
        "https://p3.douyinpic.com/b.jpg",
    ])
}

@Test func keepsCandidatePriorityAndLivePhotoVideoSeparate() throws {
    let state: [String: Any] = ["aweme_detail": [
        "aweme_id": "123",
        "desc": "live",
        "images": [[
            "owner_watermark_image": ["url_list": ["https://p3.douyinpic.com/watermarked"]],
            "display_image": ["url_list": ["https://p3.douyinpic.com/display"]],
            "origin_image": ["url_list": ["https://p3.douyinpic.com/origin"]],
            "watermark_free_download_url_list": ["https://p3.douyinpic.com/free"],
            "video": ["play_addr": ["url_list": ["https://v3.douyinvod.com/live.mp4"]]],
        ]],
    ]]
    let data = try JSONSerialization.data(withJSONObject: state)
    let encoded = String(data: data, encoding: .utf8)!.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    let result = try douyinFixtureResult("<script id=\"RENDER_DATA\">\(encoded)</script>", finalURL: URL(string: "https://www.douyin.com/note/123")!)
    #expect(result.images[0].candidates.map(\.sourceField) == [
        "watermark_free_download_url_list", "origin_image", "display_image", "owner_watermark_image",
    ])
    #expect(result.images[0].livePhotoVideoCandidates.count == 1)
    #expect(result.livePhotos.count == 1)
    #expect(result.videos.isEmpty)
}

@Test func h264VideoVariantPrecedesByteVCMirror() {
    let video: [String: Any] = ["video": [
        "bit_rate": [[
            "bit_rate": 2000,
            "is_bytevc1": true,
            "play_addr": ["url_list": ["https://v3.douyinvod.com/bytevc"]],
            "play_addr_h264": ["url_list": ["https://v6.douyinvod.com/h264"]],
        ]],
    ]]
    let asset = DouyinMapper().videoAsset(from: video, referer: URL(string: "https://www.douyin.com/video/1")!)
    #expect(asset?.variants.first?.codec == "h264")
    #expect(Set(asset?.variants.compactMap(\.codec) ?? []) == Set(["h264", "bytevc1"]))
}

@Test func keepsEveryMirrorAndPrioritizesDirectCDNBeforePlaybackEndpoint() {
    let video: [String: Any] = ["video": [
        "play_addr": ["url_list": [
            "https://www.douyin.com/aweme/v1/play/?video_id=abc&watermark=0",
            "https://v3.douyinvod.com/direct-without-suffix?token=a",
            "https://v6.douyinvod.com/direct-backup?token=b",
        ]],
        "play_addr_h265": ["url_list": ["https://v9.douyinvod.com/h265-direct"]],
        "play_addr_256": ["url_list": ["https://v11.douyinvod.com/h256-direct"]],
    ]]
    let asset = DouyinMapper().videoAsset(from: video, referer: URL(string: "https://www.douyin.com/video/1")!)
    #expect(asset?.downloadVariants.count == 5)
    #expect(asset?.downloadVariants.first?.sourceStrategy != "signed_play_endpoint")
    #expect(asset?.downloadVariants.dropLast().allSatisfy { PlatformRouter.normalizedHost($0.url).hasSuffix("douyinvod.com") } == true)
    #expect(asset?.downloadVariants.last?.sourceStrategy == "signed_play_endpoint")
    #expect(asset?.downloadVariants.contains(where: { $0.url.query == "token=a" }) == true)
}

@Test func classifiesCleanUnknownAndKnownWatermarkedVideoSources() {
    let video: [String: Any] = ["video": [
        "bit_rate": [["play_addr": ["url_list": ["https://v3.douyinvod.com/bitrate-clean"]]]],
        "play_addr_h264": ["url_list": ["https://v6.douyinvod.com/root-clean"]],
        "preview_addr": ["url_list": ["https://www.douyin.com/opaque-preview"]],
        "download_addr": ["url_list": ["https://v9.douyinvod.com/mps/logo/watermarked"]],
        "download_suffix_logo_addr": ["url_list": ["https://v11.douyinvod.com/logo?logo_name=fake"]],
    ]]
    let asset = DouyinMapper().videoAsset(from: video, referer: URL(string: "https://www.douyin.com/video/1")!)
    #expect(asset?.variants.contains { $0.watermarkRisk == .cleanPreferred } == true)
    #expect(asset?.variants.contains { $0.watermarkRisk == .unknown } == true)
    #expect(asset?.variants.contains { $0.watermarkRisk == .watermarkedKnown } == false)
    #expect(asset?.diagnosticVariants.filter { $0.watermarkRisk == .watermarkedKnown }.count == 2)
    #expect(asset?.diagnosticVariants.first { $0.sourceField.contains("download_addr") }?.classifierReason.contains("url_mps_logo") == true)
}

@Test func playAddrWithoutWatermarkZeroRemainsCleanPreferred() {
    let video: [String: Any] = ["video": [
        "bit_rate": [["play_addr": ["url_list": ["https://v3.douyinvod.com/signed/no-extension?token=opaque"]]]],
        "play_addr_h264": ["url_list": ["https://v6.douyinvod.com/root/signed?token=opaque"]],
    ]]
    let asset = DouyinMapper().videoAsset(from: video, referer: URL(string: "https://www.douyin.com/video/1")!)
    #expect(asset?.variants.count == 2)
    #expect(asset?.variants.allSatisfy { $0.watermarkRisk == .cleanPreferred } == true)
    #expect(asset?.variants.allSatisfy { $0.url.query?.contains("watermark=0") != true } == true)
    #expect(asset?.variants.first?.provenance == .douyinBitRatePlayAddr)
}

@Test func rootPlayAddrIsPreviewableAndSaveableWithoutWatermarkZero() throws {
    let item: [String: Any] = [
        "video": ["play_addr": ["url_list": ["https://v3.douyinvod.com/signed/no-extension?token=opaque"]]],
    ]
    let asset = try #require(DouyinMapper().videoAsset(
        from: item,
        referer: URL(string: "https://www.douyin.com/video/1")!
    ))
    let root = try #require(asset.variants.first { $0.provenance == .douyinRootPlayAddr })
    #expect(root.watermarkRisk == .cleanPreferred)
    #expect(root.sourceTrust == .originalProbable)
    #expect(VideoCandidatePolicy.saveable([root], platform: .douyin).count == 1)
}

@Test func playWMCreatesDerivedPlayButBlocksOriginal() throws {
    let item: [String: Any] = [
        "video": ["play_addr": ["url_list": ["https://www.douyin.com/aweme/v1/playwm/?video_id=abc&token=opaque"]]],
    ]
    let asset = try #require(DouyinMapper().videoAsset(
        from: item,
        referer: URL(string: "https://www.douyin.com/video/1")!
    ))
    #expect(asset.variants.contains {
        $0.provenance == .douyinDerivedPlay && $0.url.pathComponents.contains("play")
    })
    #expect(asset.variants.contains { $0.url.path.contains("playwm") } == false)
    #expect(asset.diagnosticVariants.contains { $0.url.path.contains("playwm") && $0.watermarkRisk == .watermarkedKnown })
}

@Test func unmarkedDownloadAddrIsUnknownButStrictlyExcluded() {
    let video: [String: Any] = ["video": [
        "download_addr": ["url_list": ["https://v3.douyinvod.com/download/signed?token=opaque"]],
    ]]
    let asset = DouyinMapper().videoAsset(from: video, referer: URL(string: "https://www.douyin.com/video/1")!)
    #expect(asset?.diagnosticVariants.first?.watermarkRisk == .unknown)
    #expect(asset?.diagnosticVariants.first?.provenance == .douyinDownloadAddr)
    #expect(asset?.variants.count == 1)
    let saveable = VideoCandidatePolicy.saveable(asset?.downloadVariants ?? [], platform: .douyin)
    #expect(saveable.isEmpty)
}

@Test func onlyKnownWatermarkedSourceProducesNoSelectableVariant() {
    let video: [String: Any] = ["video": [
        "download_addr": ["url_list": ["https://v3.douyinvod.com/mps/logo/only"]],
    ]]
    let asset = DouyinMapper().videoAsset(from: video, referer: URL(string: "https://www.douyin.com/video/1")!)
    #expect(asset?.variants.isEmpty == true)
    #expect(asset?.diagnosticVariants.first?.watermarkRisk == .watermarkedKnown)
}

@Test func unknownWebCandidateRemainsUnknown() {
    let result = DouyinWatermarkClassifier.classify(
        field: "json_ld.video",
        url: URL(string: "https://www.douyin.com/opaque/video")!,
        local: nil,
        parent: [:]
    )
    #expect(result.risk == .unknown)
}

@Test(arguments: [
    "https://v3.douyinvod.com/video?watermark=1",
    "https://v3.douyinvod.com/video?logo_name=FAKE_LOGO",
])
func URLWatermarkMarkersAreAlwaysKnownWatermarked(value: String) {
    let result = DouyinWatermarkClassifier.classify(
        field: "json_ld.video", url: URL(string: value)!, local: nil, parent: [:]
    )
    #expect(result.risk == .watermarkedKnown)
}

@Test func retriesIncomplete200PageOnceWithoutCache() async throws {
    let state: [String: Any] = ["aweme_detail": [
        "aweme_id": "123",
        "desc": "second request works",
        "images": [["origin_image": ["url_list": ["https://p3.douyinpic.com/origin"]]]],
    ]]
    let data = try JSONSerialization.data(withJSONObject: state)
    let encoded = String(data: data, encoding: .utf8)!.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    let transport = DouyinPageTransport(bodies: [
        Data("<html>no state yet</html>".utf8),
        Data("<script id=\"RENDER_DATA\">\(encoded)</script>".utf8),
    ])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0))
    let result = try await DouyinProvider(client: client).parse(
        sourceText: "https://www.douyin.com/note/123",
        sourceURL: URL(string: "https://www.douyin.com/note/123")!
    )
    #expect(result.images.count == 1)
    let requests = await transport.requests
    #expect(requests.count == 2)
    #expect(requests[1].value(forHTTPHeaderField: "Cache-Control") == "no-cache")
    #expect(result.debug.attempts.count == 2)
}

@Test func extractsWorkIDsFromPathAndQuery() {
    #expect(DouyinHTMLParser.workID(from: URL(string: "https://www.douyin.com/note/123")!) == "123")
    #expect(DouyinHTMLParser.workID(from: URL(string: "https://www.douyin.com/?modal_id=456")!) == "456")
}
