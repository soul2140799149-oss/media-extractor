import Foundation

public struct DouyinProvider: MediaProvider {
    public let platform: Platform = .douyin
    private let resolver: RedirectResolver
    private let parser = DouyinHTMLParser()
    private let mapper = DouyinMapper()
    private let motionFallback: (any DouyinMotionFallback)?
    private let allowsSlidesExperiment: Bool

    public init(client: HTTPClient, motionFallback: (any DouyinMotionFallback)? = nil, allowsSlidesExperiment: Bool = false) {
        self.resolver = RedirectResolver(client: client)
        self.motionFallback = motionFallback
        self.allowsSlidesExperiment = allowsSlidesExperiment
    }

    public func canHandle(_ url: URL) -> Bool {
        (try? PlatformRouter().identify(url)) == .douyin
    }

    public func parse(sourceText: String, sourceURL: URL, requestID suppliedRequestID: String? = nil) async throws -> MediaResult {
        do {
            let recorder = ParseTraceRecorder(requestID: suppliedRequestID ?? UUID().uuidString)
            let requestID = recorder.requestID
            func loadPage(_ url: URL, referer: URL, phase: String, bypassCache: Bool = false) async throws -> HTTPResponse {
                var headers = HTTPClient.defaultHeaders(referer: referer, purpose: .page)
                if bypassCache {
                    headers["Cache-Control"] = "no-cache"
                    headers["Pragma"] = "no-cache"
                }
                return try await resolver.resolve(
                    url,
                    platform: .douyin,
                    headers: headers,
                    cacheMode: bypassCache ? .reloadIgnoringCache : .standard,
                    trace: NetworkTraceContext(
                        requestID: requestID,
                        phase: phase,
                        recorder: recorder
                    )
                )
            }

            var response = try await loadPage(
                sourceURL,
                referer: URL(string: "https://www.douyin.com/")!,
                phase: "page"
            )
            var page = parser.parse(html: response.text(), pageURL: response.finalURL)
            let initialPageAttempts = await recorder.snapshot().filter { $0.phase == "page" }.count
            if page.stateCount == 0, initialPageAttempts < 3 {
                try await Task.sleep(nanoseconds: 350_000_000)
                response = try await loadPage(
                    response.finalURL,
                    referer: response.finalURL,
                    phase: "page_state_refresh",
                    bypassCache: true
                )
                page = parser.parse(html: response.text(), pageURL: response.finalURL)
            }
            if page.stateCount == 0,
               let slideID = DouyinHTMLParser.shareSlideID(from: response.finalURL),
               let alternate = URL(string: "https://www.iesdouyin.com/share/note/\(slideID)/") {
                response = try await loadPage(
                    alternate,
                    referer: response.finalURL,
                    phase: "alternate_page"
                )
                page = parser.parse(html: response.text(), pageURL: response.finalURL)
                let alternateAttempts = await recorder.snapshot().filter { $0.phase == "alternate_page" }.count
                if page.stateCount == 0, alternateAttempts < 3 {
                    try await Task.sleep(nanoseconds: 350_000_000)
                    response = try await loadPage(
                        response.finalURL,
                        referer: response.finalURL,
                        phase: "alternate_state_refresh",
                        bypassCache: true
                    )
                    page = parser.parse(html: response.text(), pageURL: response.finalURL)
                }
            }
            var result = try mapper.map(page: page, sourceURL: sourceURL, response: response)
            if DouyinMotionEnrichment.shouldAttempt(result), let motionFallback {
                do {
                    let snapshot = try await motionFallback.fetch(workID: result.metadata["contentID"]!, imageCount: result.images.count)
                    result = DouyinMotionEnrichment.merge(snapshot, into: result)
                } catch {
                    try Task.checkCancellation()
                    result.metadata["liveWebFallback"] = "unavailable_static_preserved"
                    LiveDebugStore.shared.record(workID: result.metadata["contentID"] ?? "", name: "dy_web_error", value: ["error": TraceSanitizer.safeReason(error)])
                }
            }
            if allowsSlidesExperiment, let endpoint = DouyinSlidesMotion.endpoint(for: result) {
                do {
                    let supplemental = try await resolver.resolve(
                        endpoint, platform: .douyin,
                        headers: HTTPClient.defaultHeaders(referer: response.finalURL, purpose: .page),
                        retryPolicy: .init(maximumAttempts: 1),
                        trace: NetworkTraceContext(requestID: requestID, phase: "live_slides", recorder: recorder)
                    )
                    result.images = try DouyinSlidesMotion.merge(
                        supplemental.body, into: result.images, referer: response.finalURL,
                        expectedContentID: result.metadata["contentID"]
                    )
                    result.metadata["liveSlidesSupplement"] = "completed"
                } catch {
                    try Task.checkCancellation()
                    result.metadata["liveSlidesSupplement"] = "unavailable_static_preserved"
                }
            }
            result.debug.requestID = requestID
            result.debug.attempts = await recorder.snapshot()
            return result
        } catch {
            throw ProviderParsing.mapNetworkError(error)
        }
    }

    public func parseWebSnapshot(
        html: String,
        sourceURL: URL,
        resolvedURL: URL
    ) throws -> MediaResult {
        let page = parser.parse(html: html, pageURL: resolvedURL)
        let response = HTTPResponse(
            finalURL: resolvedURL,
            statusCode: 200,
            headers: ["Content-Type": "text/html"],
            body: Data(html.utf8)
        )
        return try mapper.map(page: page, sourceURL: sourceURL, response: response)
    }
}
