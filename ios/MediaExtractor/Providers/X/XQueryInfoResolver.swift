import Foundation

enum XGraphQLQuerySource: String, Sendable {
    case liveMainBundle
    case liveAPIChunk
    case liveOfficialChunk
    case fallbackConstant
}

struct XGraphQLQueryInfo: Sendable, Equatable {
    var queryId: String
    var featureSwitches: [String]
    var fieldToggles: [String]
    var source: XGraphQLQuerySource
    var featureValues: [String: Bool]
    var bundleURL: URL?
    var homeHTTPStatus: Int?
    var mainChunkURL: URL?
    var apiChunkURL: URL?

    var cacheKey: String {
        "TweetResultByRestId:\(bundleURL?.lastPathComponent ?? queryId)"
    }
}

actor XQueryInfoResolver {
    private struct CacheEntry: Sendable {
        var info: XGraphQLQueryInfo
        var expiresAt: Date
    }

    private let client: HTTPClient
    private var cache: CacheEntry?
    private let cacheLifetime: TimeInterval

    init(client: HTTPClient, cacheLifetime: TimeInterval = 45 * 60) {
        self.client = client
        self.cacheLifetime = min(max(cacheLifetime, 30 * 60), 60 * 60)
    }

    func resolve(
        requestID: String,
        recorder: ParseTraceRecorder,
        forceRefresh: Bool = false
    ) async throws -> XGraphQLQueryInfo {
        if !forceRefresh, let cache, cache.expiresAt > Date() {
            return cache.info
        }

        do {
            let home = try await client.send(
                HTTPRequest(
                    url: XAPIConfiguration.homeURL,
                    headers: [
                        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                        "User-Agent": HTTPClient.mobileSafariUserAgent,
                    ],
                    purpose: .page,
                    platform: .twitter,
                    maximumBodyBytes: 8 * 1024 * 1024,
                    maximumRedirects: 3,
                    acceptedContentTypes: ["text/html", "application/xhtml+xml", "text/plain"],
                    cacheMode: .reloadIgnoringCache,
                    trace: NetworkTraceContext(requestID: requestID, phase: "x_discovery_home", recorder: recorder)
                ),
                retryPolicy: .init(maximumAttempts: 2)
            )
            guard let html = String(data: home.body, encoding: .utf8) else {
                throw MediaError.parse("X 首页不是有效 UTF-8 文本。")
            }
            let urls = Self.officialScriptURLs(in: html)
            guard !urls.isEmpty else { throw MediaError.parse("X 首页没有公开的官方脚本入口。") }
            let mainURL = urls.first { Self.chunkKind($0) == .liveMainBundle }
            let apiURL = urls.first { Self.chunkKind($0) == .liveAPIChunk }

            for url in urls.prefix(4) {
                do {
                    let response = try await client.send(
                        HTTPRequest(
                            url: url,
                            headers: [
                                "Accept": "application/javascript,text/javascript,*/*;q=0.8",
                                "Referer": "https://x.com/",
                                "User-Agent": HTTPClient.mobileSafariUserAgent,
                            ],
                            purpose: .page,
                            platform: .twitter,
                            maximumBodyBytes: 15 * 1024 * 1024,
                            maximumRedirects: 3,
                            acceptedContentTypes: [
                                "application/javascript", "text/javascript", "application/x-javascript",
                                "application/octet-stream", "text/plain",
                            ],
                            cacheMode: .reloadIgnoringCache,
                            trace: NetworkTraceContext(requestID: requestID, phase: "x_discovery_chunk", recorder: recorder)
                        ),
                        retryPolicy: .init(maximumAttempts: 2)
                    )
                    guard let script = String(data: response.body, encoding: .utf8),
                          var info = Self.queryInfo(in: script, source: Self.chunkKind(url))
                    else { continue }
                    info.bundleURL = url
                    info.homeHTTPStatus = home.statusCode
                    info.mainChunkURL = mainURL
                    info.apiChunkURL = apiURL
                    info.featureValues = Self.featureValues(for: info.featureSwitches, homeHTML: html)
                    cache = CacheEntry(info: info, expiresAt: Date().addingTimeInterval(cacheLifetime))
                    return info
                } catch is CancellationError {
                    throw MediaError.cancelled
                } catch {
                    continue
                }
            }
            throw MediaError.parse("X 官方脚本中未发现 TweetResultByRestId。")
        } catch is CancellationError {
            throw MediaError.cancelled
        } catch {
            let fallback = Self.fallbackQueryInfos[0]
            cache = CacheEntry(info: fallback, expiresAt: Date().addingTimeInterval(5 * 60))
            return fallback
        }
    }

    func invalidate() {
        cache = nil
    }

    static let fallbackQueryInfos: [XGraphQLQueryInfo] = [
        fallback("2ICDjqPd81tulZcYrtpTuQ"),
        fallback("qxWQxcMLiTPcavz9Qy5hwQ"),
    ]

    static func officialScriptURLs(in html: String) -> [URL] {
        let normalized = html
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
        let patterns = [
            #"(?i)<script[^>]+src\s*=\s*[\"']([^\"']+\.js(?:\?[^\"']*)?)[\"']"#,
            #"(?i)[\"'](https?:\\?/\\?/abs\.twimg\.com/[^\"']+\.js(?:\?[^\"']*)?)[\"']"#,
        ]
        var candidates: [URL] = []
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            for match in expression.matches(in: normalized, range: range) where match.numberOfRanges > 1 {
                guard let valueRange = Range(match.range(at: 1), in: normalized) else { continue }
                let raw = String(normalized[valueRange])
                let absolute = raw.hasPrefix("//") ? "https:\(raw)" : raw
                guard let url = URL(string: absolute, relativeTo: XAPIConfiguration.homeURL)?.absoluteURL,
                      PlatformRouter.normalizedHost(url) == "abs.twimg.com",
                      url.pathExtension.lowercased() == "js"
                else { continue }
                candidates.append(url)
            }
        }
        var seen: Set<String> = []
        let unique = candidates.filter { seen.insert($0.absoluteString).inserted }
        let main = unique.filter { chunkKind($0) == .liveMainBundle }
        let api = unique.filter { chunkKind($0) == .liveAPIChunk }
        let extras = unique.filter { chunkKind($0) == .liveOfficialChunk }.prefix(2)
        return Array(main.prefix(1)) + Array(api.prefix(1)) + Array(extras)
    }

    static func queryInfo(
        in script: String,
        source: XGraphQLQuerySource = .liveOfficialChunk
    ) -> XGraphQLQueryInfo? {
        let operation = "TweetResultByRestId"
        var searchStart = script.startIndex
        var best: XGraphQLQueryInfo?
        while let range = script.range(of: operation, range: searchStart..<script.endIndex) {
            let lower = script.index(range.lowerBound, offsetBy: -16_384, limitedBy: script.startIndex) ?? script.startIndex
            let upper = script.index(range.upperBound, offsetBy: 16_384, limitedBy: script.endIndex) ?? script.endIndex
            let window = String(script[lower..<upper])
            if let queryID = queryID(in: window, operation: operation) {
                let features = stringArray(named: "featureSwitches", in: window)
                let fields = stringArray(named: "fieldToggles", in: window)
                let candidate = XGraphQLQueryInfo(
                    queryId: queryID,
                    featureSwitches: features,
                    fieldToggles: fields,
                    source: source,
                    featureValues: [:],
                    bundleURL: nil,
                    homeHTTPStatus: nil,
                    mainChunkURL: nil,
                    apiChunkURL: nil
                )
                if best == nil || features.count + fields.count > (best?.featureSwitches.count ?? 0) + (best?.fieldToggles.count ?? 0) {
                    best = candidate
                }
            }
            searchStart = range.upperBound
        }
        return best
    }

    static func featureValues(for names: [String], homeHTML: String) -> [String: Bool] {
        var values: [String: Bool] = [:]
        for name in names {
            if name == "responsive_web_graphql_exclude_directive_enabled" {
                values[name] = true
                continue
            }
            if name == "verified_phone_label_enabled" {
                values[name] = false
                continue
            }
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let patterns = [
                #"[\"']\#(escaped)[\"']\s*:\s*(true|false)"#,
                #"[\"']\#(escaped)[\"'][^{}]{0,120}[\"']value[\"']\s*:\s*(true|false)"#,
            ]
            var discovered: Bool?
            for pattern in patterns {
                guard let match = firstCapture(pattern: pattern, in: homeHTML) else { continue }
                discovered = match.lowercased() == "true"
                break
            }
            values[name] = discovered ?? true
        }
        return values
    }

    static func fieldToggleValues(for names: [String]) -> [String: Bool] {
        var values: [String: Bool] = [:]
        let disabled: Set<String> = [
            "withGrokAnalyze", "withDisallowedReplyControls", "withArticlePlainText",
        ]
        for name in names { values[name] = !disabled.contains(name) }
        return values
    }

    private static func fallback(_ queryID: String) -> XGraphQLQueryInfo {
        let switches = Array(XAPIConfiguration.legacyFeatures.keys).sorted()
        return XGraphQLQueryInfo(
            queryId: queryID,
            featureSwitches: switches,
            fieldToggles: ["withArticleRichContentState"],
            source: .fallbackConstant,
            featureValues: XAPIConfiguration.legacyFeatures,
            bundleURL: nil,
            homeHTTPStatus: nil,
            mainChunkURL: nil,
            apiChunkURL: nil
        )
    }

    private static func chunkKind(_ url: URL) -> XGraphQLQuerySource {
        let name = url.lastPathComponent.lowercased()
        if name.hasPrefix("main.") || name.contains("/main.") { return .liveMainBundle }
        if name.hasPrefix("api.") || name.contains("/api.") { return .liveAPIChunk }
        return .liveOfficialChunk
    }

    private static func queryID(in window: String, operation: String) -> String? {
        let escapedOperation = NSRegularExpression.escapedPattern(for: operation)
        let patterns = [
            #"(?:queryId|queryID|query_id)\s*:\s*[\"']([A-Za-z0-9_-]{8,80})[\"']"#,
            #"[\"'](?:queryId|queryID|query_id)[\"']\s*:\s*[\"']([A-Za-z0-9_-]{8,80})[\"']"#,
            #"[\"']\#(escapedOperation)[\"']\s*:\s*[\"']([A-Za-z0-9_-]{8,80})[\"']"#,
            #"[\"']([A-Za-z0-9_-]{8,80})[\"']\s*,\s*[\"']\#(escapedOperation)[\"']"#,
            #"[\"']\#(escapedOperation)[\"']\s*,\s*[\"']([A-Za-z0-9_-]{8,80})[\"']"#,
        ]
        for pattern in patterns {
            if let value = firstCapture(pattern: pattern, in: window), value != operation { return value }
        }
        return nil
    }

    private static func stringArray(named name: String, in window: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let patterns = [
            #"\#(escaped)\s*:\s*\[([^\]]{0,24000})\]"#,
            #"[\"']\#(escaped)[\"']\s*:\s*\[([^\]]{0,24000})\]"#,
        ]
        for pattern in patterns {
            guard let body = firstCapture(pattern: pattern, in: window) else { continue }
            let values = quotedStrings(in: body)
            if !values.isEmpty { return unique(values) }
        }
        return []
    }

    private static func quotedStrings(in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: #"[\"']([^\"']+)[\"']"#) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1, let valueRange = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[valueRange])
        }
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[valueRange])
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }
}
