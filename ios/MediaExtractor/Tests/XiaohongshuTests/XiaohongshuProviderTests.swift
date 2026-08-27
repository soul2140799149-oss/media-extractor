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

private actor XHSPageTransport: HTTPTransport {
    private var responses: [(Int, [String: String], Data)]
    private(set) var requests: [URLRequest] = []

    init(bodies: [Data]) { self.responses = bodies.map { (200, ["Content-Type": "text/html"], $0) } }

    init(responses: [(Int, [String: String], Data)]) { self.responses = responses }

    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let response = responses.removeFirst()
        return (response.2, HTTPURLResponse(url: request.url!, statusCode: response.0, httpVersion: "HTTP/1.1", headerFields: response.1)!)
    }

    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) {
        throw NetworkError.invalidResponse
    }
}

@Test(arguments: ["a", "m", "o", "anything-nonempty"])
func acceptsEveryOfficialXHSShortlinkPath(path: String) {
    #expect(URLSafetyPolicy.isXiaohongshuShortlink(URL(string: "https://www.xhslink.com/\(path)/AbC")!))
}

@Test func preservesCompleteContextualQueryWithoutReencodingTokenPadding() throws {
    let raw = "https://www.xiaohongshu.com/explore/wanted?xsec_token=FAKE_TOKEN_PADDING=&xsec_source=pc_share&app_platform=ios&type=normal"
    let result = try URLSafetyPolicy().validate(URL(string: raw)!, purpose: .page, platform: .xiaohongshu)
    #expect(result.absoluteString == raw)
}

@Test func redirectCarriesTokenAndSourceWithoutDroppingOtherTargetQuery() throws {
    let current = URL(string: "https://www.xiaohongshu.com/explore/wanted?xsec_token=FAKE_TOKEN_PADDING=&xsec_source=pc_share")!
    let target = try URLSafetyPolicy().redirectTarget(
        currentURL: current,
        location: "/explore/wanted?app_platform=ios&type=normal",
        purpose: .page,
        platform: .xiaohongshu
    )
    #expect(target.absoluteString.contains("app_platform=ios&type=normal"))
    #expect(target.absoluteString.contains("xsec_token=FAKE_TOKEN_PADDING="))
    #expect(target.absoluteString.contains("xsec_source=pc_share"))
}

@Test func redirectNeverCarriesTokenToDifferentNoteID() throws {
    let current = URL(string: "https://www.xiaohongshu.com/explore/first?xsec_token=FAKE_FIRST_TOKEN=&xsec_source=pc_share")!
    let target = try URLSafetyPolicy().redirectTarget(
        currentURL: current,
        location: "/explore/second?app_platform=ios",
        purpose: .page,
        platform: .xiaohongshu
    )
    #expect(target.absoluteString == "https://www.xiaohongshu.com/explore/second?app_platform=ios")
}

@Test func shortlinkSecurityContextRefreshUsesNewFullURLOnce() async throws {
    let note: [String: Any] = [
        "noteId": "wanted", "title": "fresh context",
        "imageList": [["url": "https://sns-webpic-qc.xhscdn.com/a"]],
    ]
    let valid = try xhsHTML(["note": ["noteDetailMap": ["wanted": ["note": note]]]])
    let old = "https://www.xiaohongshu.com/404/sec_old?xsec_token=FAKE_OLD_TOKEN=&xsec_source=pc_share"
    let fresh = "https://www.xiaohongshu.com/explore/wanted?xsec_token=FAKE_NEW_TOKEN=&xsec_source=pc_share"
    let transport = XHSPageTransport(responses: [
        (302, ["Location": old, "Content-Type": "text/html"], Data()),
        (200, ["Content-Type": "text/html"], Data("SECURITY_BLOCK".utf8)),
        (302, ["Location": fresh, "Content-Type": "text/html"], Data()),
        (200, ["Content-Type": "text/html"], Data(valid.utf8)),
    ])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0))
    let short = URL(string: "https://xhslink.com/m/FAKE_SHORT")!
    let result = try await XiaohongshuProvider(client: client).parse(sourceText: short.absoluteString, sourceURL: short)
    #expect(result.images.count == 1)
    #expect(result.resolvedURL.absoluteString == fresh)
    #expect(result.metadata["xhsContextRefreshCount"] == "1")
    #expect(await transport.requests.count == 4)
}

