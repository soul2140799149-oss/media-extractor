import Foundation
import Combine

@MainActor
public final class AppEnvironment: ObservableObject {
    public let diagnosticBuffer: ColdLaunchDiagnosticBuffer
    public let httpClient: HTTPClient
    public let extractor: MediaExtractor
    public let imageDownloader: ImageDownloader
    public let videoDownloader: VideoDownloader
    public let photoSaver: PhotoLibrarySaver
    public let liveImageSaver: LivePhotoImageSaver
    public let douyinProvider: DouyinProvider
    public let xiaohongshuProvider: XiaohongshuProvider

    public init() {
        let diagnosticBuffer = ColdLaunchDiagnosticBuffer(maximumEvents: 100)
        let client = HTTPClient(diagnosticBuffer: diagnosticBuffer)
        let douyin = DouyinProvider(client: client, motionFallback: DouyinMotionWebFallback())
        let xiaohongshu = XiaohongshuProvider(client: client)
        self.diagnosticBuffer = diagnosticBuffer
        self.httpClient = client
        self.douyinProvider = douyin
        self.xiaohongshuProvider = xiaohongshu
        self.extractor = MediaExtractor(registry: ParserRegistry(providers: [douyin, xiaohongshu]))
        self.imageDownloader = ImageDownloader(client: client)
        let videoDownloader = VideoDownloader(client: client)
        self.videoDownloader = videoDownloader
        let photoSaver = PhotoLibrarySaver()
        self.photoSaver = photoSaver
        self.liveImageSaver = LivePhotoImageSaver(downloader: videoDownloader, library: photoSaver, diagnostics: diagnosticBuffer)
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
        }
        result.addCandidateCookies(snapshot.cookies, bridge: WebCookieBridge())
        result.debug.parserPath += "+wkwebview"
        return result
    }

    public func recordMotionCandidates(_ result: MediaResult) {
        for image in result.images {
            diagnosticBuffer.record(.init(event: "motion_phase1",
                note: "platform=\(result.platform.rawValue),sourceIndex=\(image.sourceIndex ?? image.index),still=\(image.candidates.isEmpty ? "NONE" : "OK"),livePhoto=\(image.livePhotoHint == true),motion=\(image.motion == nil ? "NONE" : "FOUND"),count=\(image.motion?.candidates.count ?? 0),host=\(image.motionURL?.host ?? "none")"))
        }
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
            if var motion = images[imageIndex].motion {
                for candidateIndex in motion.candidates.indices {
                    let headers = bridge.requestHeaders(cookies: cookies, for: motion.candidates[candidateIndex].url)
                    motion.candidates[candidateIndex].headers.merge(headers) { _, new in new }
                }
                images[imageIndex].motion = motion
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
    }
}
