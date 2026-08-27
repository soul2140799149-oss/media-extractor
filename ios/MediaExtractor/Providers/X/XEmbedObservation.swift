import Foundation

public struct XEmbedObservation: @unchecked Sendable {
    public var sourceURL: URL
    public var resolvedURL: URL
    public var html: String
    public var resourceURLs: [URL]
    public var cookies: [HTTPCookie]
    public var navigationFinished: Bool
    public var videoElementCount: Int
    public var jsonPayloadCount: Int
    public var resourceMP4Count: Int
    public var resourceHLSCount: Int
    public var domURLCount: Int
    public var blobVideoFound: Bool

    public init(
        sourceURL: URL,
        resolvedURL: URL,
        html: String,
        resourceURLs: [URL],
        cookies: [HTTPCookie] = [],
        navigationFinished: Bool = true,
        videoElementCount: Int = 0,
        jsonPayloadCount: Int = 0,
        resourceMP4Count: Int = 0,
        resourceHLSCount: Int = 0,
        domURLCount: Int = 0,
        blobVideoFound: Bool = false
    ) {
        self.sourceURL = sourceURL
        self.resolvedURL = resolvedURL
        self.html = html
        self.resourceURLs = resourceURLs
        self.cookies = cookies
        self.navigationFinished = navigationFinished
        self.videoElementCount = videoElementCount
        self.jsonPayloadCount = jsonPayloadCount
        self.resourceMP4Count = resourceMP4Count
        self.resourceHLSCount = resourceHLSCount
        self.domURLCount = domURLCount
        self.blobVideoFound = blobVideoFound
    }

    public static func officialMediaURLs(from values: [String]) -> [URL] {
        var seen: Set<String> = []
        return values.compactMap { raw -> URL? in
            let decoded = raw
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "\\/", with: "/")
            guard let url = URL(string: decoded.removingPercentEncoding ?? decoded),
                  PlatformRouter.normalizedHost(url) == "video.twimg.com",
                  ["mp4", "m3u8"].contains(url.pathExtension.lowercased()),
                  seen.insert(url.absoluteString).inserted
            else { return nil }
            return url
        }
    }
}
