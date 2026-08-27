import Foundation

public struct XiaohongshuProvider: MediaProvider {
    public let platform: Platform = .xiaohongshu
    private let resolver: RedirectResolver
    private let parser = XiaohongshuHTMLParser()
    private let mapper = XiaohongshuMapper()
    private let safetyPolicy = URLSafetyPolicy()

    public init(client: HTTPClient) {
        self.resolver = RedirectResolver(client: client)
    }

    public func canHandle(_ url: URL) -> Bool {
        (try? PlatformRouter().identify(url)) == .xiaohongshu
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
                    platform: .xiaohongshu,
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
                referer: URL(string: "https://www.xiaohongshu.com/")!,
                phase: "page"
            )
            var context = XHSContext(originalInputURL: sourceURL, redirectedURL: response.finalURL)
            var page = parser.parse(html: response.text(), pageURL: response.finalURL, context: context)
            var contextRefreshCount = 0

            if URLSafetyPolicy.isXiaohongshuShortlink(sourceURL), isContextFailure(page) {
                try await Task.sleep(nanoseconds: 350_000_000)
                response = try await loadPage(
                    sourceURL,
                    referer: URL(string: "https://www.xiaohongshu.com/")!,
                    phase: "context_refresh",
                    bypassCache: true
                )
                contextRefreshCount = 1
                context = XHSContext(originalInputURL: sourceURL, redirectedURL: response.finalURL)
                page = parser.parse(html: response.text(), pageURL: response.finalURL, context: context)
            } else if page.stateCount == 0 {
                try await Task.sleep(nanoseconds: 350_000_000)
                response = try await loadPage(
                    response.finalURL,
                    referer: response.finalURL,
                    phase: "page_state_refresh",
                    bypassCache: true
                )
                contextRefreshCount = 1
                context = XHSContext(originalInputURL: sourceURL, redirectedURL: response.finalURL)
                page = parser.parse(html: response.text(), pageURL: response.finalURL, context: context)
            }
            if URLSafetyPolicy.isXiaohongshuShortlink(sourceURL),
               URLSafetyPolicy.isXiaohongshuShortlink(response.finalURL),
               page.stateCount == 0 {
                let candidates = URLExtractor().extractURLs(from: response.text())
                guard let embedded = candidates.first(where: {
                    (try? PlatformRouter().identify($0)) == .xiaohongshu
                        && !URLSafetyPolicy.isXiaohongshuShortlink($0)
                }) else {
                    throw MediaError.redirectFailed("小红书短链接页面中没有找到有效笔记地址。")
                }
                let target = try safetyPolicy.redirectTarget(
                    currentURL: response.finalURL,
                    location: embedded.absoluteString,
                    purpose: .page,
                    platform: .xiaohongshu
                )
                response = try await loadPage(
                    target,
                    referer: response.finalURL,
                    phase: "embedded_note_page"
                )
                context = XHSContext(originalInputURL: sourceURL, redirectedURL: response.finalURL)
                page = parser.parse(html: response.text(), pageURL: response.finalURL, context: context)
                let embeddedAttempts = await recorder.snapshot().filter { $0.phase == "embedded_note_page" }.count
                if page.stateCount == 0, embeddedAttempts < 3 {
                    try await Task.sleep(nanoseconds: 350_000_000)
                    response = try await loadPage(
                        response.finalURL,
                        referer: response.finalURL,
                        phase: "embedded_state_refresh",
                        bypassCache: true
                    )
                    context = XHSContext(originalInputURL: sourceURL, redirectedURL: response.finalURL)
                    page = parser.parse(html: response.text(), pageURL: response.finalURL, context: context)
                }
            }
            if page.securityState != .none {
                throw MediaError.webFallbackRequired("小红书分享上下文已进入安全验证页，请使用浏览器回退正常完成验证后再解析。")
            }
            if page.targetNoteID == nil,
               !URLSafetyPolicy.isXiaohongshuShortlink(response.finalURL) {
                throw MediaError.parse("已确认是小红书链接，但没有从页面路径中取得笔记 ID。")
            }
            var result = try mapper.map(page: page, sourceURL: sourceURL, response: response)
            result.debug.requestID = requestID
            result.debug.attempts = await recorder.snapshot()
            result.metadata["xhsContextRefreshCount"] = String(contextRefreshCount)
            return result
        } catch {
            throw ProviderParsing.mapNetworkError(error)
        }
    }

    public func parseWebSnapshot(
        html: String,
        sourceURL: URL,
        resolvedURL: URL,
        initialStateJSON: String? = nil
    ) throws -> MediaResult {
        let context = XHSContext(originalInputURL: sourceURL, redirectedURL: resolvedURL)
        let stateHTML = initialStateJSON.map {
            html + "<script id=\"__INITIAL_STATE__\" type=\"application/json\">\($0)</script>"
        } ?? html
        let page = parser.parse(html: stateHTML, pageURL: resolvedURL, context: context)
        if page.securityState != .none {
            throw MediaError.webFallbackRequired("当前 WebKit 页面仍是小红书安全验证页；应用不会自动绕过验证。")
        }
        let response = HTTPResponse(
            finalURL: resolvedURL,
            statusCode: 200,
            headers: ["Content-Type": "text/html"],
            body: Data(stateHTML.utf8)
        )
        var result = try mapper.map(page: page, sourceURL: sourceURL, response: response)
        result.metadata["xhsWebKitUsed"] = "true"
        return result
    }

    private func isContextFailure(_ page: XiaohongshuParsedPage) -> Bool {
        page.securityState != .none || page.stateCount == 0 || page.note == nil
    }
}