@Test func securityPageIsNotReportedAsMissingMedia() throws {
    let url = URL(string: "https://www.xiaohongshu.com/404/sec_fake?xsec_token=FAKE_TOKEN")!
    let page = XiaohongshuHTMLParser().parse(html: "SECURITY_BLOCK", pageURL: url)
    #expect(page.securityState == .redirect)
    let response = HTTPResponse(finalURL: url, statusCode: 200, headers: [:], body: Data())
    #expect(throws: MediaError.self) {
        try XiaohongshuMapper().map(page: page, sourceURL: url, response: response)
    }
}

private actor XHSAttemptRecorder {
    private(set) var sources: [String] = []
    func append(_ source: String) { sources.append(source) }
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
            "dynamic": true,
            "stream": ["h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/live.mp4"]]],
        ]],
    ]
    let result = try xhsFixtureResult(try xhsHTML(["note": note]), finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!)
    let fields = result.images[0].candidates.map(\.sourceField)
    #expect(fields.first == "identity.notesPrePost.sns-img-bd")
    #expect(Set(fields).isSuperset(of: ["infoList.WB_PRV", "urlDefault", "urlPre", "url", "identity.notesPrePost.sns-img-bd", "identity.notesPrePost.ci-jpeg"]))
    #expect(Array(fields.prefix(7)) == [
        "identity.notesPrePost.sns-img-bd", "identity.notesPrePost.ci-2-w-png",
        "identity.notesPrePost.ci-png", "identity.notesPrePost.ci-jpeg",
        "identity.notesPrePost.sns-img-hw", "identity.notesPrePost.sns-img-qc",
        "identity.notesPrePost.sns-img-al",
    ])
    #expect(result.images[0].candidateVersion == "7")
    #expect(result.images[0].resourcePath == "notes_pre_post/dft")
    #expect(result.images[0].resourceIdentityClass == .notesPrePost)
    #expect(result.videos.isEmpty)
}

@Test func resourcePathExtractionIsStrictAndRemovesKnownTemplate() {
    let mapper = XiaohongshuMapper()
    #expect(mapper.resourceToken(from: URL(string: "https://sns-webpic-qc.xhscdn.com/prefix/oss-sg/notes_pre_post/abc!nd_dft_wlteh_webp_3?x=1#f")!) == "notes_pre_post/abc")
    #expect(mapper.resourceToken(from: URL(string: "https://sns-webpic-qc.xhscdn.com/prefix/notes_pre_post/a%2Fb!webp")!) == "notes_pre_post/a/b")
    #expect(mapper.resourceToken(from: URL(string: "https://ci.xiaohongshu.com/1040g008317fgs6a6ka5g5pbuvn4venama82r3eo?imageView2/2/w/format/png")!) == "1040g008317fgs6a6ka5g5pbuvn4venama82r3eo")
    #expect(mapper.resourceToken(from: URL(string: "https://sns-webpic-qc.xhscdn.com/arbitrary/path")!) == nil)
    #expect(mapper.resourceToken(from: URL(string: "https://evil.example/notes_pre_post/a")!) == nil)
    #expect(mapper.resourceToken(from: URL(string: "https://sns-webpic-qc.xhscdn.com/notes_pre_post/%2E%2E/secret")!) == nil)
}

@Test func generatedOriginalCandidatesLeadProcessedDisplayFallback() {
    let image: [String: Any] = [
        "infoList": [["imageScene": "WB_DFT", "url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/item!nd_dft_wlteh_webp_3"]],
        "urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/item!webp",
    ]
    let asset = XiaohongshuMapper().imageAsset(
        from: image,
        index: 0,
        referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    )
    #expect(asset?.candidates.first?.sourceField == "identity.notesPrePost.sns-img-bd")
    #expect(asset?.candidates.firstIndex(where: { $0.sourceField == "infoList.WB_DFT" }) ?? -1 >= 7)
    #expect(asset?.candidates.last?.sourceTrust == .displayUnknown)
    #expect(asset?.candidates.last?.isKnownWatermarkedSource == false)
}

@Test func direct1040IdentityBeatsUUIDDisplayDerivativeInSameItem() throws {
    let uuid = "55aecc9b-df03-0ef1-a602-1d126e78035b"
    let token = "1040g008317fgs6a6ka5g5pbuvn4venama82r3eo"
    let image: [String: Any] = [
        "urlDefault": "https://sns-img-al.xhscdn.com/\(uuid)?imageView2/2/w/1080/format/jpg",
        "infoList": [[
            "imageScene": "WB_PRV",
            "url": "https://ci.xiaohongshu.com/\(token)?imageView2/2/w/format/png",
        ]],
    ]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image, index: 0, referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    #expect(asset.resourceIdentityClass == .direct1040)
    #expect(asset.resourcePath == token)
    #expect(asset.candidates.first?.sourceField == "identity.direct1040.sns-img-bd")
    #expect(ImageCandidatePolicy.saveable(asset.candidates, platform: .xiaohongshu).allSatisfy {
        $0.sourceField.contains("identity.direct1040")
    })
    #expect(asset.candidates.contains { $0.url.path.contains(uuid) && $0.sourceTrust == .displayUnknown })
}

