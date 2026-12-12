import Foundation

struct DouyinHTMLParser {
    func parse(html: String, pageURL: URL) -> DouyinParsedPage {
        let states = embeddedStates(in: html)
        let workID = Self.workID(from: pageURL)
        for state in states {
            if let item = findAweme(in: state.value, targetWorkID: workID) {
                let itemTitle = title(from: item)
                return DouyinParsedPage(
                    item: item,
                    title: itemTitle.isEmpty
                        ? ProviderParsing.metaContent(in: html, names: ["og:title", "description"])
                        : itemTitle,
                    parserPath: state.name,
                    stateCount: states.count,
                    fallbackImages: [],
                    fallbackVideo: nil,
                    workID: workID
                )
            }
        }

        var fallbackImages: [URL] = []
        var fallbackVideo: URL?
        var fallbackTitle = ""
        for script in ProviderParsing.scripts(in: html, type: "application/ld+json") {
            guard let object = ProviderParsing.jsonObject(script) as? [String: Any] else { continue }
            fallbackTitle = title(from: object)
            fallbackImages = ProviderParsing.mediaURLs(in: object["image"])
            fallbackVideo = jsonLDVideo(from: object)
            if !fallbackImages.isEmpty || fallbackVideo != nil { break }
        }
        if fallbackTitle.isEmpty {
            fallbackTitle = ProviderParsing.metaContent(
                in: html,
                names: ["og:title", "description"]
            )
        }
        if fallbackVideo == nil, fallbackImages.isEmpty {
            let value = ProviderParsing.metaContent(
                in: html,
                names: ["og:video", "og:video:url"]
            )
            fallbackVideo = ProviderParsing.normalizedMediaURL(value)
        }
        return DouyinParsedPage(
            item: nil,
            title: fallbackTitle,
            parserPath: states.isEmpty ? "metadata_fallback" : "structured_state_no_item",
            stateCount: states.count,
            fallbackImages: fallbackImages,
            fallbackVideo: fallbackVideo,
            workID: workID
        )
    }

    func embeddedStates(in html: String) -> [(name: String, value: Any)] {
        var result: [(String, Any)] = []
        for id in ["RENDER_DATA", "SIGI_STATE", "__INITIAL_STATE__", "__UNIVERSAL_DATA_FOR_REHYDRATION__"] {
            guard var raw = ProviderParsing.scriptContent(in: html, id: id) else { continue }
            if id == "RENDER_DATA" { raw = raw.removingPercentEncoding ?? raw }
            if let object = ProviderParsing.jsonObject(raw) { result.append((id, object)) }
        }
        for script in ProviderParsing.scripts(in: html) where script.contains("window._ROUTER_DATA") {
            guard let raw = ProviderParsing.balancedObject(in: script, marker: "window._ROUTER_DATA"),
                  let object = ProviderParsing.jsonObject(raw)
            else { continue }
            result.append(("window._ROUTER_DATA", object))
        }
        return result
    }

    func findAweme(in state: Any, targetWorkID: String?) -> [String: Any]? {
        var best: [String: Any]?
        var bestScore = -1
        for item in ProviderParsing.dictionaries(in: state) {
            let itemID = ProviderParsing.firstText(item, keys: "aweme_id", "awemeId", "group_id")
            if let targetWorkID, let itemID, targetWorkID != itemID { continue }
            var score = 0
            if item["aweme_id"] != nil || item["awemeId"] != nil || item["group_id"] != nil { score += 4 }
            if item["desc"] != nil || item["description"] != nil || item["title"] != nil { score += 1 }
            if item["images"] != nil || item["image_list"] != nil || item["image_post_info"] != nil
                || item["imagePostInfo"] != nil || item["video"] != nil { score += 3 }
            if score > bestScore { best = item; bestScore = score }
        }
        return bestScore >= 3 ? best : nil
    }

    func title(from item: [String: Any]) -> String {
        for key in ["desc", "description", "title", "name", "headline"] {
            let value = ProviderParsing.cleanText(item[key])
            if !value.isEmpty { return value }
        }
        return ""
    }

    static func workID(from url: URL) -> String? {
        let components = url.path.split(separator: "/", omittingEmptySubsequences: true)
        for index in 0..<(max(0, components.count - 1)) {
            if ["video", "note", "slides"].contains(components[index].lowercased()) {
                return String(components[index + 1])
            }
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return query.first { ["modal_id", "aweme_id"].contains($0.name) }?.value
    }

    static func shareSlideID(from url: URL) -> String? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0] == "share", parts[1] == "slides" else { return nil }
        return String(parts[2])
    }

    private func jsonLDVideo(from item: [String: Any]) -> URL? {
        for key in ["contentUrl", "embedUrl", "url"] {
            if let url = ProviderParsing.mediaURLs(in: item[key]).first { return url }
        }
        if let video = item["video"] as? [String: Any] { return jsonLDVideo(from: video) }
        return nil
    }
}
