import Foundation

enum DouyinSlidesMotion {
    static func endpoint(for result: MediaResult) -> URL? {
        guard result.images.contains(where: { $0.livePhotoHint == true && $0.motion == nil }),
              let id = result.metadata["contentID"], !id.isEmpty,
              id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        var url = URLComponents(string: "https://www.iesdouyin.com/web/api/v2/aweme/slidesinfo/")!
        url.queryItems = [URLQueryItem(name: "aweme_id", value: id)]
        return url.url
    }

    static func merge(_ data: Data, into images: [ImageAsset], referer: URL, expectedContentID: String? = nil) throws -> [ImageAsset] {
        let json = try JSONSerialization.jsonObject(with: data)
        // Accept only explicit arrays, never a flattened list of videos.
        let containers = ProviderParsing.dictionaries(in: json, maximumDepth: 8)
        if let expectedContentID,
           containers.contains(where: {
               guard let id = ProviderParsing.firstText($0, keys: "aweme_id", "awemeId") else { return false }
               return id != expectedContentID
           }) { return images }
        let slides = containers.flatMap { container -> [[String: Any]] in
            for key in ["slides", "images", "image_list"] {
                if let entries = container[key] as? [[String: Any]] { return entries }
            }
            return []
        }
        return images.map { image in
            guard image.livePhotoHint == true, image.motion == nil else { return image }
            let identityMatches = slides.filter {
                guard let id = image.resourceID else { return false }
                guard images.filter({ $0.resourceID == id }).count == 1 else { return false }
                return ProviderParsing.firstText($0, keys: "resource_id", "resourceId", "uri", "url_key", "image_id") == id
            }
            // A conflicting explicit identity is never overridden by an index.
            let indexMatches = slides.filter {
                let index = ProviderParsing.firstText($0, keys: "sourceIndex", "source_index").flatMap(Int.init)
                guard let index, let sourceIndex = image.sourceIndex, index == sourceIndex else { return false }
                let id = ProviderParsing.firstText($0, keys: "resource_id", "resourceId", "uri", "url_key", "image_id")
                return id == nil || image.resourceID == nil || id == image.resourceID
            }
            let matches = identityMatches.isEmpty ? indexMatches : identityMatches
            guard matches.count == 1,
                  var motion = ImageMotionExtractor.douyin(matches[0], referer: referer) else { return image }
            motion.matchingEvidence = identityMatches.isEmpty ? "slides_explicit_source_index" : "slides_resource_identity"
            var updated = image
            updated.motion = motion
            return updated
        }
    }
}