@Test func UUIDDisplayDerivativeNeverGeneratesVerifiedOriginal() throws {
    let uuid = "55aecc9b-df03-0ef1-a602-1d126e78035b"
    let image: [String: Any] = [
        "urlDefault": "https://sns-img-al.xhscdn.com/\(uuid)?imageView2/2/w/1080/format/jpg",
    ]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image, index: 0, referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    #expect(asset.resourceIdentityClass == .uuidDisplayDerivative)
    #expect(ImageCandidatePolicy.previewable(asset.candidates, platform: .xiaohongshu).count == 1)
    #expect(ImageCandidatePolicy.saveable(asset.candidates, platform: .xiaohongshu).isEmpty)
    #expect(!asset.candidates.contains { PlatformRouter.normalizedHost($0.url) == "ci.xiaohongshu.com" })
}

@Test func legacyDisplayPathIsPreviewOnlyAndDoesNotGuess1040() throws {
    let image: [String: Any] = [
        "url": "https://sns-webpic-qc.xhscdn.com/110/0/01e6abcdef.jpg!nd_prv_wlteh_webp_3",
    ]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image, index: 0, referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    #expect(asset.resourceIdentityClass == .legacyDisplayPath)
    #expect(asset.resourcePath == "110/0/01e6abcdef.jpg")
    #expect(ImageCandidatePolicy.saveable(asset.candidates, platform: .xiaohongshu).isEmpty)
}

@Test func nestedSpectrumIdentityIsCollectedWithinSingleImageItem() throws {
    let image: [String: Any] = [
        "urlDefault": "https://sns-webpic-qc.xhscdn.com/display-only.webp",
        "nested": ["deeper": ["source": "https://sns-img-bd.xhscdn.com/spectrum/1040nested!format_webp"]],
    ]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image, index: 0, referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    #expect(asset.resourceIdentityClass == .spectrum)
    #expect(asset.resourcePath == "spectrum/1040nested")
    #expect(asset.candidates.first?.url.absoluteString == "https://sns-img-bd.xhscdn.com/spectrum/1040nested")
}

@Test func genericWebpicIdentityRemainsPreviewOnly() throws {
    let image: [String: Any] = [
        "urlDefault": "https://sns-webpic-qc.xhscdn.com/display-only.webp",
    ]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image, index: 0, referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    #expect(asset.resourceIdentityClass == .webpicDisplay)
    #expect(ImageCandidatePolicy.saveable(asset.candidates, platform: .xiaohongshu).isEmpty)
}

@Test func originalCandidateMatrixUsesIdentityBeforeDomain() throws {
    let token = "1040g008317fgs6a6ka5g5pbuvn4venama82r3eo"
    let image: [String: Any] = ["url": "https://ci.xiaohongshu.com/\(token)"]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image, index: 0, referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    let strict = ImageCandidatePolicy.saveable(asset.candidates, platform: .xiaohongshu)
    #expect(strict.map(\.url.absoluteString) == [
        "https://sns-img-bd.xhscdn.com/\(token)",
        "https://ci.xiaohongshu.com/\(token)?imageView2/2/w/format/png",
        "https://ci.xiaohongshu.com/\(token)?imageView2/format/png",
        "https://ci.xiaohongshu.com/\(token)?imageView2/format/jpeg",
        "https://sns-img-hw.xhscdn.com/\(token)",
        "https://sns-img-qc.xhscdn.com/\(token)",
        "https://sns-img-al.xhscdn.com/\(token)",
    ])
}

@Test func explicitOriginalSceneWithTemplateRemainsStrictlySelectable() throws {
    let image: [String: Any] = [
        "infoList": [[
            "imageScene": "ORI",
            "url": "https://sns-img-bd.xhscdn.com/notes_pre_post/original!format_webp",
        ]],
    ]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image,
        index: 0,
        referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    let strict = ImageCandidatePolicy.saveable(asset.candidates, platform: .xiaohongshu)
    #expect(strict.contains { $0.provenance == .xhsInfoOriginal })
}

