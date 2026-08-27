import Foundation

public struct XVideoProvider: MediaProvider {
    public let platform: Platform = .twitter
    private let client: HTTPClient
    private let queryInfoResolver: XQueryInfoResolver
    private let guestTokenStore: XGuestTokenStore

    public init(client: HTTPClient) {
        self.client = client
        self.queryInfoResolver = XQueryInfoResolver(client: client)
        self.guestTokenStore = XGuestTokenStore()
    }

    init(client: HTTPClient, queryInfoResolver: XQueryInfoResolver, guestTokenStore: XGuestTokenStore = .init()) {
        self.client = client
        self.queryInfoResolver = queryInfoResolver
        self.guestTokenStore = guestTokenStore
    }

    public func canHandle(_ url: URL) -> Bool {
        (try? PlatformRouter().identify(url)) == .twitter && URLSafetyPolicy.isTwitterStatusURL(url)
    }

    public func parse(sourceText: String, sourceURL: URL, requestID suppliedRequestID: String? = nil) async throws -> MediaResult {
        guard let postID = Self.postID(from: sourceURL) else {
            throw MediaError.invalidURL("只支持 X/Twitter 的公开帖子链接。")
        }
        let requestID = suppliedRequestID ?? UUID().uuidString
        let recorder = ParseTraceRecorder(requestID: requestID)
        do {
            let graphQL = try await graphQLTweet(postID: postID, requestID: requestID, recorder: recorder)
            var payload = graphQL.parsed.payload
            if !Self.containsTweetVideo(payload) {
                let vmapURLs = try await vmapVideoURLs(
                    graphQL.parsed.vmapURLs,
                    requestID: requestID,
                    recorder: recorder
                )
                let cardURLs = Self.uniqueURLs(graphQL.parsed.directCardURLs + vmapURLs)
                if !cardURLs.isEmpty {
                    payload["mediaDetails"] = [[
                        "id_str": "\(postID)-card",
                        "type": "video",
                        "video_info": ["variants": cardURLs.map { url in
                            [
                                "url": url.absoluteString,
                                "content_type": url.pathExtension.lowercased() == "m3u8"
                                    ? "application/x-mpegURL" : "video/mp4",
                            ]
                        }],
                    ]]
                }
            }
            var result = try Self.map(
                payload: payload,
                postID: postID,
                sourceURL: sourceURL,
                response: graphQL.response,
                requestID: requestID,
                provider: "guest_graphql"
            )
            result.metadata["xRequestStrategy"] = "guest_graphql"
            result.metadata["xTypeName"] = graphQL.parsed.typeName
            result.metadata["xFallbackChain"] = "graphql"
            result.metadata["xWebKitUsed"] = "false"
            result.metadata.merge(graphQL.diagnostics) { _, new in new }
            result.debug.attempts = await recorder.snapshot()
            return result
        } catch is CancellationError {
            throw MediaError.cancelled
        } catch {
            let reason = TraceSanitizer.safeReason(error)
            throw MediaError.webFallbackRequired("X 直接解析暂未取得公开视频（\(reason)），正在尝试官方网页备用方式。")
        }
    }

