import Foundation
import Testing
@testable import MediaExtractorKit

@Test func extractsSupportedURLFromChineseShareText() throws {
    let text = "说明 https://example.com/help\n今日分享✨ https://www.xhslink.com/o/AbC123，。】）》\""
    #expect(try URLExtractor().extractFirstURL(from: text).absoluteString == "https://www.xhslink.com/o/AbC123")
}

@Test func extractsXHSLinkCNWithEmojiAndNewlines() throws {
    let text = "今日分享✨\n糟糕.ᐟ.ᐟ被白到了\nhttp://xhslink.cn/o/AQGa4zvC5pq\n复制后打开"
    #expect(try URLExtractor().extractFirstURL(from: text).absoluteString == "http://xhslink.cn/o/AQGa4zvC5pq")
}

@Test func rejectsMissingURL() {
    #expect(throws: MediaError.self) {
        try URLExtractor().extractFirstURL(from: "没有链接")
    }
}

@Test("INPUT-04 Chinese trailing punctuation is excluded without changing raw text")
func removesOnlyExternalChinesePunctuationFromCandidate() {
    let raw = "原文 https://v.douyin.com/AbC123/，继续阅读"
    let candidate = URLExtractor().extractFirstSupportedURL(from: raw)
    #expect(candidate?.absoluteString == "https://v.douyin.com/AbC123/")
    #expect(raw.hasSuffix("，继续阅读"))
}

@Test("INPUT-05 first router-supported URL wins over unrelated URLs")
func selectsFirstSupportedCandidate() {
    let raw = "帮助 https://example.com/?next=douyin.com 正文 https://xhslink.com/o/real"
    #expect(URLExtractor().extractFirstSupportedURL(from: raw)?.host == "xhslink.com")
}

@Test("INPUT-06 host names inside an evil query never route")
func queryTextCannotSpoofPlatformHost() {
    let raw = "https://evil.example/?next=https%3A%2F%2Fv.douyin.com%2Fa"
    #expect(URLExtractor().extractFirstSupportedURL(from: raw) == nil)
}

@Test("INPUT-08 manual extraction always re-evaluates the current edited raw text")
func editedRawInputProducesTheNewCandidate() {
    let extractor = URLExtractor()
    let original = extractor.extractFirstSupportedURL(from: "https://v.douyin.com/old")
    let edited = extractor.extractFirstSupportedURL(from: "用户改成 https://xhslink.com/new")
    #expect(original?.host == "v.douyin.com")
    #expect(edited?.host == "xhslink.com")
}