@Test func strictSelectionDoesNotFallBackToProcessedDisplay() async throws {
    let image: [String: Any] = [
        "infoList": [["imageScene": "WB_DFT", "url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/item!nd_dft_wlteh_webp_3"]],
    ]
    let asset = try #require(XiaohongshuMapper().imageAsset(
        from: image,
        index: 0,
        referer: URL(string: "https://www.xiaohongshu.com/explore/1")!
    ))
    let recorder = XHSAttemptRecorder()
    let strictCandidates = ImageCandidatePolicy.saveable(asset.candidates, platform: .xiaohongshu)
    await #expect(throws: MediaError.self) {
        _ = try await MediaCandidateResolver().resolve(strictCandidates) { candidate, _ in
            await recorder.append(candidate.sourceField)
            throw NetworkError.httpStatus(404, "text/html")
        } as CandidateResolution<String, ImageCandidate>
    }
    let attempted = await recorder.sources
    #expect(attempted == [
        "identity.notesPrePost.sns-img-bd", "identity.notesPrePost.ci-2-w-png",
        "identity.notesPrePost.ci-png", "identity.notesPrePost.ci-jpeg",
        "identity.notesPrePost.sns-img-hw", "identity.notesPrePost.sns-img-qc",
        "identity.notesPrePost.sns-img-al",
    ])
    #expect(!attempted.contains("infoList.WB_DFT"))
}

@Test func retriesIncompleteXHS200PageOnceWithoutCache() async throws {
    let note: [String: Any] = [
        "noteId": "wanted",
        "title": "second request works",
        "imageList": [["url": "https://sns-webpic-qc.xhscdn.com/a"]],
    ]
    let valid = try xhsHTML(["note": ["noteDetailMap": ["wanted": ["note": note]]]])
    let transport = XHSPageTransport(bodies: [Data("<html>no state</html>".utf8), Data(valid.utf8)])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0))
    let url = URL(string: "https://www.xiaohongshu.com/explore/wanted")!
    let result = try await XiaohongshuProvider(client: client).parse(sourceText: url.absoluteString, sourceURL: url)
    #expect(result.images.count == 1)
    let requests = await transport.requests
    #expect(requests.count == 2)
    #expect(requests[1].value(forHTTPHeaderField: "Cache-Control") == "no-cache")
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

@Test func unwrapsEveryReactiveNoteMapShape() throws {
    let note: [String: Any] = [
        "noteId": "wanted", "title": "wrapped",
        "imageList": [["url": "https://sns-webpic-qc.xhscdn.com/a"]],
    ]
    let wrappers: [(String, Any)] = [
        ("plain", ["wanted": ["note": note]]),
        ("value", ["value": ["wanted": ["note": note]]]),
        ("_value", ["_value": ["wanted": ["note": note]]]),
        ("_rawValue", ["_rawValue": ["wanted": ["note": note]]]),
    ]
    for (_, wrapper) in wrappers {
        let result = try xhsFixtureResult(
            try xhsHTML(["note": ["noteDetailMap": wrapper]]),
            finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!
        )
        #expect(result.title == "wrapped")
        #expect(result.images.count == 1)
    }
}

@Test func exactTargetInFeedWinsOverRecommendation() throws {
    let target: [String: Any] = [
        "noteId": "wanted", "title": "target",
        "imageList": [["url": "https://sns-webpic-qc.xhscdn.com/target"]],
    ]
    let recommendation: [String: Any] = [
        "noteId": "other", "title": "wrong",
        "imageList": [["url": "https://sns-webpic-qc.xhscdn.com/wrong"]],
    ]
    let state: [String: Any] = ["feed": ["feeds": ["_rawValue": [
        ["id": "other", "noteCard": recommendation],
        ["id": "wanted", "noteCard": target],
    ]]]]
    let result = try xhsFixtureResult(
        try xhsHTML(state),
        finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!
    )
    #expect(result.title == "target")
    #expect(result.images[0].candidates.contains { $0.url.lastPathComponent == "target" })
}

@Test func rootVideoWinsOverGalleryAndOriginStreamLeadsPreviewAndDownload() throws {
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
    #expect(result.videos[0].variants.first?.provenance == .xhsStreamOrigin)
    #expect(result.videos[0].downloadVariants.first?.provenance == .xhsStreamOrigin)
    #expect(result.videos[0].posterCandidates.first?.sourceField == "imageList[0].urlDefault")
}