    public func parseSyndicationFallback(
        sourceURL: URL,
        requestID suppliedRequestID: String? = nil
    ) async throws -> MediaResult {
        guard let postID = Self.postID(from: sourceURL) else {
            throw MediaError.invalidURL("只支持 X/Twitter 的公开帖子链接。")
        }
        let requestID = suppliedRequestID ?? UUID().uuidString
        let recorder = ParseTraceRecorder(requestID: requestID)
        let endpoint = try Self.syndicationURL(postID: postID)
        let response = try await client.send(
            HTTPRequest(
                url: endpoint,
                headers: [
                    "Accept": "application/json,text/plain,*/*",
                    "Referer": "https://platform.twitter.com/",
                    "User-Agent": XAPIConfiguration.googlebotUserAgent,
                ],
                purpose: .page,
                platform: .twitter,
                maximumBodyBytes: 8 * 1024 * 1024,
                maximumRedirects: 0,
                acceptedContentTypes: ["application/json", "text/plain"],
                cacheMode: .reloadIgnoringCache,
                trace: NetworkTraceContext(requestID: requestID, phase: "x_syndication_once", recorder: recorder)
            ),
            retryPolicy: .init(maximumAttempts: 2)
        )
        let decoded = try XSyndicationDecoder.decode(response.body)
        var result = try Self.map(
            payload: decoded.payload,
            postID: postID,
            sourceURL: sourceURL,
            response: response,
            requestID: requestID
        )
        result.metadata["xRequestStrategy"] = "computed_googlebot"
        result.metadata["xDecoderPath"] = decoded.decoderPath.rawValue
        result.metadata["xDecoderError"] = decoded.decoderError ?? ""
        result.metadata["xTopLevelKeys"] = decoded.payload.keys.sorted().joined(separator: ",")
        result.metadata["xTypeName"] = Self.string(decoded.payload["__typename"]) ?? ""
        result.metadata["xBodyBytes"] = String(response.body.count)
        result.metadata["xTopLevelVideoPresent"] = String(decoded.payload["video"] != nil)
        result.metadata["xMediaDetailsCount"] = String((decoded.payload["mediaDetails"] as? [Any])?.count ?? 0)
        result.metadata["xWebKitUsed"] = "false"
        result.metadata["xSyndicationUsed"] = "true"
        result.metadata["xSyndicationHTTP"] = String(response.statusCode)
        result.metadata["xSyndicationMediaCount"] = String(result.videos.count)
        result.metadata["xFallbackChain"] = "graphql->embed->syndication"
        result.debug.attempts = await recorder.snapshot()
        return result
    }

    private func graphQLTweet(
        postID: String,
        requestID: String,
        recorder: ParseTraceRecorder
    ) async throws -> (parsed: XGraphQLParsedTweet, response: HTTPResponse, diagnostics: [String: String]) {
        var queryInfos: [XGraphQLQueryInfo] = [try await queryInfoResolver.resolve(requestID: requestID, recorder: recorder)]
        let csrfToken = await guestTokenStore.csrfToken()
        let guestState: XGuestTokenState
        if let cached = await guestTokenStore.validGuestToken() {
            guestState = XGuestTokenState(token: cached, activationHTTPStatus: nil, csrfToken: csrfToken)
        } else {
            let guestResponse = try await client.send(
            HTTPRequest(
                url: XAPIConfiguration.guestActivationURL,
                method: .post,
                headers: XAPIConfiguration.authorizationHeaders(csrfToken: csrfToken).merging(["Content-Length": "0"]) { _, new in new },
                body: Data(),
                purpose: .page,
                platform: .twitter,
                maximumBodyBytes: 256 * 1024,
                maximumRedirects: 0,
                acceptedContentTypes: ["application/json", "text/plain"],
                cacheMode: .reloadIgnoringCache,
                trace: NetworkTraceContext(requestID: requestID, phase: "x_guest_activate", recorder: recorder)
            ),
            retryPolicy: .init(maximumAttempts: 2)
        )
            guard let activation = try JSONSerialization.jsonObject(with: guestResponse.body) as? [String: Any],
                  let token = Self.string(activation["guest_token"])
            else { throw MediaError.parse("X guest activation 未返回 guest_token。") }
            await guestTokenStore.store(token)
            guestState = XGuestTokenState(token: token, activationHTTPStatus: guestResponse.statusCode, csrfToken: csrfToken)
        }

        var index = 0
        var didRediscover = false
        while index < queryInfos.count {
            let info = queryInfos[index]
            do {
                let response = try await client.send(
                    HTTPRequest(
                url: try XAPIConfiguration.graphQLURL(postID: postID, queryInfo: info),
                headers: XAPIConfiguration.authorizationHeaders(guestToken: guestState.token, csrfToken: guestState.csrfToken),
                purpose: .page,
                platform: .twitter,
                maximumBodyBytes: 12 * 1024 * 1024,
                maximumRedirects: 0,
                acceptedContentTypes: ["application/json", "text/plain"],
                cacheMode: .reloadIgnoringCache,
                trace: NetworkTraceContext(requestID: requestID, phase: "x_graphql_tweet", recorder: recorder)
                    ),
                    retryPolicy: .init(maximumAttempts: 2)
                )
                let parsed = try XGraphQLParser.parse(response.body)
                let diagnostics: [String: String] = [
                    "xTraceTweetID": postID,
                    "xDiscoveryHomeHTTP": info.homeHTTPStatus.map(String.init) ?? "fallback",
                    "xDiscoveryMainChunkURL": Self.safeDiagnosticURL(info.mainChunkURL),
                    "xDiscoveryAPIChunkURL": Self.safeDiagnosticURL(info.apiChunkURL),
                    "xQueryIDSource": info.source.rawValue,
                    "xQueryIDPrefix": String(info.queryId.prefix(6)),
                    "xFeatureCount": String(info.featureSwitches.count),
                    "xFieldToggleCount": String(info.fieldToggles.count),
                    "xGuestHTTP": guestState.activationHTTPStatus.map(String.init) ?? "cached",
                    "xGuestTokenPresent": "true",
                    "xCT0Present": "true",
                    "xGTCookiePresent": "true",
                    "xGraphQLHTTP": String(response.statusCode),
                    "xGraphQLBytes": String(response.body.count),
                    "xGraphQLTypeName": parsed.typeName,
                    "xGraphQLErrorNames": "",
                    "xGraphQLMediaCount": String(Self.graphQLMediaCount(parsed.payload)),
                ]
                return (parsed, response, diagnostics)
            } catch is CancellationError {
                throw MediaError.cancelled
            } catch {
                guard Self.isInvalidQueryFailure(error) else { throw error }
                if !didRediscover {
                    didRediscover = true
                    await queryInfoResolver.invalidate()
                    let refreshed = try await queryInfoResolver.resolve(requestID: requestID, recorder: recorder, forceRefresh: true)
                    Self.appendUnique(refreshed, to: &queryInfos)
                    for fallback in XQueryInfoResolver.fallbackQueryInfos {
                        Self.appendUnique(fallback, to: &queryInfos)
                    }
                }
                index += 1
            }
        }
        throw MediaError.parse("X GraphQL 的动态与兼容查询均未返回可用帖子数据。")
    }

