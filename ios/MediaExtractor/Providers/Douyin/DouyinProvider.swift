import Foundation

public struct DouyinProvider: MediaProvider {
    public let platform: Platform = .douyin
    private let resolver: RedirectResolver
    private let parser = DouyinHTMLParser()
    private let mapper = DouyinMapper()

    public init(client: HTTPClient) {
        self.resolver = RedirectResolver(client: client)
    }

    public func canHandle(_ url: URL) -> Bool {
        (try? PlatformRouter().identify(url)) == .douyin
    }

    public func parse(sourceText: String, sourceURL: URL) async throws -> MediaResult {
        do {
            var response = try await resolver.resolve(
                sourceURL,
                platform: .douyin,
                headers: HTTPClient.defaultHeaders(
                    referer: URL(string: "https://www.douyin.com/"),
                    purpose: .page
                )
            )
            var page = parser.parse(html: response.text(), pageURL: response.finalURL)
            if page.stateCount == 0,
               let slideID = DouyinHTMLParser.shareSlideID(from: response.finalURL),
               let alternate = URL(string: "https://www.iesdouyin.com/share/note/\(slideID)/") {
                response = try await resolver.resolve(
                    alternate,
                    platform: .douyin,
                    headers: HTTPClient.defaultHeaders(referer: response.finalURL, purpose: .page)
                )
                page = parser.parse(html: response.text(), pageURL: response.finalURL)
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
