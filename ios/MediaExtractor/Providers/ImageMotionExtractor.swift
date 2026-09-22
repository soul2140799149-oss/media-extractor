import Foundation

/// Looks only inside one image item. Root/post videos are never image motion.
enum ImageMotionExtractor {
    static func douyin(_ image: [String: Any], referer: URL) -> ImageMotionResource? {
        let video = image["video"] as? [String: Any]
            ?? image["motion"] as? [String: Any]
        guard let video, let asset = DouyinMapper().videoAsset(from: ["video": video], referer: referer) else { return nil }
        let candidates = VideoCandidatePolicy.saveable(asset.variants, platform: .douyin)
        return candidates.isEmpty ? nil : .init(candidates: candidates, matchingEvidence: "embedded_image_video")
    }

    static func suspectsDouyinLive(_ image: [String: Any]) -> Bool {
        if image["video"] is [String: Any] || image["motion"] is [String: Any] { return true }
        if ProviderParsing.bool(image, keys: "is_live_photo", "isLivePhoto", "livePhoto") == true { return true }
        return ProviderParsing.firstInt(image, keys: "live_photo_type", "livePhotoType") != nil
    }

    static func xiaohongshu(_ image: [String: Any], referer: URL) -> ImageMotionResource? {
        // Preserve Python's explicit-false exclusion for image-level streams.
        if ProviderParsing.bool(image, keys: "livePhoto", "live_photo") == false { return nil }
        var candidates: [VideoVariant] = []
        for field in ["live_photo_url", "livePhotoUrl", "motion_url"] {
            for (index, url) in ProviderParsing.mediaURLs(in: image[field], forceHTTPS: true).enumerated() {
                guard !XiaohongshuMapper().hasExplicitWatermarkMarker(url),
                      url.pathExtension.lowercased() != "m3u8" else { continue }
                candidates.append(VideoVariant(
                    id: "motion-\(field)-\(index)", url: url, priority: 5 + index,
                    headers: HTTPClient.defaultHeaders(referer: referer, purpose: .video),
                    sourceField: field, sourceTrust: .originalProbable, platform: .xiaohongshu
                ))
            }
        }
        for field in ["video", "motion", "livePhoto"] {
            if let video = image[field] as? [String: Any],
               let asset = XiaohongshuMapper().videoAsset(from: ["video": video], referer: referer) {
                candidates += asset.downloadVariants
            }
        }
        if let stream = image["stream"] as? [String: Any],
           let asset = XiaohongshuMapper().videoAsset(from: ["video": ["media": ["stream": stream]]], referer: referer) {
            candidates += asset.downloadVariants
        }
        var seen: Set<String> = []
        candidates = VideoCandidatePolicy.saveable(candidates, platform: .xiaohongshu)
            .filter { seen.insert($0.url.absoluteString).inserted }
        return candidates.isEmpty ? nil : .init(candidates: candidates, matchingEvidence: "embedded_image_motion")
    }
}