    private func vmapVideoURLs(
        _ urls: [URL],
        requestID: String,
        recorder: ParseTraceRecorder
    ) async throws -> [URL] {
        var results: [URL] = []
        for (index, url) in urls.prefix(4).enumerated() {
            do {
                let response = try await client.send(
                    HTTPRequest(
                        url: url,
                        headers: HTTPClient.defaultHeaders(referer: URL(string: "https://x.com/")!, purpose: .video),
                        purpose: .video,
                        platform: .twitter,
                        maximumBodyBytes: 2 * 1024 * 1024,
                        maximumRedirects: 3,
                        acceptedContentTypes: ["application/xml", "text/xml", "text/plain"],
                        cacheMode: .reloadIgnoringCache,
                        trace: NetworkTraceContext(requestID: requestID, phase: "x_vmap_\(index)", recorder: recorder)
                    ),
                    retryPolicy: .init(maximumAttempts: 1)
                )
                results.append(contentsOf: Self.videoURLs(fromVMAP: response.body))
            } catch is CancellationError {
                throw MediaError.cancelled
            } catch {
                continue
            }
        }
        return Self.uniqueURLs(results)
    }

    static func syndicationURL(postID: String) throws -> URL {
        guard var components = URLComponents(string: "https://cdn.syndication.twimg.com/tweet-result") else {
            throw MediaError.invalidURL("无法创建 X Syndication URL。")
        }
        components.queryItems = [
            URLQueryItem(name: "id", value: postID),
            URLQueryItem(name: "lang", value: "en"),
            URLQueryItem(name: "features", value: Self.features),
            URLQueryItem(name: "token", value: try XSyndicationToken.make(for: postID)),
        ]
        guard let endpoint = components.url else { throw MediaError.invalidURL("无法创建 X Syndication URL。") }
        return endpoint
    }

