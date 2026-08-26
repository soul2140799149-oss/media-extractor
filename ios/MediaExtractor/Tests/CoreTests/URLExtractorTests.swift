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
