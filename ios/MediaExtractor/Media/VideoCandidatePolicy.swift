import Foundation

public enum VideoCandidatePolicy {
    public static func previewable(_ variants: [VideoVariant], platform: Platform) -> [VideoVariant] {
        variants.filter { candidate in
            candidate.watermarkRisk != .watermarkedKnown
                && candidate.sourceTrust != .watermarkedKnown
        }
    }

    public static func saveable(_ variants: [VideoVariant], platform: Platform) -> [VideoVariant] {
        previewable(variants, platform: platform).filter { candidate in
            let provenance = effectiveProvenance(candidate)
            guard provenance != .douyinDownloadAddr,
                  provenance != .xhsOGVideo,
                  provenance != .xhsMetaVideo,
                  provenance != .douyinWebKitVideoElement,
                  provenance != .xHLS,
                  candidate.url.pathExtension.lowercased() != "m3u8",
                  candidate.progressive != false
            else { return false }
            return candidate.sourceTrust == .originalStrong || candidate.sourceTrust == .originalProbable
        }
    }

    public static func selectable(_ variants: [VideoVariant], platform: Platform) -> [VideoVariant] {
        previewable(variants, platform: platform)
    }

    public static func preferredForSave(
        selectedPreview: VideoVariant?,
        candidates: [VideoVariant],
        platform: Platform
    ) -> [VideoVariant] {
        var seen: Set<String> = []
        let ordered = [selectedPreview].compactMap { $0 } + candidates
        return saveable(ordered, platform: platform).filter { seen.insert($0.url.absoluteString).inserted }
    }

    private static func effectiveProvenance(_ candidate: VideoVariant) -> CandidateProvenance {
        candidate.provenance == .unknown
            ? CandidateProvenance.infer(sourceField: candidate.sourceField)
            : candidate.provenance
    }
}

public enum ImageCandidatePolicy {
    public static func previewable(_ candidates: [ImageCandidate], platform: Platform) -> [ImageCandidate] {
        candidates.filter { candidate in
            candidate.watermarkRisk != .watermarkedKnown
                && candidate.sourceTrust != .watermarkedKnown
                && !candidate.isKnownWatermarkedSource
        }
    }

    public static func saveable(_ candidates: [ImageCandidate], platform: Platform) -> [ImageCandidate] {
        previewable(candidates, platform: platform).filter {
            $0.sourceTrust == .originalStrong || $0.sourceTrust == .originalProbable
        }
    }

    public static func selectable(_ candidates: [ImageCandidate], platform: Platform) -> [ImageCandidate] {
        previewable(candidates, platform: platform)
    }
}
