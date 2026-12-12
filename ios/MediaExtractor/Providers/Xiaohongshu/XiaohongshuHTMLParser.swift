import Foundation

struct XiaohongshuHTMLParser {
    func parse(html: String, pageURL: URL, context suppliedContext: XHSContext? = nil) -> XiaohongshuParsedPage {
        let context = suppliedContext ?? XHSContext(originalInputURL: pageURL, redirectedURL: pageURL)
        let security = securityState(html: html, pageURL: pageURL)
        let states = embeddedStates(in: html)
        let target = context.noteID ?? Self.noteID(from: pageURL)
        var sawMap = false
        for state in states {
            let match = findNote(in: state.value, targetNoteID: target)
            sawMap = sawMap || match.sawMap
            if let note = match.note {
                let noteTitle = title(from: note)
                return XiaohongshuParsedPage(
                    note: note,
                    title: noteTitle.isEmpty
                        ? ProviderParsing.metaContent(in: html, names: ["og:title", "description"])
                        : noteTitle,
                    parserPath: state.name,
                    stateCount: states.count,
                    targetNoteID: target,
                    sawNoteMap: sawMap,
                    suspectedDiscovery: pageURL.path.lowercased().contains("/discovery/"),
                    securityState: security,
                    context: context
                )
            }
        }
        return XiaohongshuParsedPage(
            note: nil,
            title: "",
            parserPath: states.isEmpty ? "missing_initial_state" : "initial_state_no_target",
            stateCount: states.count,
            targetNoteID: target,
            sawNoteMap: sawMap,
            suspectedDiscovery: pageURL.path.lowercased().contains("/discovery/"),
            securityState: security,
            context: context
        )
    }

    func securityState(html: String, pageURL: URL) -> XiaohongshuSecurityState {
        let path = pageURL.path.lowercased()
        if path == "/404" || path.hasPrefix("/404/sec_") { return .redirect }
        let lower = html.lowercased()
        let markers = ["security_block", "xhs_sec_server", "安全验证", "访问异常", "当前笔记暂时无法浏览"]
        if markers.contains(where: { lower.contains($0) }) { return .blockedBody }
        if html.utf8.count < 2_048,
           !lower.contains("__initial_state__"),
           (lower.contains("captcha") || lower.contains("verify") || lower.contains("安全")) {
            return .emptyShell
        }
        return .none
    }

    func embeddedStates(in html: String) -> [(name: String, value: Any)] {
        var result: [(String, Any)] = []
        for id in ["__INITIAL_STATE__", "__NEXT_DATA__"] {
            guard let raw = ProviderParsing.scriptContent(in: html, id: id),
                  let object = ProviderParsing.jsonObject(raw)
            else { continue }
            result.append((id, object))
        }
        // The two marker spellings often refer to the very same assignment.
        // Preserve the parser paths and diagnostic state count without decoding it twice.
        var previous: (raw: String, object: Any)?
        for marker in ["window.__INITIAL_STATE__", "__INITIAL_STATE__="] {
            guard let raw = ProviderParsing.balancedObject(in: html, marker: marker) else { continue }
            if let previous, previous.raw.utf8.elementsEqual(raw.utf8) {
                result.append((marker, previous.object))
                continue
            }
            guard let object = ProviderParsing.jsonObject(ProviderParsing.replaceJavaScriptUndefined(raw)) else { continue }
            previous = (raw, object)
            result.append((marker, object))
        }
        return result
    }

    func findNote(in state: Any, targetNoteID: String?) -> (note: [String: Any]?, sawMap: Bool) {
        var maps: [[String: Any]] = []
        let items = ProviderParsing.dictionaries(in: state)
        for item in items {
            for key in ["noteDetailMap", "note_detail_map"] {
                if let map = unwrapReactive(item[key]) as? [String: Any] { maps.append(map) }
            }
        }
        if !maps.isEmpty {
            if let targetNoteID {
                for map in maps {
                    if let raw = map[targetNoteID],
                       let direct = unwrapNote(raw),
                       Self.noteID(from: direct) == nil || Self.noteID(from: direct) == targetNoteID {
                        return (direct, true)
                    }
                    for value in map.values {
                        if let note = unwrapNote(value), Self.noteID(from: note) == targetNoteID {
                            return (note, true)
                        }
                    }
                }
            }
            let candidates = maps.flatMap { $0.values.compactMap(unwrapNote) }
            if targetNoteID == nil, candidates.count == 1 { return (candidates[0], true) }
        }
        if let targetNoteID {
            for item in items {
                if Self.noteID(from: item) == targetNoteID, looksLikeNote(item) {
                    return (item, !maps.isEmpty)
                }
                if let rawCard = item["noteCard"] ?? item["note_card"],
                   let card = unwrapNote(rawCard),
                   Self.noteID(from: item) == targetNoteID || Self.noteID(from: card) == targetNoteID {
                    return (card, !maps.isEmpty)
                }
            }
            return (nil, !maps.isEmpty)
        }
        return (bestNote(in: items), !maps.isEmpty)
    }

    func title(from note: [String: Any]) -> String {
        let title = ProviderParsing.cleanText(note["title"])
        let description = ProviderParsing.cleanText(note["desc"] ?? note["description"])
        if !title.isEmpty, !description.isEmpty, !title.contains(description) {
            return title + "\n" + description
        }
        if !title.isEmpty { return title }
        if !description.isEmpty { return description }
        return ProviderParsing.cleanText(note["name"] ?? note["headline"])
    }

    static func noteID(from url: URL) -> String? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.count >= 2, ["explore", "note"].contains(parts[0].lowercased()) { return parts[1] }
        if parts.count >= 3, parts[0].lowercased() == "discovery", parts[1].lowercased() == "item" { return parts[2] }
        if parts.count >= 4, parts[0].lowercased() == "user", parts[1].lowercased() == "profile" { return parts[3] }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "noteId" })?.value
    }

    private func bestNote(in items: [[String: Any]]) -> [String: Any]? {
        var best: [String: Any]?
        var bestScore = -1
        for item in items {
            var score = 0
            if item["noteId"] != nil || item["note_id"] != nil || item["id"] != nil { score += 2 }
            if item["title"] != nil || item["desc"] != nil || item["description"] != nil { score += 1 }
            if item["imageList"] != nil || item["image_list"] != nil || item["images"] != nil || item["video"] != nil { score += 4 }
            if score > bestScore { best = item; bestScore = score }
        }
        return bestScore >= 4 ? best : nil
    }

    private func unwrapNote(_ value: Any) -> [String: Any]? {
        guard let dictionary = unwrapReactive(value) as? [String: Any] else { return nil }
        for key in ["note", "noteDetail", "note_detail", "noteCard", "note_card"] {
            if let note = unwrapReactive(dictionary[key]) as? [String: Any] { return note }
        }
        return dictionary
    }

    private func unwrapReactive(_ value: Any?) -> Any? {
        var current = value
        for _ in 0..<8 {
            guard let dictionary = current as? [String: Any] else { return current }
            let wrapper = ["value", "_value", "_rawValue"].first { dictionary[$0] != nil }
            guard let wrapper else { return current }
            current = dictionary[wrapper]
        }
        return current
    }

    private func looksLikeNote(_ value: [String: Any]) -> Bool {
        let keys = Set(value.keys)
        return !keys.isDisjoint(with: ["imageList", "image_list", "images", "video", "title", "desc", "description"])
    }

    private static func noteID(from note: [String: Any]) -> String? {
        ProviderParsing.firstText(note, keys: "noteId", "note_id", "id")
    }
}
