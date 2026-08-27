import Foundation
import Testing
@testable import MediaExtractorKit

@Test func photoNormalizerUsesImageIOTypeInsteadOfHeadersOrURLSuffix() throws {
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    let candidate = ImageCandidate(
        url: URL(string: "https://example.com/no-extension")!,
        sourceField: "fixture",
        isOriginal: true
    )
    let image = DownloadedImage(
        data: png,
        contentType: "application/octet-stream",
        sourceURL: candidate.url,
        candidate: candidate
    )
    let normalizer = PhotoSaveNormalizer()
    let resource = try normalizer.normalize(image, index: 0)
    defer { normalizer.cleanup(resource) }
    #expect(resource.actualUTI == "public.png")
    #expect(resource.width == 1)
    #expect(resource.height == 1)
    #expect(resource.fileURL.pathExtension == "png")
    #expect(resource.transcodedToJPEG == false)
}

@Test func photoNormalizerCanForceFullResolutionJPEGFallback() throws {
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    let candidate = ImageCandidate(url: URL(string: "https://example.com/a.webp")!, sourceField: "fixture")
    let normalizer = PhotoSaveNormalizer()
    let resource = try normalizer.normalize(
        DownloadedImage(data: png, contentType: "image/webp", sourceURL: candidate.url, candidate: candidate),
        index: 1,
        forceJPEG: true
    )
    defer { normalizer.cleanup(resource) }
    #expect(resource.actualUTI == "public.jpeg")
    #expect(resource.fileURL.pathExtension == "jpg")
    #expect(resource.transcodedToJPEG)
    _ = try MediaValidator().validateImage(data: Data(contentsOf: resource.fileURL), contentType: "image/jpeg")
}
