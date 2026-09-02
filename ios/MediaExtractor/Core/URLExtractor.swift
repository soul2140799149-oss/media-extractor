import Foundation

public struct URLExtractor: Sendable {
    private static let expression = try! NSRegularExpression(
        pattern: #"https?://[^\s<>\"'\u3000，。；：！？、》】」』”’]+"#,
        options: [.caseInsensitive]
    )
    private static let trailingPunctuation = Set(
        "，。；：！？、》】」』”’　"
    )

    private let router: PlatformRouter

    public init(router: PlatformRouter = .init()) {
        self.router = router
    }

    public func extractFirstURL(from text: String) throws -> URL {
        let candidates = extractURLs(from: text)
        guard let first = candidates.first else {
            throw MediaError.invalidURL("没有找到 http 或 https 分享链接。")
        }
        return extractFirstSupportedURL(from: text) ?? first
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
        var result = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        let numeric = try! NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#)
        while true {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            guard let match = numeric.firstMatch(in: result, range: range),
                  let fullRange = Range(match.range(at: 0), in: result),
                  let valueRange = Range(match.range(at: 1), in: result)
            else { break }
            let token = String(result[valueRange])
            let radix = token.lowercased().hasPrefix("x") ? 16 : 10
            let digits = radix == 16 ? String(token.dropFirst()) : token
            guard let value = UInt32(digits, radix: radix), let scalar = UnicodeScalar(value) else {
                result.replaceSubrange(fullRange, with: "")
                continue
            }
            result.replaceSubrange(fullRange, with: String(Character(scalar)))
        }
        return result
    }
}
