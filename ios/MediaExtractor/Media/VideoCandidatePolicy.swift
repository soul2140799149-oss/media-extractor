import Foundation

public enum VideoCandidatePolicy {
    public static func selectable(_ variants: [VideoVariant], platform: Platform) -> [VideoVariant] {
        guard platform == .douyin else { return variants }
        return variants.filter { $0.watermarkRisk != .watermarked }
    }

    public static func preferredForSave(
        selectedPreview: VideoVariant?,
        candidates: [VideoVariant],
        platform: Platform
    ) -> [VideoVariant] {
        var result: [VideoVariant] = []
        var seen: Set<String> = []
        for candidate in ([selectedPreview].compactMap { $0 } + candidates) {
            guard seen.insert(candidate.url.absoluteString).inserted else { continue }
            result.append(candidate)
        }
        return selectable(result, platform: platform)
    }
}
