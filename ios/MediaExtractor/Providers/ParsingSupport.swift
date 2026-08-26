import Foundation

enum ProviderParsing {
    static let allowedMediaKeys = [
        "url", "url_list", "urlList", "UrlList", "src", "backup_url", "backupUrls",
        "master_url", "masterUrl", "play_addr", "playAddr", "download_addr",
        "downloadAddr", "uri", "data", "value",
    ]

    static func jsonObject(_ source: String) -> Any? {
        guard let data = source.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    static func dictionaries(in value: Any, maximumDepth: Int = 64) -> [[String: Any]] {
        var result: [[String: Any]] = []
        func walk(_ current: Any, depth: Int) {
            guard depth <= maximumDepth else { return }
            if let dictionary = current as? [String: Any] {
                result.append(dictionary)
                for child in dictionary.values { walk(child, depth: depth + 1) }
            } else if let array = current as? [Any] {
                for child in array { walk(child, depth: depth + 1) }
            }
        }
        walk(value, depth: 0)
        return result
    }

    static func firstText(_ value: Any?, keys: String...) -> String? {
        guard let dictionary = value as? [String: Any] else { return nil }
        for key in keys {
            if let text = dictionary[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let number = dictionary[key] as? NSNumber {
                return number.stringValue
            }
        }
        return nil
    }

    static func firstInt(_ value: Any?, keys: String...) -> Int? {
        guard let text = firstText(value, keys: keys), let number = Int(text), number > 0 else { return nil }
        return number
    }

    private static func firstText(_ value: Any?, keys: [String]) -> String? {
        guard let dictionary = value as? [String: Any] else { return nil }
        for key in keys {
            if let text = dictionary[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let number = dictionary[key] as? NSNumber { return number.stringValue }
        }
        return nil
    }

    static func bool(_ value: Any?, keys: String...) -> Bool? {
        guard let dictionary = value as? [String: Any] else { return nil }
        for key in keys where dictionary[key] != nil {
            if let bool = dictionary[key] as? Bool { return bool }
            if let number = dictionary[key] as? NSNumber { return number.boolValue }
            if let text = dictionary[key] as? String {
                switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "1", "true", "yes": return true
                case "0", "false", "no": return false
                default: return nil
                }
            }
        }
        return nil
    }

    static func cleanText(_ value: Any?) -> String {
        guard let value else { return "" }
        let decoded = URLExtractor.decodeHTMLEntities(String(describing: value))
        return decoded
            .replacingOccurrences(of: #"[ \t\r\f\v]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedMediaURL(_ value: Any?, forceHTTPS: Bool = false) -> URL? {
        guard var raw = value as? String else { return nil }
        raw = URLExtractor.decodeHTMLEntities(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            .replacingOccurrences(of: "\\u002F", with: "/")
            .replacingOccurrences(of: "\\/", with: "/")
        if raw.hasPrefix("//") { raw = "https:" + raw }
        if forceHTTPS, raw.lowercased().hasPrefix("http://") {
            raw = "https://" + raw.dropFirst("http://".count)
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url
    }

    static func mediaURLs(
        in value: Any?,
        forceHTTPS: Bool = false,
        maximumDepth: Int = 5,
        maximumNodes: Int = 200
    ) -> [URL] {
        var found: [URL] = []
        var seen: Set<String> = []
        var nodes = 0
        func walk(_ current: Any?, depth: Int) {
            nodes += 1
            guard nodes <= maximumNodes, depth <= maximumDepth, let current else { return }
            if let string = current as? String {
                if let url = normalizedMediaURL(string, forceHTTPS: forceHTTPS), seen.insert(url.absoluteString).inserted {
                    found.append(url)
                }
                return
            }
            if let array = current as? [Any] {
                for child in array { walk(child, depth: depth + 1) }
                return
            }
            if let dictionary = current as? [String: Any] {
                for key in allowedMediaKeys where dictionary[key] != nil {
                    walk(dictionary[key], depth: depth + 1)
                }
            }
        }
        walk(value, depth: 0)
        return found
    }

    static func rankImageCandidates(_ candidates: [ImageCandidate], limit: Int = 12) -> [ImageCandidate] {
        var seen: Set<String> = []
        return candidates.enumerated().sorted { left, right in
            let leftKey = (left.element.priority, -((left.element.width ?? 0) * (left.element.height ?? 0)), -(left.element.dataSize ?? 0), left.offset)
            let rightKey = (right.element.priority, -((right.element.width ?? 0) * (right.element.height ?? 0)), -(right.element.dataSize ?? 0), right.offset)
            return leftKey < rightKey
        }.compactMap { pair in
            guard seen.insert(pair.element.url.absoluteString).inserted else { return nil }
            return pair.element
        }.prefix(limit).map { $0 }
    }

    static func rankVideoVariants(_ candidates: [VideoVariant], limit: Int = 60) -> [VideoVariant] {
        var seen: Set<String> = []
        return candidates.enumerated().sorted { left, right in
            let leftKey = (left.element.priority, -((left.element.width ?? 0) * (left.element.height ?? 0)), -(left.element.bitrate ?? 0), -(left.element.dataSize ?? 0), left.offset)
            let rightKey = (right.element.priority, -((right.element.width ?? 0) * (right.element.height ?? 0)), -(right.element.bitrate ?? 0), -(right.element.dataSize ?? 0), right.offset)
            return leftKey < rightKey
        }.compactMap { pair in
            guard seen.insert(pair.element.url.absoluteString).inserted else { return nil }
            return pair.element
        }.prefix(limit).map { $0 }
    }

    static func scriptContent(in html: String, id: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: id)
        let pattern = #"(?is)<script\b(?=[^>]*\bid\s*=\s*[\"']"# + escaped + #"[\"'])[^>]*>(.*?)</script>"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let range = Range(match.range(at: 1), in: html)
        else { return nil }
        return String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func scripts(in html: String, type: String? = nil) -> [String] {
        let typeLookahead = type.map {
            #"(?=[^>]*\btype\s*=\s*[\"']"# + NSRegularExpression.escapedPattern(for: $0) + #"[\"'])"#
        } ?? ""
        let pattern = #"(?is)<script\b"# + typeLookahead + #"[^>]*>(.*?)</script>"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return expression.matches(in: html, range: range).compactMap { match in
            Range(match.range(at: 1), in: html).map { String(html[$0]) }
        }
    }

    static func balancedObject(in source: String, marker: String) -> String? {
        guard let markerRange = source.range(of: marker),
              let start = source[markerRange.upperBound...].firstIndex(of: "{")
        else { return nil }
        var depth = 0
        var quote: Character?
        var escaped = false
        var index = start
        while index < source.endIndex {
            let character = source[index]
            if let currentQuote = quote {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == currentQuote { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return String(source[start...index]) }
            }
            index = source.index(after: index)
        }
        return nil
    }

    static func metaContent(in html: String, names: [String]) -> String {
        for name in names {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let patterns = [
                #"(?is)<meta\b(?=[^>]*(?:property|name)\s*=\s*[\"']"# + escaped + #"[\"'])(?=[^>]*content\s*=\s*[\"']([^\"']*)[\"'])[^>]*>"#,
                #"(?is)<meta\b(?=[^>]*content\s*=\s*[\"']([^\"']*)[\"'])(?=[^>]*(?:property|name)\s*=\s*[\"']"# + escaped + #"[\"'])[^>]*>"#,
            ]
            for pattern in patterns {
                guard let expression = try? NSRegularExpression(pattern: pattern),
                      let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
                      let range = Range(match.range(at: 1), in: html)
                else { continue }
                return cleanText(String(html[range]))
            }
        }
        return ""
    }

    static func replaceJavaScriptUndefined(_ source: String) -> String {
        var output = ""
        var index = source.startIndex
        var quote: Character?
        var escaped = false
        while index < source.endIndex {
            let character = source[index]
            if let currentQuote = quote {
                output.append(character)
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == currentQuote { quote = nil }
                index = source.index(after: index)
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                output.append(character)
                index = source.index(after: index)
                continue
            }
            if source[index...].hasPrefix("undefined") {
                let end = source.index(index, offsetBy: "undefined".count)
                let before = index > source.startIndex ? source[source.index(before: index)] : " "
                let after = end < source.endIndex ? source[end] : " "
                let isIdentifier: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
                if !isIdentifier(before), !isIdentifier(after) {
                    output.append(contentsOf: "null")
                    index = end
                    continue
                }
            }
            output.append(character)
            index = source.index(after: index)
        }
        return output
    }

    static func mapNetworkError(_ error: Error) -> MediaError {
        if let mediaError = error as? MediaError { return mediaError }
        guard let networkError = error as? NetworkError else {
            return .network(error.localizedDescription)
        }
        switch networkError {
        case .timeout: return .timeout
        case let .httpStatus(status, contentType): return .httpStatus(status, contentType)
        case let .invalidContentType(contentType): return .invalidContentType(contentType)
        case .cancelled: return .cancelled
        case .redirectLoop, .tooManyRedirects, .missingRedirectLocation:
            return .redirectFailed(networkError.localizedDescription)
        default: return .network(networkError.localizedDescription)
        }
    }
}
