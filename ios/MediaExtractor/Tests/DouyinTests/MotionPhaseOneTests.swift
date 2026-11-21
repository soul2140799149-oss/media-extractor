import Foundation
import Testing
import JavaScriptCore
@testable import MediaExtractorKit

private let noteURL = URL(string: "https://www.douyin.com/note/123")!

@Test("motion address order, lowbr and URI are image-local; download stays debug-only")
func motionAddressOrder() throws {
    var video: [String: Any] = [:]
    for key in ["play_addr_h264", "play_addr", "play_addr_lowbr", "download_addr"] {
        video[key] = ["url_list": ["https://v3.douyinvod.com/\(key).mp4"]]
    }
    let resource = try #require(ImageMotionExtractor.douyin(["video": video], referer: noteURL))
    #expect(resource.candidates.map { $0.url.lastPathComponent } == ["play_addr_h264.mp4", "play_addr.mp4", "play_addr_lowbr.mp4", "download_addr.mp4"])
    #expect(VideoCandidatePolicy.saveable(resource.candidates, platform: .douyin).count == 3)
    let uri = try #require(ImageMotionExtractor.douyin(["video": ["play_addr": ["uri": "video+id"]]], referer: noteURL))
    let query = URLComponents(url: uri.candidates[0].url, resolvingAgainstBaseURL: false)?.queryItems
    #expect(query?.first { $0.name == "video_id" }?.value == "video+id")
    #expect(uri.candidates[0].url.host == "www.iesdouyin.com")
    #expect(try URLSafetyPolicy().validate(uri.candidates[0].url, purpose: .download, platform: .douyin) == uri.candidates[0].url)
    #expect(!ImageMotionExtractor.suspectsDouyinLive(["video": [:]]))
}

@Test("Live detection remains separate from motion resolution across image-local address fields")
func liveHintWithoutMotionAndTopLevelFields() throws {
    for key in ["live_photo_type", "clip_type", "image_type", "is_live_photo", "video_id"] {
        #expect(ImageMotionExtractor.suspectsDouyinLive([key: key == "is_live_photo" ? true : 1]))
    }
    let hinted = ImageAsset(id: "hint", index: 0, livePhotoHint: true)
    #expect(hinted.isLiveCandidate)
    #expect(hinted.motionURL == nil)
    for key in ["video_play_addr", "video_download_addr", "play_addr", "play_addr_h264", "download_addr"] {
        let resource = try #require(ImageMotionExtractor.douyin([key: ["url_list": ["https://v3.douyinvod.com/local.mp4"]]], referer: noteURL))
        #expect(resource.candidates.first?.sourceField == "image.\(key)")
    }
    #expect(ImageMotionExtractor.douyin(["uri": "static-image-resource"], referer: noteURL) == nil)
    #expect(!ImageMotionExtractor.suspectsDouyinLive(["uri": "tos-cn-i-0813c000-ce/static-image-resource"]))
    #expect(ImageMotionExtractor.douyin(["is_live_photo": true, "uri": "motion-resource"], referer: noteURL) != nil)
}

@Test("XHS requires livePhoto true and uses only h264 item fields with isolated headers")
func xhsMotionStrictFields() throws {
    let fields: [String: Any] = ["masterUrl": "https://sns-video-bd.xhscdn.com/a.mp4", "backupUrls": ["https://sns-video-bd.xhscdn.com/b.mp4"], "backupUrl": "https://sns-video-bd.xhscdn.com/c.mp4", "url": "https://sns-video-bd.xhscdn.com/d.mp4"]
    let stream: [String: Any] = ["h264": [fields]]
    for flag in [false, true] {
        let resource = ImageMotionExtractor.xiaohongshu(["livePhoto": flag, "stream": stream], referer: noteURL)
        #expect((resource != nil) == flag)
        if let resource {
            #expect(resource.candidates.map { $0.url.lastPathComponent } == ["a.mp4", "b.mp4", "c.mp4", "d.mp4"])
            #expect(resource.candidates.allSatisfy { $0.headers["Referer"] == "https://www.xiaohongshu.com/" })
            #expect(resource.candidates.allSatisfy { $0.headers["User-Agent"] == HTTPClient.mobileSafariUserAgent })
        }
    }
    #expect(ImageMotionExtractor.xiaohongshu(["stream": stream], referer: noteURL) == nil)
    #expect(ImageMotionExtractor.xiaohongshu(["livePhoto": true, "live_photo_url": "https://sns-video-bd.xhscdn.com/guessed.mp4"], referer: noteURL) == nil)
}

private actor PhasePageTransport: HTTPTransport {
    let data: Data
    private(set) var calls = 0
    init(live: Bool) throws {
        let image: [String: Any] = ["resource_id": "a", "origin_image": ["url_list": ["https://p3.douyinpic.com/a.jpg"]], "live_photo_type": live ? 1 : 0]
        let state = try JSONSerialization.data(withJSONObject: ["aweme_detail": ["aweme_id": "123", "images": [image]]])
        let encoded = String(decoding: state, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        data = Data("<script id=\"RENDER_DATA\">\(encoded)</script>".utf8)
    }
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        calls += 1
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!)
    }
    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) { throw NetworkError.invalidResponse }
}

