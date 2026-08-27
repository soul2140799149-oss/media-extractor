import Foundation

public struct XVideoProvider: MediaProvider {
    public let platform: Platform = .twitter
    private let client: HTTPClient

    public init(client: HTTPClient) {
        self.client = client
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
        var lastFailure: Error?
        for strategy in XSyndicationRequestStrategy.allCases {
            do {
                let endpoint = try Self.syndicationURL(postID: postID, strategy: strategy)
                let response = try await client.send(
                    HTTPRequest(
                        url: endpoint,
                        headers: [
                            "Accept": "application/json,text/plain,*/*",
                            "Referer": "https://platform.twitter.com/",
                            "User-Agent": HTTPClient.mobileSafariUserAgent,
                        ],
                        purpose: .page,
                        platform: .twitter,
                        maximumBodyBytes: 8 * 1024 * 1024,
                        maximumRedirects: 0,
                        acceptedContentTypes: ["application/json", "text/plain"],
                        cacheMode: .reloadIgnoringCache,
                        trace: NetworkTraceContext(
                            requestID: requestID,
                            phase: "x_syndication_\(strategy.rawValue)",
                            recorder: recorder
                        )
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
                result.metadata["xRequestStrategy"] = strategy.rawValue
                result.metadata["xDecoderPath"] = decoded.decoderPath.rawValue
                result.metadata["xDecoderError"] = decoded.decoderError ?? ""
                result.metadata["xTopLevelKeys"] = decoded.payload.keys.sorted().joined(separator: ",")
                result.metadata["xTypeName"] = Self.string(decoded.payload["__typename"]) ?? ""
                result.metadata["xBodyBytes"] = String(response.body.count)
                result.metadata["xTopLevelVideoPresent"] = String(decoded.payload["video"] != nil)
                result.metadata["xMediaDetailsCount"] = String((decoded.payload["mediaDetails"] as? [Any])?.count ?? 0)
                result.metadata["xWebKitUsed"] = "false"
                result.debug.attempts = await recorder.snapshot()
                return result
            } catch is CancellationError {
                throw MediaError.cancelled
            } catch {
                lastFailure = error
            }
        }
        let reason = lastFailure.map { String(describing: type(of: $0)) } ?? "xSyndicationNoMedia"
        throw MediaError.webFallbackRequired("X 匿名 Syndication A/B 均未取得公开视频（\(reason)），请使用浏览器回退读取公开页面资源。")
    }

    static func syndicationURL(postID: String, strategy: XSyndicationRequestStrategy) throws -> URL {
        guard var components = URLComponents(string: "https://cdn.syndication.twimg.com/tweet-result") else {
            throw MediaError.invalidURL("无法创建 X Syndication URL。")
        }
        switch strategy {
        case .minimal:
            components.queryItems = [
                URLQueryItem(name: "id", value: postID),
                URLQueryItem(name: "token", value: "a"),
                URLQueryItem(name: "lang", value: "en"),
            ]
        case .reactTweet:
            components.queryItems = [
                URLQueryItem(name: "id", value: postID),
                URLQueryItem(name: "lang", value: "en"),
                URLQueryItem(name: "features", value: Self.features),
                URLQueryItem(name: "token", value: try XSyndicationToken.make(for: postID)),
            ]
        }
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
        requestID: String
    ) throws -> MediaResult {
        var selectedPayload = payload
        var videos = videoAssets(from: payload, postID: postID)
        var sourceGroup = "target"
        if videos.isEmpty, let quoted = payload["quoted_tweet"] as? [String: Any] {
            let quotedVideos = videoAssets(from: quoted, postID: postID + "-quoted")
            if !quotedVideos.isEmpty {
                videos = quotedVideos
                selectedPayload = quoted
                sourceGroup = "quoted"
            }
        }
        guard !videos.isEmpty else {
            throw MediaError.missingMedia
        }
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
                "xProvider": "syndication",
                "xVideoSourceGroup": sourceGroup,
                "xVideoCount": String(videos.count),
                "xImagesIgnored": "true",
            ],
            debug: MediaDebugInfo(
                provider: "XVideoProvider",
                parserPath: "syndication.\(sourceGroup)",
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
        if lowerHTML.contains("account is protected") || lowerHTML.contains("log in to x")
            || lowerHTML.contains("age verification") || lowerHTML.contains("年龄验证") {
            throw MediaError.parse("该 X 帖子需要登录、年龄验证或属于受保护账号，应用不会绕过访问限制。")
        }
        let urls = (resourceURLs + URLExtractor().extractURLs(from: html)).filter { url in
            PlatformRouter.hostMatches(PlatformRouter.normalizedHost(url), roots: ["video.twimg.com"])
                && ["mp4", "m3u8"].contains(url.pathExtension.lowercased())
        }
        var seen: Set<String> = []
        let unique = urls.filter { seen.insert($0.absoluteString).inserted }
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

    private static func variants(from raw: [Any], mediaIndex: Int) -> [VideoVariant] {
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
            let contentType = (string(item["content_type"]) ?? "").lowercased()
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
                bitrate: positiveInt(item["bitrate"]),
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
            let leftPixels = ($0.width ?? 0) * ($0.height ?? 0)
            let rightPixels = ($1.width ?? 0) * ($1.height ?? 0)
            if leftPixels != rightPixels { return leftPixels > rightPixels }
            switch ($0.bitrate, $1.bitrate) {
            case let (left?, right?): return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }
        for index in mp4.indices { mp4[index].priority = 10 + index }
        return hls + mp4
    }

    private static func makeAsset(id: String, variants: [VideoVariant], poster: String?, duration: Double?) -> VideoAsset? {
        guard !variants.isEmpty else { return nil }
        let posterCandidate = poster.flatMap(URL.init(string:)).map {
            ImageCandidate(url: $0, priority: 0, headers: HTTPClient.defaultHeaders(purpose: .image), sourceField: "x.video.poster")
        }
        let mp4 = variants.filter { $0.provenance == .xMP4 }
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

enum XSyndicationRequestStrategy: String, CaseIterable, Sendable {
    case minimal = "A"
    case reactTweet = "B"
}
