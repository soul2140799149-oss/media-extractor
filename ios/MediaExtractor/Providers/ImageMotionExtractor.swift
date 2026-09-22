import Foundation

/// Image-local resources only. This never reads a post's ordinary video node.
enum ImageMotionExtractor {
    static func douyin(_ image: [String: Any], referer: URL) -> ImageMotionResource? {
        guard let video = image["video"] as? [String: Any] ?? image["motion"] as? [String: Any] else { return nil }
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
                candidates.append(VideoVariant(
                    id: "motion-\(field)-\(mirror)", url: url, priority: priority * 100 + mirror,
                    headers: HTTPClient.defaultHeaders(referer: referer, purpose: .video), sourceField: "image.video.\(field)",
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
        return ProviderParsing.firstInt(image, keys: "live_photo_type", "livePhotoType") != nil
    }

    static func xiaohongshu(_ image: [String: Any], referer: URL) -> ImageMotionResource? {
        guard ProviderParsing.bool(image, keys: "livePhoto") == true,
              let stream = image["stream"] as? [String: Any],
              let entries = stream["h264"] as? [[String: Any]] else { return nil }
        let headers = HTTPClient.defaultHeaders(referer: URL(string: "https://www.xiaohongshu.com/")!, purpose: .video)
        var candidates: [VideoVariant] = []
        for (index, entry) in entries.enumerated() {
            for field in ["masterUrl", "backupUrls", "backupUrl", "url"] {
                for (mirror, url) in ProviderParsing.mediaURLs(in: entry[field], forceHTTPS: true).enumerated() {
                    guard !XiaohongshuMapper().hasExplicitWatermarkMarker(url), url.pathExtension.lowercased() != "m3u8" else { continue }
                    candidates.append(VideoVariant(
                        id: "motion-h264-\(index)-\(field)-\(mirror)", url: url, priority: candidates.count,
                        headers: headers, sourceField: "image.stream.h264[\(index)].\(field)",
                        progressive: true, sourceTrust: .originalProbable, platform: .xiaohongshu
                    ))
                }
            }
        }
        return resource(candidates, evidence: "livePhoto_true_image_stream_h264")
    }

    private static func resource(_ candidates: [VideoVariant], evidence: String) -> ImageMotionResource? {
        var seen: Set<String> = []
        let unique = candidates.filter { seen.insert($0.url.absoluteString).inserted }
        return unique.isEmpty ? nil : .init(candidates: unique, matchingEvidence: evidence)
    }
}
