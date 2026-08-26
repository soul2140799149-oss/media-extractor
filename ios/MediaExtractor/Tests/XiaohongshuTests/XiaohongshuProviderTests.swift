import Foundation
import Testing
@testable import MediaExtractorKit

private func xhsRepositoryFixture(_ name: String) throws -> String {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return try String(contentsOf: root.appendingPathComponent("tests/fixtures/\(name)"), encoding: .utf8)
}

private func xhsFixtureResult(_ html: String, finalURL: URL = URL(string: "https://xhslink.com/a")!) throws -> MediaResult {
    let page = XiaohongshuHTMLParser().parse(html: html, pageURL: finalURL)
    let response = HTTPResponse(finalURL: finalURL, statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
    return try XiaohongshuMapper().map(page: page, sourceURL: finalURL, response: response)
}

private func xhsHTML(_ state: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: state)
    return "<script>window.__INITIAL_STATE__=\(String(data: data, encoding: .utf8)!)</script>"
}

@Test func parsesSharedPythonFixtureWithFullImageList() throws {
    let result = try xhsFixtureResult(xhsRepositoryFixture("xiaohongshu.html"))
    #expect(result.title == "本地夹具\n不访问真实平台")
    #expect(result.images.count == 2)
    #expect(result.images.map { $0.candidates.first?.url.absoluteString } == [
        "https://sns-webpic-qc.xhscdn.com/one.webp",
        "https://sns-webpic-qc.xhscdn.com/two.webp",
    ])
}

@Test(arguments: [
    "https://www.xiaohongshu.com/explore/abc",
    "https://www.xiaohongshu.com/discovery/item/abc",
    "https://www.xiaohongshu.com/note/abc",
    "https://www.xiaohongshu.com/user/profile/user-id/abc",
    "https://www.rednote.com/explore/abc",
])
func extractsSupportedNoteIDPaths(value: String) {
    #expect(XiaohongshuHTMLParser.noteID(from: URL(string: value)!) == "abc")
}

@Test func keepsAllImageFieldsAndLiveVideoCandidates() throws {
    let note: [String: Any] = [
        "noteId": "wanted",
        "imageList": [[
            "infoList": [
                ["imageScene": "WB_DFT", "url": "//sns-webpic-qc.xhscdn.com/notes_pre_post/dft!webp"],
                ["imageScene": "WB_PRV", "url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/prv!webp"],
            ],
            "urlDefault": "http://sns-webpic-qc.xhscdn.com/notes_pre_post/default!webp",
            "urlPre": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/pre!webp",
            "url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/plain!webp",
            "stream": ["h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/live.mp4"]]],
        ]],
    ]
    let result = try xhsFixtureResult(try xhsHTML(["note": note]), finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!)
    let fields = result.images[0].candidates.map(\.sourceField)
    #expect(fields.first == "infoList.WB_DFT")
    #expect(Set(fields).isSuperset(of: ["infoList.WB_PRV", "urlDefault", "urlPre", "url", "token.sns-img-bd", "token.ci-jpeg"]))
    #expect(result.images[0].livePhotoVideoCandidates.count == 1)
    #expect(result.livePhotos.count == 1)
}

@Test func exactNoteMapMismatchIsRejected() throws {
    let state: [String: Any] = ["note": ["noteDetailMap": [
        "other": ["note": ["noteId": "other", "imageList": [["url": "https://sns-webpic-qc.xhscdn.com/a"]]]],
    ]]]
    let page = XiaohongshuHTMLParser().parse(html: try xhsHTML(state), pageURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!)
    let response = HTTPResponse(finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!, statusCode: 200, headers: [:], body: Data())
    #expect(throws: MediaError.self) {
        try XiaohongshuMapper().map(page: page, sourceURL: response.finalURL, response: response)
    }
}

@Test func rootVideoWinsOverGalleryAndOriginLeadsDownload() throws {
    let note: [String: Any] = [
        "noteId": "wanted",
        "imageList": [["urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/cover!webp"]],
        "video": ["media": ["stream": [
            "origin": [["masterUrl": "https://sns-video-bd.xhscdn.com/origin", "width": 1080, "height": 1920]],
            "h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/h264", "backupUrls": ["https://sns-video-qc.xhscdn.com/h264-backup"], "width": 1080, "height": 1920]],
        ]]],
    ]
    let result = try xhsFixtureResult(try xhsHTML(["note": ["noteDetailMap": ["wanted": ["note": note]]]]), finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!)
    #expect(result.images.isEmpty)
    #expect(result.videos[0].variants.first?.codec == "h264")
    #expect(result.videos[0].downloadVariants.first?.codec == "origin")
    #expect(result.videos[0].posterCandidates.first?.sourceField == "imageList[0].urlDefault")
}

@Test func undefinedInsideStringIsPreserved() throws {
    let html = #"<script>window.__INITIAL_STATE__={"note":{"noteId":"x","title":"undefined word","imageList":[{"url":"https://sns-webpic-qc.xhscdn.com/a"}],"extra":undefined}}</script>"#
    let result = try xhsFixtureResult(html, finalURL: URL(string: "https://www.xiaohongshu.com/explore/x")!)
    #expect(result.title == "undefined word")
}
