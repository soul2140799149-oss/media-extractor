import Foundation

public enum URLPurpose: String, Codable, Hashable, Sendable {
    case page
    case image
    case video
    case download
}

public struct URLSafetyPolicy: Sendable {
    public static let mediaRoots: [Platform: Set<String>] = [
        .douyin: [
            "douyin.com", "aweme.snssdk.com", "douyinpic.com", "douyinvod.com",
            "idouyinvod.com", "douyincdn.com", "zjcdn.com",
        ],
        .xiaohongshu: ["xhscdn.com", "rednotecdn.com", "xiaohongshu.com"],
        .twitter: ["video.twimg.com", "pbs.twimg.com"],
    ]
    public static let twitterAPIHosts: Set<String> = ["api.x.com", "cdn.syndication.twimg.com", "x.com", "abs.twimg.com"]

    private let router: PlatformRouter

    public init(router: PlatformRouter = .init()) {
        self.router = router
    }

    public func validate(
        _ input: URL,
        purpose: URLPurpose,
        platform: Platform? = nil
    ) throws -> URL {
        guard var components = URLComponents(url: input, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !PlatformRouter.normalizedHost(input).isEmpty
        else {
            throw MediaError.invalidURL("只允许带有效域名的 http 或 https 链接。")
        }
        guard components.user == nil, components.password == nil else {
            throw MediaError.invalidURL("链接中不能包含用户名或密码。")
        }
        guard components.port == nil || components.port == 80 || components.port == 443 else {
            throw MediaError.invalidURL("链接使用了不允许的端口。")
        }

        let host = PlatformRouter.normalizedHost(input)
        if purpose == .page {
            let isTwitterAPIPath = platform == .twitter && (
                (host == "cdn.syndication.twimg.com" && components.path == "/tweet-result")
                || (host == "api.x.com" && components.path == "/1.1/guest/activate.json")
                || (host == "x.com" && components.path == "/")
                || (host == "abs.twimg.com" && components.path.lowercased().hasSuffix(".js"))
                || (host == "x.com" && components.path.hasPrefix("/i/api/graphql/")
                    && components.path.hasSuffix("/TweetResultByRestId"))
            )
            if isTwitterAPIPath {
                components.scheme = scheme
                components.fragment = nil
                guard let clean = components.url else { throw MediaError.invalidURL("X API URL 无效。") }
                return clean
            }
            let identified = try router.identify(input)
            if let platform, identified != platform {
                throw MediaError.redirectFailed("分享链接跳转到了其他平台或非预期域名。")
            }
            if identified == .twitter, !Self.isTwitterStatusURL(input) {
                throw MediaError.invalidURL("只支持 X/Twitter 的公开帖子链接。")
            }
            if identified == .xiaohongshu,
               let fragment = components.fragment,
               let token = Self.securityToken(from: fragment),
               !Self.hasSecurityToken(components.queryItems ?? []) {
                var items = components.queryItems ?? []
                items.append(URLQueryItem(name: token.name, value: token.value))
                components.queryItems = items
            }
        } else {
            guard let platform,
                  let roots = Self.mediaRoots[platform],
                  PlatformRouter.hostMatches(host, roots: roots)
            else {
                throw MediaError.invalidURL("媒体地址不属于允许的官方 CDN。")
            }
        }
        components.scheme = scheme
        components.fragment = nil
        guard let clean = components.url else {
            throw MediaError.invalidURL("链接格式无效。")
        }
        return clean
    }

    public func redirectTarget(
        currentURL: URL,
        location: String,
        purpose: URLPurpose,
        platform: Platform?
    ) throws -> URL {
        guard !location.isEmpty,
              let target = URL(string: location, relativeTo: currentURL)?.absoluteURL
        else {
            throw MediaError.redirectFailed("远程服务器返回了无效重定向。")
        }
        let carried = platform == .xiaohongshu
            ? Self.carryXiaohongshuSecurityToken(from: currentURL, to: target)
            : target
        return try validate(carried, purpose: purpose, platform: platform)
    }

    public static func xiaohongshuRedirectPathTarget(_ input: URL) -> URL? {
        guard PlatformRouter.hostMatches(PlatformRouter.normalizedHost(input), roots: PlatformRouter.xiaohongshuPageRoots),
              input.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "404",
              let components = URLComponents(url: input, resolvingAgainstBaseURL: false),
              let raw = components.queryItems?.first(where: { $0.name.lowercased() == "redirectpath" })?.value,
              !raw.isEmpty
        else { return nil }
        // URLComponents has already decoded the redirectPath query value once.
        // Decoding it again can corrupt an encoded xsec token or nested query.
        return URL(string: raw, relativeTo: input)?.absoluteURL
    }

    public static func isXiaohongshuShortlink(_ url: URL) -> Bool {
        let host = PlatformRouter.normalizedHost(url)
        let roots: Set<String> = ["xhslink.com", "xhslink.cn"]
        return PlatformRouter.hostMatches(host, roots: roots) && !url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty
    }

    public static func isTwitterStatusURL(_ url: URL) -> Bool {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 3,
           parts[1].lowercased() == "status",
           !parts[0].isEmpty,
           parts[2].allSatisfy({ $0.isNumber }) { return true }
        return parts.count >= 4
            && parts[0].lowercased() == "i"
            && parts[1].lowercased() == "web"
            && parts[2].lowercased() == "status"
            && parts[3].allSatisfy { $0.isNumber }
    }

    private static func carryXiaohongshuSecurityToken(from source: URL, to target: URL) -> URL {
        guard var targetComponents = URLComponents(url: target, resolvingAgainstBaseURL: false),
              !hasSecurityToken(targetComponents.queryItems ?? []),
              let sourceComponents = URLComponents(url: source, resolvingAgainstBaseURL: false),
              let sourceNoteID = xiaohongshuNoteID(source),
              sourceNoteID == xiaohongshuNoteID(target)
        else { return target }

        // Copy the original percent-encoded xsec items byte-for-byte. Rebuilding
        // them through URLQueryItem would re-encode token padding such as "=".
        let contextualItems = rawQueryItems(sourceComponents.percentEncodedQuery).filter {
            let name = ($0.split(separator: "=", maxSplits: 1).first.map(String.init) ?? "")
                .removingPercentEncoding?.lowercased()
            return name == "xsec_token" || name == "xsec_source"
        }
        if !contextualItems.isEmpty {
            var existing = targetComponents.percentEncodedQuery.map { [$0] } ?? []
            existing.append(contentsOf: contextualItems)
            targetComponents.percentEncodedQuery = existing.joined(separator: "&")
            return targetComponents.url ?? target
        }

        guard let fragmentToken = sourceComponents.fragment.flatMap(securityToken(from:)) else { return target }
        var items = targetComponents.queryItems ?? []
        items.append(fragmentToken)
        targetComponents.queryItems = items
        return targetComponents.url ?? target
    }

    private static func rawQueryItems(_ percentEncodedQuery: String?) -> [String] {
        guard let percentEncodedQuery, !percentEncodedQuery.isEmpty else { return [] }
        return percentEncodedQuery.split(separator: "&", omittingEmptySubsequences: false).map(String.init)
    }

    private static func xiaohongshuNoteID(_ url: URL) -> String? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.count >= 2, ["explore", "note"].contains(parts[0].lowercased()) { return parts[1] }
        if parts.count >= 3, parts[0].lowercased() == "discovery", parts[1].lowercased() == "item" { return parts[2] }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.caseInsensitiveCompare("noteId") == .orderedSame }?.value
    }

    private static func securityToken(from fragment: String) -> URLQueryItem? {
        let query = fragment.split(separator: "?", maxSplits: 1).last.map(String.init) ?? fragment
        var components = URLComponents()
        components.query = query.trimmingCharacters(in: CharacterSet(charactersIn: "#?"))
        return components.queryItems?.first { $0.name.lowercased() == "xsec_token" }
    }

    private static func hasSecurityToken(_ items: [URLQueryItem]) -> Bool {
        items.contains { $0.name.lowercased() == "xsec_token" }
    }
}
