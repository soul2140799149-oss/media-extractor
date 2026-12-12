import Foundation

public struct URLExtractor: Sendable {
    private static let expression = try! NSRegularExpression(
        pattern: #"https?://[^\s<>\"'\u3000，。；：！？、》】」』”’]+"#,
        options: [.caseInsensitive]
    )
    private static let trailingPunctuation = Set(
        "，。；：！？、》】」』”’　"
    )
    private static let numericEntity = try! NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#)

    private let router: PlatformRouter

    public init(router: PlatformRouter = .init()) {
        self.router = router
    }

    public func extractFirstURL(from text: String) throws -> URL {
        let candidates = extractURLs(from: text)
        guard let first = candidates.first else {
            throw MediaError.invalidURL("没有找到 http 或 https 分享链接。")
        }
        return candidates.first { (try? router.identify($0)) != nil } ?? first
    }

    public func extractFirstSupportedURL(from text: String) -> URL? {
        extractURLs(from: text).first { candidate in
            (try? router.identify(candidate)) != nil
        }
    }

    public func extractURLs(from text: String) -> [URL] {
        let decoded = Self.decodeHTMLEntities(text)
        let nsRange = NSRange(decoded.startIndex..<decoded.endIndex, in: decoded)
        return Self.expression.matches(in: decoded, range: nsRange).compactMap { match -> URL? in
            guard let range = Range(match.range, in: decoded) else { return nil }
            var raw = String(decoded[range])
            while let last = raw.last, Self.trailingPunctuation.contains(last) {
                raw.removeLast()
            }
            return URL(string: raw)
        }
    }

    static func decodeHTMLEntities(_ text: String) -> String {
        guard text.utf8.contains(0x26), text.utf8.contains(0x3B) else { return text }
        var result = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        // Build one output per layer rather than scanning the page again for every entity.
        while result.contains("&#") {
            let input = result
            let range = NSRange(input.startIndex..<input.endIndex, in: input)
            var start = input.startIndex
            var decoded = ""
            numericEntity.enumerateMatches(in: input, options: [], range: range) { match, _, _ in
                guard let match, let full = Range(match.range, in: input),
                      let value = Range(match.range(at: 1), in: input) else { return }
                decoded.append(contentsOf: input[start..<full.lowerBound])
                let token = input[value]
                let hex = token.first == "x"
                if let number = UInt32(hex ? token.dropFirst() : token, radix: hex ? 16 : 10),
                   let scalar = UnicodeScalar(number) {
                    decoded.unicodeScalars.append(scalar)
                }
                start = full.upperBound
            }
            guard start != input.startIndex else { break }
            decoded.append(contentsOf: input[start...])
            result = decoded
        }
        return result
    }
}