    static func postID(from url: URL) -> String? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.count >= 3, parts[1].lowercased() == "status", parts[2].allSatisfy(\.isNumber) {
            return parts[2]
        }
        if parts.count >= 4,
           parts[0].lowercased() == "i", parts[1].lowercased() == "web",
           parts[2].lowercased() == "status", parts[3].allSatisfy(\.isNumber) {
            return parts[3]
        }
        return nil
    }

    static func map(
        payload: [String: Any],
        postID: String,
        sourceURL: URL,
        response: HTTPResponse,
        requestID: String,
        provider: String = "syndication"
    ) throws -> MediaResult {
        guard let selection = videoSelection(
            from: payload,
            postID: postID,
            group: "target",
            depth: 0
        ) else {
            throw MediaError.missingMedia
        }
        let selectedPayload = selection.payload
        let videos = selection.videos
        let sourceGroup = selection.group
        let text = string(payload["text"]) ?? string(selectedPayload["text"]) ?? ""
        let user = payload["user"] as? [String: Any]
        let author = string(user?["name"]) ?? string(user?["screen_name"])
        return MediaResult(
            platform: .twitter,
            sourceURL: sourceURL,
            resolvedURL: sourceURL,
            contentType: .video,
            title: text.isEmpty ? "X 帖子 \(postID)" : text,
            author: author,
            text: text,
            videos: videos,
            metadata: [
                "contentID": postID,
                "xProvider": provider,
                "xVideoSourceGroup": sourceGroup,
                "xVideoCount": String(videos.count),
                "xImagesIgnored": "true",
            ],
            debug: MediaDebugInfo(
                provider: "XVideoProvider",
                parserPath: "\(provider).\(sourceGroup)",
                candidateCount: videos.reduce(0) { $0 + $1.variants.count },
                httpStatus: response.statusCode,
                requestID: requestID
            )
        )
    }

    public func parseWebSnapshot(
        html: String,
        sourceURL: URL,
        resolvedURL: URL,
        resourceURLs: [URL] = []
    ) throws -> MediaResult {
        let lowerHTML = html.lowercased()
        let urls = (resourceURLs + URLExtractor().extractURLs(from: html)).filter { url in
            PlatformRouter.hostMatches(PlatformRouter.normalizedHost(url), roots: ["video.twimg.com"])
                && ["mp4", "m3u8"].contains(url.pathExtension.lowercased())
        }
        var seen: Set<String> = []
        let unique = urls.filter { seen.insert($0.absoluteString).inserted }
        if unique.isEmpty,
           lowerHTML.contains("account is protected") || lowerHTML.contains("log in to x")
            || lowerHTML.contains("age verification") || lowerHTML.contains("年龄验证") {
            throw MediaError.parse("该 X 帖子需要登录、年龄验证或属于受保护账号，应用不会绕过访问限制。")
        }
        let raw = unique.map { url -> [String: Any] in
            let hls = url.pathExtension.lowercased() == "m3u8"
            return [
                "url": url.absoluteString,
                "content_type": hls ? "application/x-mpegURL" : "video/mp4",
            ]
        }
        let variants = Self.variants(from: raw, mediaIndex: 0).map { original -> VideoVariant in
            var candidate = original
            candidate.provenance = .xWebKitVideo
            candidate.parserSource = "wkwebview_dom"
            candidate.sourceStrategy = "x_webkit_dom"
            candidate.sourceField = "video_element.src"
            return candidate
        }
        guard let video = Self.makeAsset(
            id: Self.postID(from: resolvedURL) ?? Self.postID(from: sourceURL) ?? "x-webkit-video",
            variants: variants,
            poster: nil,
            duration: nil
        ) else { throw MediaError.missingMedia }
        return MediaResult(
            platform: .twitter,
            sourceURL: sourceURL,
            resolvedURL: resolvedURL,
            contentType: .video,
            title: "X 视频",
            videos: [video],
            metadata: [
                "xProvider": "webkit_resource_timing",
                "xImagesIgnored": "true",
                "xWebKitUsed": "true",
                "xWebKitResourceCount": String(unique.count),
            ],
            debug: MediaDebugInfo(
                provider: "XVideoProvider",
                parserPath: resourceURLs.isEmpty ? "wkwebview.video_element" : "wkwebview.resource_timing",
                candidateCount: variants.count
            )
        )
    }

    public func parseEmbedObservation(_ observation: XEmbedObservation) throws -> MediaResult {
        var result = try parseWebSnapshot(
            html: observation.html,
            sourceURL: observation.sourceURL,
            resolvedURL: observation.resolvedURL,
            resourceURLs: observation.resourceURLs
        )
        result.metadata["xProvider"] = "official_embed_webkit"
        result.metadata["xFallbackChain"] = "graphql->embed"
        result.metadata["xEmbedNavigationFinished"] = String(observation.navigationFinished)
        result.metadata["xEmbedVideoFound"] = String(observation.videoElementCount > 0)
        result.metadata["xEmbedJSONPayloadCount"] = String(observation.jsonPayloadCount)
        result.metadata["xEmbedResourceMP4Count"] = String(observation.resourceMP4Count)
        result.metadata["xEmbedResourceHLSCount"] = String(observation.resourceHLSCount)
        result.metadata["xEmbedDOMURLCount"] = String(observation.domURLCount)
        result.metadata["xEmbedBlobFound"] = String(observation.blobVideoFound)
        Self.addXCandidateCookies(observation.cookies, to: &result)
        return result
    }

    private static func videoAssets(from payload: [String: Any], postID: String) -> [VideoAsset] {
        var results: [VideoAsset] = []
        let media = payload["mediaDetails"] as? [Any]
            ?? payload["media_details"] as? [Any]
            ?? ((payload["extended_entities"] as? [String: Any])?["media"] as? [Any])
            ?? []
        for (index, raw) in media.enumerated() {
            guard let item = raw as? [String: Any],
                  let type = string(item["type"])?.lowercased(),
                  type == "video" || type == "animated_gif",
                  let info = item["video_info"] as? [String: Any] ?? item["videoInfo"] as? [String: Any]
            else { continue }
            let variants = variants(from: info["variants"] as? [Any] ?? [], mediaIndex: index)
            if let asset = makeAsset(
                id: string(item["id_str"]) ?? string(item["id"]) ?? "\(postID)-\(index)",
                variants: variants,
                poster: string(item["media_url_https"]) ?? string(item["media_url"]),
                duration: positiveDouble(info["duration_millis"]).map { $0 / 1000 }
            ) { results.append(asset) }
        }
        if results.isEmpty, let legacy = payload["video"] as? [String: Any] {
            let converted = (legacy["variants"] as? [Any] ?? []).compactMap { raw -> [String: Any]? in
                guard let item = raw as? [String: Any] else { return nil }
                return ["url": item["src"] as Any, "content_type": item["type"] as Any]
            }
            let videoID = legacy["videoId"] as? [String: Any]
            if let asset = makeAsset(
                id: string(videoID?["id"]) ?? postID,
                variants: variants(from: converted, mediaIndex: 0),
                poster: string(legacy["poster"]),
                duration: positiveDouble(legacy["durationMs"]).map { $0 / 1000 }
            ) { results.append(asset) }
        }
        return results
    }

    private static func videoSelection(
        from payload: [String: Any],
        postID: String,
        group: String,
        depth: Int
    ) -> (videos: [VideoAsset], payload: [String: Any], group: String)? {
        let direct = videoAssets(from: payload, postID: postID)
        if !direct.isEmpty { return (direct, payload, group) }
        guard depth < 2 else { return nil }
        if let retweeted = payload["retweeted_tweet"] as? [String: Any],
           let selection = videoSelection(
                from: retweeted,
                postID: postID + "-retweet",
                group: group == "target" ? "retweet" : group + ".retweet",
                depth: depth + 1
           ) {
            return selection
        }
        if let quoted = payload["quoted_tweet"] as? [String: Any],
           let selection = videoSelection(
                from: quoted,
                postID: postID + "-quoted",
                group: group == "target" ? "quoted" : group + ".quoted",
                depth: depth + 1
           ) {
            return selection
        }
        return nil
    }

    static func variants(from raw: [Any], mediaIndex: Int) -> [VideoVariant] {
        var seen: Set<String> = []
        var hls: [VideoVariant] = []
        var mp4: [VideoVariant] = []
        for (index, value) in raw.enumerated() {
            guard let item = value as? [String: Any],
                  let rawURL = string(item["url"]),
                  let url = URL(string: rawURL),
                  PlatformRouter.hostMatches(PlatformRouter.normalizedHost(url), roots: ["video.twimg.com"]),
                  seen.insert(url.absoluteString).inserted
            else { continue }
            let contentType = (string(item["content_type"]) ?? string(item["contentType"]) ?? "").lowercased()
            let isHLS = contentType.contains("mpegurl") || url.pathExtension.lowercased() == "m3u8"
            let isMP4 = contentType == "video/mp4" || url.pathExtension.lowercased() == "mp4"
            guard isHLS || isMP4 else { continue }
            let dimensions = resolution(from: url)
            let candidate = VideoVariant(
                id: "x-video-\(mediaIndex)-\(index)",
                url: url,
                width: dimensions.0,
                height: dimensions.1,
                codec: isMP4 ? "h264" : nil,
                bitrate: positiveInt(item["bitrate"] ?? item["bit_rate"]),
                priority: isHLS ? 0 : 10,
                headers: HTTPClient.defaultHeaders(referer: URL(string: "https://x.com/")!, purpose: .video),
                sourceField: isHLS ? "mediaDetails.video_info.variants.hls" : "mediaDetails.video_info.variants.mp4",
                progressive: isMP4,
                watermarkRisk: .cleanPreferred,
                sourceTrust: .originalStrong,
                provenance: isHLS ? .xHLS : .xMP4,
                platform: .twitter,
                classifierReason: [isHLS ? "official_hls_preview" : "official_mp4_download"],
                status: "eligible_playback",
                sourceStrategy: "x_syndication",
                qualityGroupID: "x-media-\(mediaIndex)",
                mirrorIndex: index,
                selectionVersion: 1
            )
            if isHLS { hls.append(candidate) } else { mp4.append(candidate) }
        }
        mp4.sort {
            switch ($0.bitrate, $1.bitrate) {
            case let (left?, right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let leftPixels = ($0.width ?? 0) * ($0.height ?? 0)
                let rightPixels = ($1.width ?? 0) * ($1.height ?? 0)
                return leftPixels > rightPixels
            }
        }
        for index in mp4.indices { mp4[index].priority = 10 + index }
        return hls + mp4
    }

    private static func containsTweetVideo(_ payload: [String: Any]) -> Bool {
        videoSelection(from: payload, postID: "probe", group: "target", depth: 0) != nil
    }

    static func videoURLs(fromVMAP data: Data) -> [URL] {
        guard let xml = String(data: data, encoding: .utf8) else { return [] }
        let patterns = [
            #"videoVariant[^>]+url=[\"']([^\"']+)[\"']"#,
            #"<MediaFile[^>]*>([^<]+)</MediaFile>"#,
        ]
        var urls: [URL] = []
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
            for match in expression.matches(in: xml, range: range) where match.numberOfRanges > 1 {
                guard let valueRange = Range(match.range(at: 1), in: xml) else { continue }
                let raw = String(xml[valueRange])
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&quot;", with: "\"")
                guard let url = URL(string: raw.removingPercentEncoding ?? raw),
                      PlatformRouter.hostMatches(PlatformRouter.normalizedHost(url), roots: ["video.twimg.com"]),
                      ["mp4", "m3u8"].contains(url.pathExtension.lowercased())
                else { continue }
                urls.append(url)
            }
        }
        return uniqueURLs(urls)
    }

    private static func uniqueURLs(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    private static func makeAsset(id: String, variants: [VideoVariant], poster: String?, duration: Double?) -> VideoAsset? {
        guard !variants.isEmpty else { return nil }
        let posterCandidate = poster.flatMap(URL.init(string:)).map {
            ImageCandidate(url: $0, priority: 0, headers: HTTPClient.defaultHeaders(purpose: .image), sourceField: "x.video.poster")
        }
        let mp4 = variants.filter { $0.progressive == true || $0.url.pathExtension.lowercased() == "mp4" }
        return VideoAsset(
            id: id,
            thumbnail: posterCandidate,
            duration: duration,
            width: variants.compactMap(\.width).max(),
            height: variants.compactMap(\.height).max(),
            variants: variants,
            downloadVariants: mp4,
            posterCandidates: posterCandidate.map { [$0] } ?? [],
            resourceID: id,
            candidateVersion: "x-syndication-v1",
            diagnosticVariants: variants
        )
    }

    private static func resolution(from url: URL) -> (Int?, Int?) {
        let parts = url.path.split(separator: "/")
        for part in parts {
            let values = part.split(separator: "x")
            if values.count == 2, let width = Int(values[0]), let height = Int(values[1]) {
                return (width, height)
            }
        }
        return (nil, nil)
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func positiveInt(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, number.intValue > 0 { return number.intValue }
        if let text = value as? String, let number = Int(text), number > 0 { return number }
        return nil
    }

    private static func positiveDouble(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, number.doubleValue > 0 { return number.doubleValue }
        if let text = value as? String, let number = Double(text), number > 0 { return number }
        return nil
    }

    private static func graphQLMediaCount(_ payload: [String: Any]) -> Int {
        if let media = (payload["extended_entities"] as? [String: Any])?["media"] as? [Any] {
            return media.count
        }
        if let media = payload["mediaDetails"] as? [Any] { return media.count }
        return 0
    }

    private static func appendUnique(_ info: XGraphQLQueryInfo, to values: inout [XGraphQLQueryInfo]) {
        guard !values.contains(where: { $0.queryId == info.queryId }) else { return }
        values.append(info)
    }

    private static func isInvalidQueryFailure(_ error: Error) -> Bool {
        if case let NetworkError.httpStatus(status, _) = error {
            return status == 400 || status == 404
        }
        if case let MediaError.parse(message) = error {
            let lower = message.lowercased()
            return lower.contains("graphql") || lower.contains("tweetresult")
                || lower.contains("persisted") || lower.contains("query")
        }
        return false
    }

    private static func safeDiagnosticURL(_ url: URL?) -> String {
        guard let url else { return "" }
        return TraceSanitizer.safeURL(url)
    }

    private static func addXCandidateCookies(_ cookies: [HTTPCookie], to result: inout MediaResult) {
        guard !cookies.isEmpty else { return }
        for videoIndex in result.videos.indices {
            for index in result.videos[videoIndex].variants.indices {
                let header = xCookieHeaders(cookies, for: result.videos[videoIndex].variants[index].url)
                result.videos[videoIndex].variants[index].headers.merge(header) { _, new in new }
            }
            for index in result.videos[videoIndex].downloadVariants.indices {
                let header = xCookieHeaders(cookies, for: result.videos[videoIndex].downloadVariants[index].url)
                result.videos[videoIndex].downloadVariants[index].headers.merge(header) { _, new in new }
            }
        }
    }

    private static func xCookieHeaders(_ cookies: [HTTPCookie], for url: URL) -> [String: String] {
        let host = PlatformRouter.normalizedHost(url)
        let path = url.path.isEmpty ? "/" : url.path
        let matching = cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let domainMatches = host == domain || host.hasSuffix(".\(domain)")
            let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
            return domainMatches && path.hasPrefix(cookiePath)
        }
        return HTTPCookie.requestHeaderFields(with: matching)
    }

    private static let features = [
        "tfw_timeline_list:", "tfw_follower_count_sunset:true", "tfw_tweet_edit_backend:on",
        "tfw_refsrc_session:on", "tfw_fosnr_soft_interventions_enabled:on",
        "tfw_show_birdwatch_pivots_enabled:on", "tfw_show_business_verified_badge:on",
        "tfw_duplicate_scribes_to_settings:on", "tfw_use_profile_image_shape_enabled:on",
        "tfw_show_blue_verified_badge:on", "tfw_legacy_timeline_sunset:true",
        "tfw_show_gov_verified_badge:on", "tfw_show_business_affiliate_badge:on",
        "tfw_tweet_edit_frontend:on",
    ].joined(separator: ";")
}

struct XGuestTokenState: Sendable {
    var token: String
    var activationHTTPStatus: Int?
    var csrfToken: String
}

actor XGuestTokenStore {
    private var token: String?
    private var storedAt: Date?
    private let generatedCSRFToken = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

    func csrfToken() -> String { generatedCSRFToken }

    func validGuestToken() -> String? {
        guard let token, let storedAt, Date().timeIntervalSince(storedAt) < 60 * 60 else { return nil }
        return token
    }

    func store(_ token: String) {
        self.token = token
        storedAt = Date()
    }
}
