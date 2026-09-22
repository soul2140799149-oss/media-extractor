import Foundation

public struct DouyinMotionSlide: Codable, Sendable {
    public var sourceIndex: Int
    public var imageURLs: [URL]
    public var resourceID: String?
    public var videoJSON: String
}

public struct DouyinMotionSnapshot: Codable, Sendable {
    public var workID: String
    public var source: String
    public var slides: [DouyinMotionSlide]
    public var cookieHeaders: [String: [String: String]]? = nil
}

public protocol DouyinMotionFallback: Sendable {
    func fetch(workID: String, imageCount: Int) async throws -> DouyinMotionSnapshot
}

enum DouyinMotionEnrichment {
    static func shouldAttempt(_ result: MediaResult) -> Bool {
        guard result.platform == .douyin, result.videos.isEmpty, !result.images.isEmpty,
              let id = result.metadata["contentID"], !id.isEmpty,
              id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        // Empty motion by itself is not evidence: ordinary static galleries must not open WebKit.
        return result.images.contains { $0.livePhotoHint == true && $0.motion == nil }
    }

    static func merge(_ snapshot: DouyinMotionSnapshot, into result: MediaResult) -> MediaResult {
        guard snapshot.workID == result.metadata["contentID"], ["rsc", "dom"].contains(snapshot.source) else { return result }
        var updated = result
        for index in updated.images.indices where updated.images[index].motion == nil {
            let image = updated.images[index]
            let matches = snapshot.slides.filter { slide in
                // Keep the original, uncompressed index AND require still-image identity evidence.
                guard slide.sourceIndex == image.sourceIndex else { return false }
                if let left = image.resourceID, let right = slide.resourceID { return left == right }
                return slide.imageURLs.contains { url in image.candidates.contains { sameResource($0.url, url) } }
            }
            guard matches.count == 1, let video = ProviderParsing.jsonObject(matches[0].videoJSON) as? [String: Any],
                  var motion = ImageMotionExtractor.douyin(["video": video], referer: result.resolvedURL) else { continue }
            motion.matchingEvidence = "\(snapshot.source)_source_index_and_still_identity"
            for candidateIndex in motion.candidates.indices {
                let url = motion.candidates[candidateIndex].url.absoluteString
                motion.candidates[candidateIndex].headers.merge(snapshot.cookieHeaders?[url] ?? [:]) { _, new in new }
            }
            updated.images[index].motion = motion
        }
        updated.metadata["liveWebFallback"] = snapshot.source
        return updated
    }

    private static func sameResource(_ left: URL, _ right: URL) -> Bool {
        left.host?.lowercased() == right.host?.lowercased() && left.path == right.path
    }
}
