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
