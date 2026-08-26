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

    public func parse(sourceText: String, sourceURL: URL) async throws -> MediaResult {
        do {
            var response = try await resolver.resolve(
                sourceURL,
                platform: .xiaohongshu,
                headers: HTTPClient.defaultHeaders(
                    referer: URL(string: "https://www.xiaohongshu.com/"),
                    purpose: .page
                )
            )
            var page = parser.parse(html: response.text(), pageURL: response.finalURL)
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
                response = try await resolver.resolve(
                    target,
                    platform: .xiaohongshu,
                    headers: HTTPClient.defaultHeaders(referer: response.finalURL, purpose: .page)
                )
                page = parser.parse(html: response.text(), pageURL: response.finalURL)
            }
            if page.targetNoteID == nil,
               !URLSafetyPolicy.isXiaohongshuShortlink(response.finalURL) {
                throw MediaError.parse("已确认是小红书链接，但没有从页面路径中取得笔记 ID。")
            }
            return try mapper.map(page: page, sourceURL: sourceURL, response: response)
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