@Test func keepsEveryModernVideoCodecMasterAndBackupWithMetadata() throws {
    let note: [String: Any] = [
        "noteId": "wanted",
        "video": ["media": ["stream": [
            "h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/h264.mp4", "backupUrls": ["https://sns-video-qc.xhscdn.com/h264-backup.mp4"], "width": 1080, "height": 1920, "videoBitrate": 1234, "fps": 30]],
            "h265": [["masterUrl": "https://sns-video-bd.xhscdn.com/h265.mp4"]],
            "av1": [["masterUrl": "https://sns-video-bd.xhscdn.com/av1.m3u8"]],
        ]]],
    ]
    let result = try xhsFixtureResult(
        try xhsHTML(["note": ["noteDetailMap": ["wanted": ["note": note]]]]),
        finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!
    )
    let variants = result.videos[0].variants
    #expect(variants.filter { $0.codec == "h264" }.count == 2)
    #expect(variants.contains { $0.codec == "h265" })
    #expect(variants.contains { $0.codec == "av1" && $0.progressive == false })
    #expect(variants.first { $0.codec == "h264" }?.fps == 30)
}

@Test func originVideoKeyIsFirstEvenWhenModernStreamsExist() throws {
    let note: [String: Any] = [
        "noteId": "wanted",
        "video": [
            "consumer": ["originVideoKey": "legacy/path/video.mp4"],
            "media": ["stream": ["h264": [["masterUrl": "https://sns-video-qc.xhscdn.com/transcode.mp4"]]]],
        ],
    ]
    let result = try xhsFixtureResult(
        try xhsHTML(["note": ["noteDetailMap": ["wanted": ["note": note]]]]),
        finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!
    )
    #expect(result.videos[0].variants.first?.url.absoluteString == "https://sns-video-bd.xhscdn.com/legacy/path/video.mp4")
    #expect(result.videos[0].variants.first?.sourceField == "video.consumer.originVideoKey")
    #expect(result.videos[0].variants.first?.provenance == .xhsOriginVideoKey)
    #expect(result.videos[0].variants.count == 2)
}

@Test func explicitWatermarkedXHSVideoCandidateIsBlocked() throws {
    let note: [String: Any] = [
        "noteId": "wanted",
        "video": ["media": ["stream": [
            "origin": [["masterUrl": "https://sns-video-bd.xhscdn.com/mps/logo/watermarked.mp4"]],
            "h264": [["masterUrl": "https://sns-video-qc.xhscdn.com/clean.mp4"]],
        ]]],
    ]
    let result = try xhsFixtureResult(
        try xhsHTML(["note": ["noteDetailMap": ["wanted": ["note": note]]]]),
        finalURL: URL(string: "https://www.xiaohongshu.com/explore/wanted")!
    )
    #expect(result.videos[0].variants.count == 1)
    #expect(result.videos[0].variants.first?.url.lastPathComponent == "clean.mp4")
}

@Test func webSnapshotUsesResolvedContextAndSharedInitialStateMapper() throws {
    let note: [String: Any] = [
        "noteId": "wanted", "title": "from web state",
        "imageList": [["url": "https://sns-webpic-qc.xhscdn.com/a"]],
    ]
    let data = try JSONSerialization.data(withJSONObject: ["note": ["noteDetailMap": ["wanted": ["note": note]]]])
    let json = try #require(String(data: data, encoding: .utf8))
    let source = URL(string: "https://xhslink.com/o/FAKE_SHORT")!
    let resolved = URL(string: "https://www.xiaohongshu.com/explore/wanted?xsec_token=FAKE_WEB_TOKEN=&xsec_source=pc_share")!
    let result = try XiaohongshuProvider(client: HTTPClient()).parseWebSnapshot(
        html: "<html></html>", sourceURL: source, resolvedURL: resolved, initialStateJSON: json
    )
    #expect(result.title == "from web state")
    #expect(result.sourceURL == source)
    #expect(result.resolvedURL == resolved)
    #expect(result.metadata["xhsHasToken"] == "true")
}

@Test func undefinedInsideStringIsPreserved() throws {
    let html = #"<script>window.__INITIAL_STATE__={"note":{"noteId":"x","title":"undefined word","imageList":[{"url":"https://sns-webpic-qc.xhscdn.com/a"}],"extra":undefined}}</script>"#
    let result = try xhsFixtureResult(html, finalURL: URL(string: "https://www.xiaohongshu.com/explore/x")!)
    #expect(result.title == "undefined word")
}

@Test func webStateSerializerCoversNonJSONJavaScriptContainersWithoutRegexEvaluation() {
    let script = XHSStateSerializationScript.source
    #expect(script.contains("value instanceof Map"))
    #expect(script.contains("value instanceof Set"))
    #expect(script.contains("typeof value === 'bigint'"))
    #expect(script.contains("typeof value === 'undefined'"))
    #expect(script.contains("JSON.stringify(normalize(root))"))
    #expect(!script.contains("eval("))
}
