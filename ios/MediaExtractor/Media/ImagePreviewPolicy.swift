import Foundation

public enum ImagePreviewPolicy {
    public static let maximumPixelSize = 480
    public static let maximumCachedImages = 3

    public static func candidates(_ originals: [ImageCandidate], platform: Platform) -> [ImageCandidate] {
        let allowed = ImageCandidatePolicy.previewable(originals, platform: platform)
        let ranked = allowed.enumerated().sorted { a, b in
            func score(_ c: ImageCandidate) -> Int {
                if c.sourceField.lowercased().contains("urlpre") || c.sourceField == "display_image" { return 0 }
                if let width = c.width, width <= 640 { return 1 }
                return 2
            }
            return score(a.element) == score(b.element) ? a.offset < b.offset : score(a.element) < score(b.element)
        }.map(\.element)
        var result: [ImageCandidate] = []
        if platform == .xiaohongshu,
           let origin = allowed.first(where: { $0.resourceID != nil || $0.fileID != nil || $0.url.host == "ci.xiaohongshu.com" }) {
            let mapper = XiaohongshuMapper()
            if let token = mapper.resourceToken(from: origin.url),
               let url = URL(string: "https://ci.xiaohongshu.com/\(token)?imageView2/2/w/480/h/480/format/jpeg") {
                var preview = origin
                preview.url = url
                preview.sourceField = "preview.resize480"
                result.append(preview)
            }
        }
        result += ranked
        var seen: Set<String> = []
        return result.filter { seen.insert($0.url.absoluteString).inserted }.map { candidate in
            var preview = candidate
            preview.id = "preview-" + candidate.id
            preview.isOriginal = false
            preview.sourceTrust = .displayUnknown
            preview.sourceField = "preview." + candidate.sourceField
            return preview
        }
    }
}
