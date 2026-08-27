import Foundation

enum XAPIConfiguration {
    static let homeURL = URL(string: "https://x.com/")!
    static let guestActivationURL = URL(string: "https://api.x.com/1.1/guest/activate.json")!
    static let graphQLBaseURL = URL(string: "https://x.com/i/api/graphql/")!
    static let googlebotUserAgent = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"

    // Public credential embedded by the X web client. It is not a user secret and must never be traced.
    static let webAuthorizationCredential = "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA"

    static let legacyFeatures: [String: Bool] = [
        "creator_subscriptions_tweet_preview_api_enabled": true,
        "tweetypie_unmention_optimization_enabled": true,
        "responsive_web_edit_tweet_api_enabled": true,
        "graphql_is_translatable_rweb_tweet_is_translatable_enabled": true,
        "view_counts_everywhere_api_enabled": true,
        "longform_notetweets_consumption_enabled": true,
        "responsive_web_twitter_article_tweet_consumption_enabled": false,
        "tweet_awards_web_tipping_enabled": false,
        "freedom_of_speech_not_reach_fetch_enabled": true,
        "standardized_nudges_misinfo": true,
        "tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled": true,
        "longform_notetweets_rich_text_read_enabled": true,
        "longform_notetweets_inline_media_enabled": true,
        "responsive_web_graphql_exclude_directive_enabled": true,
        "verified_phone_label_enabled": false,
        "responsive_web_media_download_video_enabled": false,
        "responsive_web_graphql_skip_user_profile_image_extensions_enabled": false,
        "responsive_web_graphql_timeline_navigation_enabled": true,
        "responsive_web_enhance_cards_enabled": false,
    ]

    static func authorizationHeaders(guestToken: String? = nil, csrfToken: String? = nil) -> [String: String] {
        var headers = [
            "Authorization": "Bearer \(webAuthorizationCredential)",
            "Accept": "application/json,text/plain,*/*",
            "Content-Type": "application/json",
            "User-Agent": HTTPClient.mobileSafariUserAgent,
            "Referer": "https://x.com/",
            "x-twitter-active-user": "yes",
            "x-twitter-client-language": "en",
        ]
        if let guestToken { headers["x-guest-token"] = guestToken }
        if let csrfToken {
            headers["x-csrf-token"] = csrfToken
            headers["Cookie"] = "ct0=\(csrfToken)" + (guestToken.map { "; gt=\($0)" } ?? "")
        }
        headers["Sec-Fetch-Dest"] = "empty"
        headers["Sec-Fetch-Mode"] = "cors"
        headers["Sec-Fetch-Site"] = "same-origin"
        return headers
    }

    static func graphQLURL(postID: String, queryInfo: XGraphQLQueryInfo) throws -> URL {
        let variables: [String: Any] = [
            "tweetId": postID,
            "withCommunity": false,
            "includePromotedContent": false,
            "withVoice": false,
        ]
        let features = queryInfo.featureSwitches.reduce(into: [String: Bool]()) {
            $0[$1] = queryInfo.featureValues[$1] ?? true
        }
        let toggles = XQueryInfoResolver.fieldToggleValues(for: queryInfo.fieldToggles)
        guard var components = URLComponents(
            url: graphQLBaseURL
                .appendingPathComponent(queryInfo.queryId)
                .appendingPathComponent("TweetResultByRestId"),
            resolvingAgainstBaseURL: false
        ) else { throw MediaError.invalidURL("无法创建 X GraphQL URL。") }
        components.queryItems = [
            URLQueryItem(name: "variables", value: try jsonString(variables)),
            URLQueryItem(name: "features", value: try jsonString(features)),
            URLQueryItem(name: "fieldToggles", value: try jsonString(toggles)),
        ]
        guard let url = components.url else { throw MediaError.invalidURL("无法创建 X GraphQL URL。") }
        return url
    }

    private static func jsonString(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard let value = String(data: data, encoding: .utf8) else {
            throw MediaError.parse("无法编码 X GraphQL 参数。")
        }
        return value
    }
}

struct XGraphQLParsedTweet {
    var payload: [String: Any]
    var typeName: String
    var directCardURLs: [URL]
    var vmapURLs: [URL]
}

enum XGraphQLParser {
    static func parse(_ data: Data) throws -> XGraphQLParsedTweet {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaError.parse("X GraphQL 返回的 JSON 顶层结构无效。")
        }
        if let errors = root["errors"] as? [[String: Any]], !errors.isEmpty {
            let messages = errors.compactMap { cleanString($0["message"]) }
            throw MediaError.parse("X GraphQL 返回错误：\(messages.joined(separator: "; ").prefix(240))")
        }
        guard let dataObject = root["data"] as? [String: Any],
              let tweetResult = dataObject["tweetResult"] as? [String: Any],
              let rawResult = tweetResult["result"] as? [String: Any]
        else { throw MediaError.parse("X GraphQL 响应缺少 data.tweetResult.result。") }

