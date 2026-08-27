import Foundation
import Testing
@testable import MediaExtractorKit

private struct ParityCandidate: Codable, Equatable {
    var url: String
    var sourceField: String
    var priority: Int
}

private struct ParityImage: Codable, Equatable {
    var index: Int
    var candidates: [ParityCandidate]
    var liveVideoCandidates: [String]
}

private struct ParityVideo: Codable, Equatable {
    var variants: [String]
    var downloadVariants: [String]
}

private struct ParityLivePhoto: Codable, Equatable {
    var imageIndex: Int
    var imageCandidates: [String]
    var videoCandidates: [String]
}

private struct ParityRecord: Codable, Equatable {
    var platform: String
    var sourceURL: String
    var resolvedURL: String
    var title: String
    var author: String?
    var contentType: String
    var images: [ParityImage]
    var videos: [ParityVideo]
    var livePhotos: [ParityLivePhoto]
}

private struct ParityManifest: Codable {
    var douyin: ParityRecord
    var xiaohongshu: ParityRecord
}

private func parityRepositoryRoot() -> URL {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return root
}

private func loadParityManifest() throws -> ParityManifest {
    let data = try Data(contentsOf: parityRepositoryRoot().appendingPathComponent("tests/fixtures/ios-parity.json"))
    return try JSONDecoder().decode(ParityManifest.self, from: data)
}

private func loadFixture(_ name: String) throws -> String {
    try String(
        contentsOf: parityRepositoryRoot().appendingPathComponent("tests/fixtures/\(name)"),
        encoding: .utf8
    )
}

