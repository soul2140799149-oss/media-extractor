import Foundation

public struct DouyinMotionSlide: Codable, Sendable {
    public var sourceIndex: Int
    public var imageURLs: [URL]
    public var resourceID: String?
    public var videoJSON: String
    public var livePhotoHint: Bool? = nil
}

public struct DouyinMotionSnapshot: Codable, Sendable {
    public var workID: String
    public var source: String
    public var slides: [DouyinMotionSlide]
    public var cookieHeaders: [String: [String: String]]? = nil
    public var diagnostics: [String: String]? = nil
    public var detailJSON: String? = nil
}

public protocol DouyinMotionFallback: Sendable {
    func fetch(workID: String, result: MediaResult) async throws -> DouyinMotionSnapshot
}

enum DouyinMotionEnrichment {
    static func shouldAttempt(_ result: MediaResult) -> Bool {
        guard result.platform == .douyin, result.videos.isEmpty, !result.images.isEmpty,
              let id = result.metadata["contentID"], !id.isEmpty,
              id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        let path = result.resolvedURL.path.lowercased()
        let isGallery = ["note", "slides", "gallery"].contains(where: path.contains)
        return result.images.contains { $0.isLiveCandidate && $0.motion == nil }
            || (isGallery && result.images.contains { $0.motion == nil })
    }

    static func usableMotionCount(_ result: MediaResult) -> Int {
        result.images.filter {
            !VideoCandidatePolicy.saveable($0.motion?.candidates ?? [], platform: .douyin).isEmpty
        }.count
    }

    static func terminalReason(for snapshot: DouyinMotionSnapshot) -> String? {
        // A transient JS shell can become a normal note at the same URL.
        snapshot.diagnostics?["pageKind"] == "ACCESS_RESTRICTED" ? "ACCESS_RESTRICTED" : nil
    }

    static func merge(_ snapshot: DouyinMotionSnapshot, into result: MediaResult) -> MediaResult {
        guard snapshot.workID == result.metadata["contentID"], ["rsc", "dom"].contains(snapshot.source) else { return result }
        var updated = result
        let slidesByIndex = Dictionary(grouping: snapshot.slides, by: \.sourceIndex)
        for index in updated.images.indices where VideoCandidatePolicy.saveable(
            updated.images[index].motion?.candidates ?? [], platform: .douyin
        ).isEmpty {
            let image = updated.images[index]
            guard let sourceIndex = image.sourceIndex, let slides = slidesByIndex[sourceIndex] else { continue }
            let matches = slides.filter { slide in
                // Keep the original, uncompressed index AND require still-image identity evidence.
                if let left = image.resourceID, let right = slide.resourceID { return left == right }
                return slide.imageURLs.contains { url in image.candidates.contains { sameResource($0.url, url) } }
            }
            guard matches.count == 1 else { continue }
            if matches[0].livePhotoHint == true { updated.images[index].livePhotoHint = true }
            guard let video = ProviderParsing.jsonObject(matches[0].videoJSON) as? [String: Any],
                  var motion = ImageMotionExtractor.douyin(["video": video], referer: result.resolvedURL) else { continue }
            motion.matchingEvidence = "\(snapshot.source)_source_index_and_still_identity"
            for candidateIndex in motion.candidates.indices {
                let url = motion.candidates[candidateIndex].url.absoluteString
                motion.candidates[candidateIndex].headers.merge(snapshot.cookieHeaders?[url] ?? [:]) { _, new in new }
            }
            updated.images[index].motion = motion
        }
        updated.metadata["liveWebFallback"] = snapshot.source
        for (key, value) in snapshot.diagnostics ?? [:] { updated.metadata["motion_" + key] = value }
        return updated
    }

    private static func sameResource(_ left: URL, _ right: URL) -> Bool {
        left.host?.lowercased() == right.host?.lowercased() && left.path == right.path
    }
}
