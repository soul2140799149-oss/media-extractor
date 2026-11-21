import Foundation
import JavaScriptCore
import Testing
@testable import MediaExtractorKit

private func devicePageSnapshot(setup: String) throws -> DouyinMotionSnapshot {
    let context = try #require(JSContext())
    context.evaluateScript("var location={pathname:'/note/123'}; var window={}; " + setup)
    let text = try #require(context.evaluateScript(DouyinMotionPageScript.source(workID: "123"))?.toString())
    #expect(context.exception == nil)
    return try JSONDecoder().decode(DouyinMotionSnapshot.self, from: Data(text.utf8))
}

@Test("device two-script gate has no RSC or motion and is diagnosed as a gate, not a static success")
func deviceTwoScriptGate() throws {
    let snapshot = try devicePageSnapshot(setup: #"var document={readyState:'complete',body:{innerText:''},querySelectorAll:k=>k==='script'?[{textContent:'window._$jsvmprt=function(){}'},{textContent:'document.cookie'}]:[]};"#)
    #expect(snapshot.diagnostics?["scriptCount"] == "2")
    #expect(snapshot.diagnostics?["paceFScriptCount"] == "0")
    #expect(snapshot.diagnostics?["pageKind"] == "JS_GATE")
    #expect(snapshot.diagnostics?["targetAwemeFound"] == "false")
    #expect(snapshot.slides.isEmpty)
    #expect(DouyinMotionEnrichment.terminalReason(for: snapshot) == nil)
    var restricted = snapshot
    restricted.diagnostics?["pageKind"] = "ACCESS_RESTRICTED"
    #expect(DouyinMotionEnrichment.terminalReason(for: restricted) == "ACCESS_RESTRICTED")
}

@Test("desktop playAddr src objects only count after the motion matches the correct still")
func delayedMotionMustMatchStill() throws {
    let snapshot = try devicePageSnapshot(setup: #"window.__INITIAL_STATE__={awemeId:'123',images:[{uri:'first-still',video:{playAddr:[{src:'https://v11-weba.douyinvod.com/first.mp4'}]}},{uri:'second-still',video:{playAddr:[{src:'https://v11-weba.douyinvod.com/second.mp4'}]}}]}; var document={querySelectorAll:k=>[]};"#)
    let url = URL(string: "https://www.douyin.com/note/123")!
    var partial = snapshot
    partial.slides[1].resourceID = "wrong-still"
    let gallery = MediaResult(platform: .douyin, sourceURL: url, resolvedURL: url, contentType: .image, title: "fixture",
        images: [.init(index: 0, resourceID: "first-still"), .init(index: 1, resourceID: "second-still")], metadata: ["contentID": "123"])
    let firstPoll = DouyinMotionEnrichment.merge(partial, into: gallery)
    #expect(DouyinMotionEnrichment.usableMotionCount(firstPoll) == 1)
    #expect(DouyinMotionEnrichment.shouldAttempt(firstPoll))
    #expect(firstPoll.images[1].motion == nil)
    let laterPoll = DouyinMotionEnrichment.merge(snapshot, into: gallery)
    #expect(DouyinMotionEnrichment.usableMotionCount(laterPoll) == gallery.images.count)
    #expect(laterPoll.images.map { $0.motionURL?.lastPathComponent } == ["first.mp4", "second.mp4"])
}

@Test("device static URI plus parent MP3 must never manufacture image-local Live motion")
func deviceStaticURIIsNotMotion() {
    let image: [String: Any] = ["uri": "tos-cn-i-0813c000-ce/still-resource", "width": 1440, "height": 1920,
        "url_list": ["https://p3.douyinpic.com/tos-cn-i-0813c000-ce/still-resource~tplv-dy-lqen-new:1440:1920:q80.webp"]]
    let item: [String: Any] = ["aweme_id": "123", "aweme_type": 2, "images": [image],
        "video": ["duration": 0, "play_addr": ["uri": "https://sf11-cdn-tos.douyinstatic.com/obj/ies-music/music.mp3"]]]
    let images = DouyinMapper().imageAssets(from: item, referer: URL(string: "https://www.douyin.com/note/123")!)
    #expect(images.count == 1)
    #expect(images[0].motionURL == nil)
    #expect(!images[0].isLiveCandidate)
}

@Test("already executed RSC frames are usable even when no push script remains in DOM")
func executedRSCFrames() throws {
    let payload = #"a:{"awemeId":"123","images":[{"uri":"still-resource","urlList":["https://p3.douyinpic.com/still.jpg"],"video":{"playAddr":{"urlList":["https://v3.douyinvod.com/motion.mp4"]}}}]}"# + "\n"
    let frames = String(decoding: try JSONSerialization.data(withJSONObject: [[1, payload]]), as: UTF8.self)
    let snapshot = try devicePageSnapshot(setup: "window.__pace_f=\(frames); var document={querySelectorAll:k=>[]};")
    #expect(snapshot.diagnostics?["runtimeFrameCount"] == "1")
    #expect(snapshot.diagnostics?["rscImagesWithVideo"] == "1")
    #expect(snapshot.slides[0].videoJSON.contains("motion.mp4"))
}

@Test("device RSC empty play arrays retain the image-local video URI fallback")
func deviceEmptyPlayArrayRetainsVideoURI() throws {
    let referer = URL(string: "https://www.douyin.com/note/123")!
    let image: [String: Any] = ["video": ["uri": "v2800-image-motion", "playAddr": [], "playAddrH265": []]]
    let motion = try #require(ImageMotionExtractor.douyin(image, referer: referer))
    let candidate = try #require(motion.candidates.first)
    let query = URLComponents(url: candidate.url, resolvingAgainstBaseURL: false)?.queryItems
    #expect(candidate.url.host == "www.iesdouyin.com")
    #expect(query?.first { $0.name == "video_id" }?.value == "v2800-image-motion")
    #expect(candidate.sourceField.contains("uri_fallback"))
    let concrete: [String: Any] = ["video": ["uri": "v2800-image-motion", "playAddr": ["https://v3.douyinvod.com/existing.mp4"]]]
    #expect(ImageMotionExtractor.douyin(concrete, referer: referer)?.candidates.first?.url.lastPathComponent == "existing.mp4")
}

@Test("normal WebKit router state uses the existing per-image fields without RSC assumptions")
func webRouterMotionState() throws {
    let snapshot = try devicePageSnapshot(setup: #"window._ROUTER_DATA={aweme_detail:{aweme_id:'123',image_post_info:{images:[{uri:'still-resource',play_addr_h264:{url_list:['https://v3.douyinvod.com/router.mp4']}}]}}}; var document={querySelectorAll:k=>[]};"#)
    #expect(snapshot.diagnostics?["targetAwemeFound"] == "true")
    #expect(snapshot.slides[0].resourceID == "still-resource")
    #expect(snapshot.slides[0].videoJSON.contains("router.mp4"))
}

@Test("WebKit Live flag without a motion URL stays an unresolved candidate")
func webHintWithoutVideo() throws {
    let snapshot = try devicePageSnapshot(setup: #"window._ROUTER_DATA={aweme_id:'123',images:[{uri:'still-resource',live_photo_type:1}]}; var document={querySelectorAll:k=>[]};"#)
    #expect(snapshot.slides[0].livePhotoHint == true)
    let url = URL(string: "https://www.douyin.com/note/123")!
    let original = MediaResult(platform: .douyin, sourceURL: url, resolvedURL: url, contentType: .image, title: "fixture",
        images: [.init(index: 0, resourceID: "still-resource")], metadata: ["contentID": "123"])
    let updated = DouyinMotionEnrichment.merge(snapshot, into: original)
    #expect(updated.images[0].isLiveCandidate)
    #expect(updated.images[0].motionURL == nil)
}
