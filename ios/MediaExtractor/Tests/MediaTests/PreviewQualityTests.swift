import Foundation
import Testing
import ImageIO
import UniformTypeIdentifiers
@testable import MediaExtractorKit

private actor PreviewTransport: HTTPTransport {
    let image: Data
    private(set) var urls: [URL] = []
    init(image: Data) { self.image = image }
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        urls.append(request.url!)
        return (image, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!)
    }
    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) { throw NetworkError.invalidResponse }
}

@Test("PREVIEW-001/002/003 low-res preview cannot replace original saving URL or pixel dimensions")
func previewAndOriginalAreSeparated() async throws {
    let context = try #require(CGContext(data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 6400,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    let original = ImageCandidate(url: URL(string: "https://p3.douyinpic.com/original.jpg")!, sourceField: "origin_image", isOriginal: true)
    let thumb = ImageCandidate(url: URL(string: "https://p3.douyinpic.com/thumb.jpg")!, width: 480, sourceField: "display_image")
    let transport = PreviewTransport(image: data as Data)
    let downloader = ImageDownloader(client: HTTPClient(transport: transport))
    let preview = try await downloader.download(candidates: [original, thumb], platform: .douyin, purpose: .preview)
    #expect(preview.value.width == 480)
    #expect(preview.candidate.url == thumb.url)
    #expect(ImageCandidatePolicy.saveable([preview.candidate], platform: .douyin).isEmpty)
    let saved = try await downloader.download(candidates: [original, thumb], platform: .douyin, purpose: .save)
    #expect(saved.candidate.url == original.url)
    #expect(saved.value.data == data as Data)
    #expect(saved.value.width == 1600)
    #expect(await transport.urls == [thumb.url, original.url])
}

@Test("PREVIEW-004 ten assets alone issue no requests and cache is bounded")
func previewCacheBoundedAndLazy() async {
    let cache = ImageResolutionCache(capacity: 3)
    let assets = (0..<10).map { ImageAsset(id: "\($0)", index: $0) }
    let transport = PreviewTransport(image: Data())
    _ = ImageDownloader(client: HTTPClient(transport: transport))
    #expect(await transport.urls.isEmpty)
    for asset in assets {
        let url = URL(string: "https://p3.douyinpic.com/\(asset.id)")!
        await cache.insert(.init(data: Data([1]), contentType: "image/jpeg", sourceURL: url, candidate: .init(url: url, sourceField: "preview")), for: asset)
    }
    #expect(await cache.value(for: assets[0]) == nil)
    #expect(await cache.value(for: assets[9]) != nil)
}

@Test("preview cache cannot reuse an image index belonging to a previous work")
func previewCacheChecksResourceIdentity() async {
    let cache = ImageResolutionCache()
    let a = ImageCandidate(url: URL(string: "https://p3.douyinpic.com/work-a.jpg")!, sourceField: "origin_image")
    let b = ImageCandidate(url: URL(string: "https://p3.douyinpic.com/work-b.jpg")!, sourceField: "origin_image")
    let old = ImageAsset(id: "douyin-image-0", index: 0, candidates: [a])
    let current = ImageAsset(id: old.id, index: 0, candidates: [b])
    await cache.insert(.init(data: Data([1]), contentType: "image/jpeg", sourceURL: a.url, candidate: a), for: old)
    #expect(await cache.value(for: current) == nil)
}
