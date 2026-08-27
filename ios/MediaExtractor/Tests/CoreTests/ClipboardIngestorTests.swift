import Foundation
import Testing
@testable import MediaExtractorKit

private struct MockPasteboard: PasteboardProviding {
    var hasStrings: Bool
    var changeCount: Int
    var string: String?
}

@Test func unchangedPasteboardDoesNotReadAgain() {
    var ingestor = ClipboardIngestor(lastSeenPasteboardChangeCount: 7)
    let result = ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 7, string: "https://v.douyin.com/a"),
        autoReadEnabled: true, isBusy: false, currentText: ""
    )
    #expect(result == .unchanged)
}

@Test func changedDouyinClipboardAutoFillsCompleteShareText() {
    var ingestor = ClipboardIngestor()
    let text = "复制此链接，打开抖音看看 https://v.douyin.com/abc/ 作品标题"
    #expect(ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 1, string: text),
        autoReadEnabled: true, isBusy: false, currentText: ""
    ) == .autoFill(text))
}

@Test func changedXHSClipboardAutoFillsCompleteShareText() {
    var ingestor = ClipboardIngestor()
    let text = "小红书分享内容 https://xhslink.com/a 标题和作者"
    #expect(ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 2, string: text),
        autoReadEnabled: true, isBusy: false, currentText: ""
    ) == .autoFill(text))
}

@Test func unsupportedClipboardTextIsIgnored() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 3, string: "ordinary text"),
        autoReadEnabled: true, isBusy: false, currentText: ""
    ) == .ignored)
}

@Test func activeTaskPreventsClipboardOverwrite() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 4, string: "https://v.douyin.com/a"),
        autoReadEnabled: true, isBusy: true, currentText: "current"
    ) == .ignored)
}

@Test func duplicateClipboardHashIsIgnoredEvenWhenChangeCountChanges() {
    var ingestor = ClipboardIngestor()
    let text = "https://www.xiaohongshu.com/explore/abc"
    _ = ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 5, string: text),
        autoReadEnabled: true, isBusy: false, currentText: ""
    )
    #expect(ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 6, string: text),
        autoReadEnabled: true, isBusy: false, currentText: ""
    ) == .unchanged)
}

@Test func unavailableProgrammaticClipboardReadIsReported() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(
        MockPasteboard(hasStrings: true, changeCount: 8, string: nil),
        autoReadEnabled: true, isBusy: false, currentText: ""
    ) == .readUnavailable)
}