private actor PhaseWebFallback: DouyinMotionFallback {
    private(set) var calls = 0
    func fetch(workID: String, result: MediaResult) async throws -> DouyinMotionSnapshot {
        calls += 1
        return .init(workID: workID, source: "rsc", slides: [.init(sourceIndex: 0, imageURLs: [], resourceID: "a", videoJSON: #"{"playAddr":{"urlList":["https://v3.douyinvod.com/a.mp4"]}}"#)])
    }
}

@Test("stills return before WebKit; explicit enrichment also handles missing Live flags")
func phaseWebFallbackGating() async throws {
    for live in [false, true] {
        let transport = try PhasePageTransport(live: live)
        let web = PhaseWebFallback()
        let provider = DouyinProvider(client: HTTPClient(transport: transport), motionFallback: web)
        let result = try await provider.parse(sourceText: "fixture", sourceURL: noteURL)
        #expect(await web.calls == 0)
        #expect(result.images.count == 1)
        #expect(result.images[0].motionURL == nil)
        #expect(await transport.calls == 1) // slidesinfo is disabled by default
        let snapshot = try #require(await provider.motionSnapshot(for: result))
        #expect(await web.calls == 1)
        #expect(DouyinMotionEnrichment.merge(snapshot, into: result).images[0].motionURL != nil)
    }
}

@Test("TEST-DY-LIVE-005 real RSC script decoding survives escaped braces, chunks, foreign detail and static gaps")
func rscJSONAndPairing() throws {
    let images: [[String: Any]] = (0..<3).map { i in
        ["urlList": ["https://p3.douyinpic.com/\(i).jpg"], "video": i == 1 ? [:] : ["playAddr": ["src": "https://v3.douyinvod.com/\(i).mp4"]]]
    }
    let payload = try JSONSerialization.data(withJSONObject: ["foreign": ["awemeId": "999", "images": []], "detail": ["awemeId": "123", "desc": "escaped } [ \" text", "images": images]])
    let chunk = "a:" + String(decoding: payload, as: UTF8.self) + "\n"
    let middle = chunk.index(chunk.startIndex, offsetBy: chunk.count / 2)
    func push(_ part: String) throws -> String {
        let frame = try JSONSerialization.data(withJSONObject: [1, part])
        return "self.__pace_f.push(" + String(decoding: frame, as: UTF8.self) + ");"
    }
    let scripts = try [push(String(chunk[..<middle])), push(String(chunk[middle...]))]
    let encodedScripts = String(decoding: try JSONSerialization.data(withJSONObject: scripts), as: UTF8.self)
    let context = try #require(JSContext())
    context.evaluateScript("var location={pathname:'/note/123'}; var document={querySelectorAll: k => k==='script' ? \(encodedScripts).map(textContent=>({textContent})) : []};")
    let text = try #require(context.evaluateScript(DouyinMotionPageScript.source(workID: "123"))?.toString())
    #expect(context.exception == nil)
    let snapshot = try JSONDecoder().decode(DouyinMotionSnapshot.self, from: Data(text.utf8))
    #expect(snapshot.diagnostics?["scriptCount"] == "2")
    #expect(snapshot.diagnostics?["targetAwemeFound"] == "true")
    #expect(snapshot.diagnostics?["rscImagesWithVideo"] == "2")
    #expect(snapshot.detailJSON != nil)
    #expect(snapshot.slides.map(\.sourceIndex) == [0, 1, 2])
    let stills = DouyinMapper().imageAssets(from: ["images": images.map { ["urlList": $0["urlList"]!] }], referer: noteURL)
    let original = MediaResult(platform: .douyin, sourceURL: noteURL, resolvedURL: noteURL, contentType: .image, title: "fixture", images: stills, metadata: ["contentID": "123"])
    let merged = DouyinMotionEnrichment.merge(snapshot, into: original)
    #expect(merged.images.map { $0.motionURL?.lastPathComponent } == ["0.mp4", nil, "2.mp4"])
    var wrong = snapshot; wrong.slides[0].imageURLs = [URL(string: "https://p3.douyinpic.com/wrong.jpg")!]
    #expect(DouyinMotionEnrichment.merge(wrong, into: original).images[0].motion == nil)
}

@Test("RSC target-missing diagnostics retain decoded structure for sanitized export")
func missingRSCStillExportsEvidence() throws {
    let payload = #"a:{"awemeId":"999","images":[{"uri":"sample","video":{}}]}"# + "\n"
    let frame = try JSONSerialization.data(withJSONObject: [1, payload])
    let script = "self.__pace_f.push(" + String(decoding: frame, as: UTF8.self) + ");"
    let scripts = String(decoding: try JSONSerialization.data(withJSONObject: [script]), as: UTF8.self)
    let context = try #require(JSContext())
    context.evaluateScript("var location={pathname:'/note/123'}; var document={querySelectorAll: k => k==='script' ? \(scripts).map(textContent=>({textContent})) : []};")
    let text = try #require(context.evaluateScript(DouyinMotionPageScript.source(workID: "123"))?.toString())
    #expect(context.exception == nil)
    let snapshot = try JSONDecoder().decode(DouyinMotionSnapshot.self, from: Data(text.utf8))
    #expect(snapshot.diagnostics?["rscStatus"] == "RSC TARGET NOT FOUND")
    #expect(snapshot.detailJSON?.contains("decodedPayloads") == true)
    #expect(snapshot.detailJSON?.contains("sample") == true)
    #expect(snapshot.slides.isEmpty)
}
