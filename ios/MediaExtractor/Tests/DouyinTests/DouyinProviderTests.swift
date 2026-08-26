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

@Test func extractsWorkIDsFromPathAndQuery() {
    #expect(DouyinHTMLParser.workID(from: URL(string: "https://www.douyin.com/note/123")!) == "123")
    #expect(DouyinHTMLParser.workID(from: URL(string: "https://www.douyin.com/?modal_id=456")!) == "456")
}
