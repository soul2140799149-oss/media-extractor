import Foundation

public struct PlatformRouter: Sendable {
    public static let douyinPageRoots: Set<String> = ["douyin.com", "iesdouyin.com"]
    public static let xiaohongshuPageRoots: Set<String> = [
        "xhslink.com", "xhslink.cn", "xiaohongshu.com", "rednote.com",
    ]
    public static let twitterPageHosts: Set<String> = [
        "x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com",
    ]

    public init() {}

    public func identify(_ url: URL) throws -> Platform {
        let host = Self.normalizedHost(url)
        if host == "v.douyin.com" || Self.hostMatches(host, roots: Self.douyinPageRoots) {
            return .douyin
        }
        if Self.hostMatches(host, roots: Self.xiaohongshuPageRoots) {
            return .xiaohongshu
        }
        if Self.twitterPageHosts.contains(host) {
            return .twitter
        }
        throw MediaError.unsupportedURL
    }

    public func route(_ url: URL, registry: ParserRegistry) throws -> any MediaProvider {
        let platform = try identify(url)
        guard let provider = registry.provider(for: platform), provider.canHandle(url) else {
            throw MediaError.unsupportedURL
        }
        return provider
    }

    public static func normalizedHost(_ url: URL) -> String {
        (url.host(percentEncoded: false) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
    }

    public static func hostMatches(_ host: String, roots: Set<String>) -> Bool {
        roots.contains { root in host == root || host.hasSuffix("." + root) }
    }
}
