import Foundation
import Testing
@testable import MediaExtractorKit

@Test func livePhotoPairingMetadataUsesSharedIdentifierKeys() {
    let metadata = LivePhotoPairingMetadata(assetIdentifier: "fixture-id", stillImageTimeFraction: 2)
    #expect(metadata.assetIdentifier == "fixture-id")
    #expect(metadata.stillImageTimeFraction == 1)
    #expect(LivePhotoPairingMetadata.imageAssetIdentifierKey == "17")
    #expect(LivePhotoPairingMetadata.videoContentIdentifierKey == "com.apple.quicktime.content.identifier")
    #expect(LivePhotoPairingMetadata.stillImageTimeKey == "com.apple.quicktime.still-image-time")
}

@Test func livePhotoTraceDistinguishesFastAndCompatibilityPaths() {
    let resource = PairedLivePhotoResources(
        assetIdentifier: "fixture",
        pairedPhotoURL: URL(fileURLWithPath: "/tmp/photo.jpg"),
        pairedVideoURL: URL(fileURLWithPath: "/tmp/video.mov"),
        temporaryDirectory: URL(fileURLWithPath: "/tmp"),
        trace: [
            .init(stage: .pairedPhotoMetadataVerified),
            .init(stage: .fastSmokeTestFailed),
            .init(stage: .compatibilityTranscodeWritten),
            .init(stage: .finalSmokeTestPassed, detail: "h264_compatibility"),
        ]
    )
    #expect(resource.trace.map(\.stage) == [
        .pairedPhotoMetadataVerified,
        .fastSmokeTestFailed,
        .compatibilityTranscodeWritten,
        .finalSmokeTestPassed,
    ])
}

@Test func douyinLiveFlagsMapStaticAndAllMotionMirrorsAsOneLogicalAsset() throws {
    let item: [String: Any] = [
        "images": [[
            "live_photo_type": 1,
            "clip_type": 5,
            "url_list": ["https://p3.douyinpic.com/static"],
            "video": ["play_addr": ["url_list": [
                "https://v3.douyinvod.com/live-a",
                "https://v6.douyinvod.com/live-b",
            ]]],
        ]],
    ]
    let images = DouyinMapper().imageAssets(
        from: item,
        referer: URL(string: "https://www.douyin.com/note/fixture")!
    )
    #expect(images.count == 1)
    #expect(images[0].livePhotoVideoCandidates.count == 2)
    #expect(images[0].livePhotoVideoCandidates.allSatisfy { $0.provenance == .douyinLiveMotion })
    #expect(images[0].livePhotoVideoCandidates.map(\.mirrorIndex) == [0, 1])
}

@Test func douyinNormalImageDoesNotBecomeLivePhoto() {
    let item: [String: Any] = [
        "images": [["url_list": ["https://p3.douyinpic.com/static"]]],
    ]
    let images = DouyinMapper().imageAssets(
        from: item,
        referer: URL(string: "https://www.douyin.com/note/fixture")!
    )
    #expect(images.count == 1)
    #expect(images[0].livePhotoVideoCandidates.isEmpty)
}

@Test func XHSLivePhotoRequiresExplicitMarkerAndPreservesIndex() throws {
    let referer = URL(string: "https://www.xiaohongshu.com/explore/fixture")!
    let live: [String: Any] = [
        "livePhoto": true,
        "urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/live!webp",
        "stream": ["h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/live.mp4"]]],
    ]
    let normal: [String: Any] = [
        "urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/normal!webp",
        "stream": ["h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/not-live.mp4"]]],
    ]
    let mapper = XiaohongshuMapper()
    let liveAsset = try #require(mapper.imageAsset(from: live, index: 2, referer: referer))
    let normalAsset = try #require(mapper.imageAsset(from: normal, index: 3, referer: referer))
    #expect(liveAsset.index == 2)
    #expect(liveAsset.livePhotoVideoCandidates.count == 1)
    #expect(liveAsset.livePhotoVideoCandidates[0].provenance == .xhsLiveMotion)
    #expect(normalAsset.livePhotoVideoCandidates.isEmpty)
}
