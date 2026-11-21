import Foundation

/// Image-local resources only. This never reads a post's ordinary video node.
enum ImageMotionExtractor {
    static func douyin(_ image: [String: Any], referer: URL) -> ImageMotionResource? {
        var video = image["video"] as? [String: Any] ?? image["motion"] as? [String: Any] ?? [:]
        for key in ["play_addr_h264", "play_addr", "download_addr"] where video[key] == nil { video[key] = image[key] }
        if video["play_addr"] == nil { video["play_addr"] = image["video_play_addr"] }
        if video["download_addr"] == nil { video["download_addr"] = image["video_download_addr"] }
        let explicitlyLive = ProviderParsing.bool(image, keys: "is_live_photo", "isLivePhoto", "livePhoto") == true
            || ["live_photo_type", "livePhotoType", "clip_type"].contains { ProviderParsing.firstInt(image, keys: $0) != nil }
        let hasPlayAddress = ["play_addr", "playAddr"].contains { key in
            !ProviderParsing.mediaURLs(in: video[key]).isEmpty
                || ProviderParsing.firstText(video[key], keys: "uri") != nil
        }
        if !hasPlayAddress,
           let id = ProviderParsing.firstText(video, keys: "uri")
                ?? ProviderParsing.firstText(image, keys: "video_id")
                ?? (explicitlyLive ? ProviderParsing.firstText(image, keys: "uri") : nil) {
            video["play_addr"] = ["uri": id]
        }
        guard !video.isEmpty else { return nil }
        var candidates: [VideoVariant] = []
        for (priority, names) in [
            ["play_addr_h264", "playAddrH264"], ["play_addr", "playAddr"],
            ["play_addr_lowbr", "playAddrLowbr"], ["download_addr", "downloadAddr"],
        ].enumerated() {
            guard let field = names.first(where: { video[$0] != nil }) else { continue }
            let address = video[field]
            var urls = ProviderParsing.mediaURLs(in: address)
            if urls.isEmpty, let uri = ProviderParsing.firstText(address, keys: "uri"),
               !uri.contains("://"), uri.count < 512 {
                var parts = URLComponents(string: "https://www.iesdouyin.com/aweme/v1/play/")!
                parts.queryItems = [.init(name: "video_id", value: uri), .init(name: "ratio", value: "1080p")]
                if let url = parts.url { urls = [url] }
            }
            for (mirror, url) in urls.enumerated() {
                let classification = DouyinWatermarkClassifier.classify(field: field, url: url, local: address, parent: video)
                guard classification.risk != .watermarkedKnown, url.pathExtension.lowercased() != "m3u8" else { continue }
                let source: String
                if (image["video"] as? [String: Any])?[field] != nil { source = "image.video.\(field)" }
                else if image[field] != nil { source = "image.\(field)" }
                else if field == "play_addr", image["video_play_addr"] != nil { source = "image.video_play_addr" }
                else if field == "download_addr", image["video_download_addr"] != nil { source = "image.video_download_addr" }
                else { source = "image.video.\(field).uri_fallback" }
                candidates.append(VideoVariant(
                    id: "motion-\(field)-\(mirror)", url: url, priority: priority * 100 + mirror,
                    headers: HTTPClient.defaultHeaders(referer: referer, purpose: .video), sourceField: source,
                    progressive: true, watermarkRisk: classification.risk,
                    sourceTrust: priority == 3 ? .displayUnknown : .originalProbable,
                    platform: .douyin, classifierReason: classification.evidence,
                    sourceStrategy: priority == 3 ? "motion_download_debug_only" : "image_embedded_play", mirrorIndex: mirror
                ))
            }
        }
        return resource(candidates, evidence: "embedded_image_video")
    }

    static func suspectsDouyinLive(_ image: [String: Any]) -> Bool {
        if let video = image["video"] as? [String: Any], !video.isEmpty { return true }
        if let motion = image["motion"] as? [String: Any], !motion.isEmpty { return true }
        if ProviderParsing.bool(image, keys: "is_live_photo", "isLivePhoto", "livePhoto") == true { return true }
        if ["live_photo_type", "livePhotoType", "clip_type", "image_type"].contains(where: { ProviderParsing.firstInt(image, keys: $0) != nil }) { return true }
        // The supplied device payloads use uri for ordinary still-image resource identity.
        // Its presence alone is not Live evidence and must not manufacture a video_id.
        return ["video_id", "video_play_addr", "video_download_addr", "play_addr", "play_addr_h264", "download_addr"].contains { image[$0] != nil }
    }

    static func xiaohongshu(_ image: [String: Any], referer: URL) -> ImageMotionResource? {
        let live = image["live_photo"] as? [String: Any] ?? image["livePhoto"] as? [String: Any]
        guard ProviderParsing.bool(image, keys: "livePhoto", "is_live_photo") == true || live != nil else { return nil }
        let media = live?["media"] as? [String: Any]
        let streams: [(String, [String: Any])] = [
            ("image.stream", image["stream"] as? [String: Any]),
            ("image.live_photo.media.stream", media?["stream"] as? [String: Any]),
        ].compactMap { path, value in value.map { (path, $0) } }
        let headers = HTTPClient.defaultHeaders(referer: URL(string: "https://www.xiaohongshu.com/")!, purpose: .video)
        var candidates: [VideoVariant] = []
        for (path, stream) in streams {
            // Keep the verified web H.264 order; other image-local encodings are fallbacks.
            // An absent audio track never excludes an otherwise valid motion resource.
            for codec in ["h264", "h265", "av1", "h266"] {
                for (index, entry) in (stream[codec] as? [[String: Any]] ?? []).enumerated() {
                    for field in ["masterUrl", "master_url", "backupUrls", "backup_urls", "backupUrl", "backup_url", "url"] {
                        for (mirror, url) in ProviderParsing.mediaURLs(in: entry[field], forceHTTPS: true).enumerated() {
                            guard !XiaohongshuMapper().hasExplicitWatermarkMarker(url), url.pathExtension.lowercased() != "m3u8" else { continue }
                            candidates.append(VideoVariant(
                                id: "motion-\(codec)-\(candidates.count)", url: url, priority: candidates.count,
                                headers: headers, sourceField: "\(path).\(codec)[\(index)].\(field)",
                                progressive: true, sourceTrust: .originalProbable, platform: .xiaohongshu,
                                mirrorIndex: mirror
                            ))
                        }
                    }
                }
            }
        }
        return resource(candidates, evidence: "image_local_live_photo_stream")
    }

    private static func resource(_ candidates: [VideoVariant], evidence: String) -> ImageMotionResource? {
        var seen: Set<String> = []
        let unique = candidates.filter { seen.insert($0.url.absoluteString).inserted }
        return unique.isEmpty ? nil : .init(candidates: unique, matchingEvidence: evidence)
    }
}
