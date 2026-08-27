import Foundation
import Combine

@MainActor
public final class AppEnvironment: ObservableObject {
    public let httpClient: HTTPClient
    public let extractor: MediaExtractor
    public let imageDownloader: ImageDownloader
    public let videoDownloader: VideoDownloader
    public let photoSaver: PhotoLibrarySaver
    public let livePhotoAssembler: AppleLivePhotoAssembler
    public let douyinProvider: DouyinProvider
    public let xiaohongshuProvider: XiaohongshuProvider
    public let xVideoProvider: XVideoProvider

    public init() {
        let client = HTTPClient()
        let douyin = DouyinProvider(client: client)
        let xiaohongshu = XiaohongshuProvider(client: client)
        let xVideo = XVideoProvider(client: client)
        self.httpClient = client
        self.douyinProvider = douyin
        self.xiaohongshuProvider = xiaohongshu
        self.xVideoProvider = xVideo
        self.extractor = MediaExtractor(registry: ParserRegistry(providers: [douyin, xiaohongshu, xVideo]))
        self.imageDownloader = ImageDownloader(client: client)
        self.videoDownloader = VideoDownloader(client: client)
        self.photoSaver = PhotoLibrarySaver()
        self.livePhotoAssembler = AppleLivePhotoAssembler()
    }

    public func parseWebSnapshot(
        _ snapshot: WebPageSnapshot,
        platform: Platform
    ) throws -> MediaResult {
        var result: MediaResult
        switch platform {
        case .douyin:
            result = try douyinProvider.parseWebSnapshot(
                html: snapshot.html,
                sourceURL: snapshot.sourceURL,
                resolvedURL: snapshot.resolvedURL
            )
        case .xiaohongshu:
            result = try xiaohongshuProvider.parseWebSnapshot(
                html: snapshot.html,
                sourceURL: snapshot.sourceURL,
                resolvedURL: snapshot.resolvedURL,
                initialStateJSON: snapshot.initialStateJSON
            )
        case .twitter:
            result = try xVideoProvider.parseWebSnapshot(
                html: snapshot.html,
                sourceURL: snapshot.sourceURL,
                resolvedURL: snapshot.resolvedURL,
                resourceURLs: snapshot.resourceURLs
            )
        }
        result.addCandidateCookies(snapshot.cookies, bridge: WebCookieBridge())
        result.debug.parserPath += "+wkwebview"
        return result
    }
}

private extension MediaResult {
    mutating func addCandidateCookies(_ cookies: [HTTPCookie], bridge: WebCookieBridge) {
        for imageIndex in images.indices {
            for candidateIndex in images[imageIndex].candidates.indices {
                let headers = bridge.requestHeaders(
                    cookies: cookies,
                    for: images[imageIndex].candidates[candidateIndex].url
                )
                images[imageIndex].candidates[candidateIndex].headers.merge(headers) { _, new in new }
            }
            for candidateIndex in images[imageIndex].livePhotoVideoCandidates.indices {
                let headers = bridge.requestHeaders(
                    cookies: cookies,
                    for: images[imageIndex].livePhotoVideoCandidates[candidateIndex].url
                )
                images[imageIndex].livePhotoVideoCandidates[candidateIndex].headers.merge(headers) { _, new in new }
            }
        }
        for videoIndex in videos.indices {
            for candidateIndex in videos[videoIndex].variants.indices {
                let headers = bridge.requestHeaders(cookies: cookies, for: videos[videoIndex].variants[candidateIndex].url)
                videos[videoIndex].variants[candidateIndex].headers.merge(headers) { _, new in new }
            }
            for candidateIndex in videos[videoIndex].downloadVariants.indices {
                let headers = bridge.requestHeaders(cookies: cookies, for: videos[videoIndex].downloadVariants[candidateIndex].url)
                videos[videoIndex].downloadVariants[candidateIndex].headers.merge(headers) { _, new in new }
            }
            for candidateIndex in videos[videoIndex].posterCandidates.indices {
                let headers = bridge.requestHeaders(cookies: cookies, for: videos[videoIndex].posterCandidates[candidateIndex].url)
                videos[videoIndex].posterCandidates[candidateIndex].headers.merge(headers) { _, new in new }
            }
        }
        livePhotos = images.compactMap { image in
            guard !image.livePhotoVideoCandidates.isEmpty else { return nil }
            return LivePhotoAsset(
                id: "\(platform.rawValue)-live-\(image.index)",
                imageIndex: image.index,
                platform: platform,
                resourceID: image.resourceID,
                imageCandidates: image.candidates,
                videoCandidates: image.livePhotoVideoCandidates
            )
        }
    }
}
