import Foundation

public enum VideoCandidatePolicy {
    public static func selectable(_ variants: [VideoVariant], platform: Platform) -> [VideoVariant] {
        variants.filter { candidate in
            guard candidate.watermarkRisk != .watermarked else { return false }
            if platform == .douyin {
                let provenance = candidate.provenance == .unknown
                    ? CandidateProvenance.infer(sourceField: candidate.sourceField)
                    : candidate.provenance
                return provenance != .douyinDownloadAddr
            }
            return true
        }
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

public enum ImageCandidatePolicy {
    public static func selectable(_ candidates: [ImageCandidate], platform: Platform) -> [ImageCandidate] {
        candidates.filter { candidate in
            guard candidate.watermarkRisk != .watermarked, !candidate.isKnownWatermarkedSource else { return false }
            guard platform == .xiaohongshu else { return true }
            let provenance = candidate.provenance == .unknown
                ? CandidateProvenance.infer(sourceField: candidate.sourceField)
                : candidate.provenance
            return provenance == .xhsInfoOriginal || provenance == .xhsGeneratedOriginal
        }
    }
}