private func loadJSONFixture(_ name: String) throws -> [String: Any] {
    let data = try Data(contentsOf: parityRepositoryRoot().appendingPathComponent("tests/fixtures/\(name)"))
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func dataFromHex(_ value: String) -> Data? {
    guard value.count.isMultiple(of: 2) else { return nil }
    var data = Data()
    var index = value.startIndex
    while index < value.endIndex {
        let next = value.index(index, offsetBy: 2)
        guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
        data.append(byte)
        index = next
    }
    return data
}

private func normalize(_ result: MediaResult) -> ParityRecord {
    ParityRecord(
        platform: result.platform.rawValue,
        sourceURL: result.sourceURL.absoluteString,
        resolvedURL: result.resolvedURL.absoluteString,
        title: result.title,
        author: result.author,
        contentType: result.contentType.rawValue,
        images: result.images.map { image in
            ParityImage(
                index: image.index,
                candidates: image.candidates.map {
                    ParityCandidate(url: $0.url.absoluteString, sourceField: $0.sourceField, priority: $0.priority)
                },
                liveVideoCandidates: image.livePhotoVideoCandidates.map { $0.url.absoluteString }
            )
        },
        videos: result.videos.map { video in
            ParityVideo(
                variants: video.variants.map { $0.url.absoluteString },
                downloadVariants: video.downloadVariants.map { $0.url.absoluteString }
            )
        },
        livePhotos: result.livePhotos.map { live in
            ParityLivePhoto(
                imageIndex: live.imageIndex,
                imageCandidates: live.imageCandidates.map { $0.url.absoluteString },
                videoCandidates: live.videoCandidates.map { $0.url.absoluteString }
            )
        }
    )
}

@Test func sharedDouyinFixtureMatchesPythonNormalizedManifest() throws {
    let expected = try loadParityManifest().douyin
    let sourceURL = URL(string: expected.sourceURL)!
    let html = try loadFixture("douyin.html")
    let page = DouyinHTMLParser().parse(html: html, pageURL: sourceURL)
    let response = HTTPResponse(finalURL: sourceURL, statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
    let actual = try DouyinMapper().map(page: page, sourceURL: sourceURL, response: response)
    #expect(normalize(actual) == expected)
}

@Test func sharedXiaohongshuFixtureMatchesPythonNormalizedManifest() throws {
    let expected = try loadParityManifest().xiaohongshu
    let sourceURL = URL(string: expected.sourceURL)!
    let html = try loadFixture("xiaohongshu.html")
    let page = XiaohongshuHTMLParser().parse(html: html, pageURL: sourceURL)
    let response = HTTPResponse(finalURL: sourceURL, statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
    let actual = try XiaohongshuMapper().map(page: page, sourceURL: sourceURL, response: response)
    #expect(normalize(actual) == expected)
}

@Test func sharedDouyinCandidateFixturesMatchStrictNativeRules() throws {
    let referer = URL(string: "https://www.douyin.com/video/fixture")!

    let galleryFixture = try loadJSONFixture("douyin_gallery_watermark_free.json")
    let galleryItem = try #require(galleryFixture["item"] as? [String: Any])
    let gallery = DouyinMapper().imageAssets(from: galleryItem, referer: referer)
    #expect(gallery.count == 1)
    #expect(gallery[0].candidates.first?.provenance == .douyinWatermarkFreeImage)
    #expect(ImageCandidatePolicy.selectable(gallery[0].candidates, platform: .douyin).contains { $0.provenance == .douyinOwnerWatermarkImage } == false)

    let mirrorFixture = try loadJSONFixture("douyin_video_multimirror.json")
    let mirrorItem = try #require(mirrorFixture["item"] as? [String: Any])
    let mirrorAsset = try #require(DouyinMapper().videoAsset(from: mirrorItem, referer: referer))
    let direct = mirrorAsset.downloadVariants.filter { $0.provenance == .douyinBitRatePlayAddr }
    #expect(direct.count == 2)
    #expect(direct.map(\.mirrorIndex) == [0, 1])
    #expect(mirrorAsset.downloadVariants.first?.provenance == .douyinBitRatePlayAddr)
    #expect(mirrorAsset.downloadVariants.last?.provenance == .douyinPlaybackEndpoint)
    #expect(direct.allSatisfy { $0.watermarkRisk == .cleanPreferred } == true)

    let downloadFixture = try loadJSONFixture("douyin_video_download_addr_watermark.json")
    let downloadItem = try #require(downloadFixture["item"] as? [String: Any])
    let downloadAsset = try #require(DouyinMapper().videoAsset(from: downloadItem, referer: referer))
    #expect(Set(downloadAsset.diagnosticVariants.map(\.watermarkRisk)) == Set([.unknown, .watermarkedKnown]))
    #expect(downloadAsset.variants.count == 1)
    #expect(VideoCandidatePolicy.saveable(downloadAsset.downloadVariants, platform: .douyin).isEmpty)

    let octetFixture = try loadJSONFixture("douyin_video_octet_ftyp.json")
    let prefixHex = try #require(octetFixture["prefixHex"] as? String)
    let prefix = try #require(dataFromHex(prefixHex))
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try prefix.write(to: file)
    try MediaValidator().validateVideoFile(file, contentType: octetFixture["contentType"] as? String)

    let cleanFixture = try loadJSONFixture("douyin_video_bit_rate_clean.json")
    let cleanItem = try #require(cleanFixture["item"] as? [String: Any])
    let cleanAsset = try #require(DouyinMapper().videoAsset(from: cleanItem, referer: referer))
    #expect(cleanAsset.variants.first?.sourceTrust == .originalStrong)
    #expect(cleanAsset.variants.first?.watermarkRisk == .cleanPreferred)

    let playWMFixture = try loadJSONFixture("douyin_video_playwm.json")
    let playWMItem = try #require(playWMFixture["item"] as? [String: Any])
    let playWMAsset = try #require(DouyinMapper().videoAsset(from: playWMItem, referer: referer))
    #expect(playWMAsset.variants.first?.provenance == .douyinDerivedPlay)

    let liveFixture = try loadJSONFixture("douyin_live_photo.json")
    let liveItem = try #require(liveFixture["item"] as? [String: Any])
    let liveImages = DouyinMapper().imageAssets(from: liveItem, referer: referer)
    #expect(liveImages.count == 1)
    #expect(liveImages[0].livePhotoVideoCandidates.count == 2)
}

@Test func sharedXHSCandidateFixturesMatchStrictNativeRules() throws {
    let mapper = XiaohongshuMapper()
    let referer = URL(string: "https://www.xiaohongshu.com/explore/fixture?xsec_token=opaque")!

    let displayFixture = try loadJSONFixture("xhs_note_display_url_default.json")
    let displayNote = try #require(displayFixture["note"] as? [String: Any])
    let displayAsset = try #require(mapper.imageAssets(from: displayNote, suspectedDiscovery: false, referer: referer).first)
    let strictImages = ImageCandidatePolicy.saveable(displayAsset.candidates, platform: .xiaohongshu)
    #expect(strictImages.first.map { [.xhsGeneratedCI, .xhsGeneratedSNS].contains($0.provenance) } == true)
    #expect(strictImages.allSatisfy { $0.provenance != .xhsURLDefault && $0.provenance != .xhsPreview } == true)

    for fixtureName in ["xhs_note_notes_pre_post.json", "xhs_note_spectrum.json"] {
        let fixture = try loadJSONFixture(fixtureName)
        let expected = try #require(fixture["expected"] as? [String: Any])
        let urlString = try #require(fixture["url"] as? String)
        let url = try #require(URL(string: urlString))
        #expect(mapper.resourceToken(from: url) == expected["resourcePath"] as? String)
    }

    let originFixture = try loadJSONFixture("xhs_note_video_origin_key.json")
    let originNote = try #require(originFixture["note"] as? [String: Any])
    let originVideo = try #require(mapper.videoAsset(from: originNote, referer: referer))
    #expect(originVideo.variants.first?.provenance == .xhsOriginVideoKey)

    let backupFixture = try loadJSONFixture("xhs_note_video_stream_backups.json")
    let backupNote = try #require(backupFixture["note"] as? [String: Any])
    let backupVideo = try #require(mapper.videoAsset(from: backupNote, referer: referer))
    #expect(backupVideo.variants.count == 3)
    #expect(backupVideo.variants.map(\.mirrorIndex) == [0, 1, 2])
    #expect(Set(backupVideo.variants.map(\.mirrorGroupID)).count == 1)

    let multiFixture = try loadJSONFixture("xhs_multi_note_detail_map.json")
    let state = try #require(multiFixture["state"])
    let matched = XiaohongshuHTMLParser().findNote(in: state, targetNoteID: "wanted")
    #expect(matched.note?["title"] as? String == "target")

    let octetImageFixture = try loadJSONFixture("xhs_image_octet_stream_metadata.json")
    let imageBase64 = try #require(octetImageFixture["base64"] as? String)
    let imageData = try #require(Data(base64Encoded: imageBase64))
    try MediaValidator().validateImage(data: imageData, contentType: octetImageFixture["contentType"] as? String)

    let liveFixture = try loadJSONFixture("xhs_live_photo.json")
    let liveNote = try #require(liveFixture["note"] as? [String: Any])
    let liveImages = mapper.imageAssets(from: liveNote, suspectedDiscovery: false, referer: referer)
    #expect(liveImages.count == 1)
    #expect(liveImages[0].livePhotoVideoCandidates.first?.provenance == .xhsLiveMotion)

    let partialFixture = try loadJSONFixture("xhs_multi_image_partial_failure.json")
    let partialNote = try #require(partialFixture["note"] as? [String: Any])
    let partialImages = mapper.imageAssets(from: partialNote, suspectedDiscovery: false, referer: referer)
    #expect(partialImages.count == 3)
    #expect(partialImages[1].candidates.isEmpty)
}