        let outerType = cleanString(rawResult["__typename"]) ?? "unknown"
        let result = try unwrapTweet(rawResult)
        guard var legacy = result["legacy"] as? [String: Any] else {
            throw MediaError.parse("X GraphQL Tweet 缺少 legacy 数据。")
        }
        if let user = (((result["core"] as? [String: Any])?["user_results"] as? [String: Any])?["result"] as? [String: Any])?["legacy"] as? [String: Any] {
            legacy["user"] = user
        }
        if let quoted = ((result["quoted_status_result"] as? [String: Any])?["result"] as? [String: Any]),
           let normalized = try? normalizedNestedTweet(quoted, depth: 1) {
            legacy["quoted_tweet"] = normalized
        }
        if let retweeted = ((legacy["retweeted_status_result"] as? [String: Any])?["result"] as? [String: Any]),
           let normalized = try? normalizedNestedTweet(retweeted, depth: 1) {
            legacy["retweeted_tweet"] = normalized
        }

        let card = (result["card"] as? [String: Any])?["legacy"] as? [String: Any]
            ?? legacy["card"] as? [String: Any]
        if let card { legacy["card"] = card }
        let cardURLs = collectCardURLs(result)
        let direct = cardURLs.filter { ["mp4", "m3u8"].contains($0.pathExtension.lowercased()) }
        let vmaps = cardURLs.filter {
            let value = $0.absoluteString.lowercased()
            return PlatformRouter.hostMatches(PlatformRouter.normalizedHost($0), roots: ["video.twimg.com"])
                && (value.contains("vmap") || $0.pathExtension.lowercased() == "xml")
        }
        return XGraphQLParsedTweet(
            payload: legacy,
            typeName: cleanString(result["__typename"]) ?? outerType,
            directCardURLs: unique(direct),
            vmapURLs: unique(vmaps)
        )
    }

    private static func unwrapTweet(_ value: [String: Any]) throws -> [String: Any] {
        let typeName = cleanString(value["__typename"]) ?? ""
        if typeName == "TweetWithVisibilityResults", let tweet = value["tweet"] as? [String: Any] {
            return try unwrapTweet(tweet)
        }
        if typeName == "TweetUnavailable" {
            throw MediaError.parse("X 帖子不可用：\(cleanString(value["reason"]) ?? "unknown")")
        }
        if typeName == "TweetTombstone" || value["tombstone"] != nil {
            let text = ((((value["tombstone"] as? [String: Any])?["text"] as? [String: Any])?["text"]) as? String)
            throw MediaError.parse("X 帖子不可用：\(text ?? "tombstone")")
        }
        guard typeName.isEmpty || typeName == "Tweet" else {
            throw MediaError.parse("X GraphQL 返回未知类型：\(typeName)")
        }
        return value
    }

    private static func normalizedNestedTweet(_ value: [String: Any], depth: Int) throws -> [String: Any] {
        let result = try unwrapTweet(value)
        var legacy = result["legacy"] as? [String: Any] ?? [:]
        if let card = (result["card"] as? [String: Any])?["legacy"] as? [String: Any] {
            legacy["card"] = card
        }
        if depth < 2,
           let quoted = ((result["quoted_status_result"] as? [String: Any])?["result"] as? [String: Any]),
           let normalized = try? normalizedNestedTweet(quoted, depth: depth + 1) {
            legacy["quoted_tweet"] = normalized
        }
        if depth < 2,
           let retweeted = ((legacy["retweeted_status_result"] as? [String: Any])?["result"] as? [String: Any]),
           let normalized = try? normalizedNestedTweet(retweeted, depth: depth + 1) {
            legacy["retweeted_tweet"] = normalized
        }
        return legacy
    }

    private static func collectCardURLs(_ card: [String: Any]) -> [URL] {
        var strings: [String] = []
        func visit(_ value: Any, depth: Int) {
            guard depth <= 12 else { return }
            if let text = value as? String {
                strings.append(text)
                if let data = text.data(using: .utf8),
                   let nested = try? JSONSerialization.jsonObject(with: data) {
                    visit(nested, depth: depth + 1)
                }
            } else if let dictionary = value as? [String: Any] {
                for child in dictionary.values { visit(child, depth: depth + 1) }
            } else if let array = value as? [Any] {
                for child in array { visit(child, depth: depth + 1) }
            }
        }
        visit(card, depth: 0)
        return strings.compactMap { raw in
            let decoded = raw.replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "\\/", with: "/")
            return URL(string: decoded.removingPercentEncoding ?? decoded)
        }.filter {
            let host = PlatformRouter.normalizedHost($0)
            return PlatformRouter.hostMatches(host, roots: ["video.twimg.com"])
        }
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    private static func cleanString(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
