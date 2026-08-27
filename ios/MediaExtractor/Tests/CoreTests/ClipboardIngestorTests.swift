import Foundation
import Testing
@testable import MediaExtractorKit

private struct MockPasteboard: PasteboardProviding {
    var hasStrings: Bool = true
    var changeCount: Int
    var string: String?
}

private func extractedItem(_ outcome: ClipboardInspection) -> ClipboardExtractionItem? {
    switch outcome {
    case let .autoExtract(item), let .queued(item): item
    default: nil
    }
}

@Test func cb01UnchangedPasteboardDoesNotReadAgain() {
    var ingestor = ClipboardIngestor(lastSeenPasteboardChangeCount: 7)
    #expect(ingestor.inspect(MockPasteboard(changeCount: 7, string: "https://v.douyin.com/a"), autoReadEnabled: true, isBusy: false, currentText: "") == .unchanged)
}

@Test func cb02DisabledAutoReadIsIgnored() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/a"), autoReadEnabled: false, isBusy: false, currentText: "") == .ignored)
}

@Test func cb03UnavailableProgrammaticReadIsReported() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(MockPasteboard(changeCount: 1, string: nil), autoReadEnabled: true, isBusy: false, currentText: "") == .readUnavailable)
}

@Test func cb04UnsupportedTextIsIgnored() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(MockPasteboard(changeCount: 1, string: "ordinary text"), autoReadEnabled: true, isBusy: false, currentText: "") == .ignored)
}

@Test("PLATFORM-06 clipboard starts Douyin extraction")
func cb05DouyinShareTextStartsAutomaticExtraction() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "打开抖音 https://v.douyin.com/abc/ 标题"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(outcome)?.normalizedURL == "https://v.douyin.com/abc/")
}

@Test("PLATFORM-07 clipboard starts Xiaohongshu extraction")
func cb06XHSContextQueryIsPreserved() {
    var ingestor = ClipboardIngestor()
    let value = "https://www.xiaohongshu.com/explore/abc?xsec_token=TOKEN=&xsec_source=pc_share#fragment"
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: value), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(outcome)?.normalizedURL == "https://www.xiaohongshu.com/explore/abc?xsec_token=TOKEN=&xsec_source=pc_share")
}

@Test("PLATFORM-05 clipboard ignores removed platform URLs")
func cb07RemovedPlatformURLIsIgnored() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://x.com/user/status/123"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(outcome == .ignored)
}

@Test func cb08FirstSupportedURLWinsAfterUnsupportedURL() {
    var ingestor = ClipboardIngestor()
    let text = "https://example.com/nope then https://xhslink.com/a"
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: text), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(outcome)?.normalizedURL == "https://xhslink.com/a")
}

@Test func cb09FocusedManualEditorIsNotOverwritten() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/a"), autoReadEnabled: true, isBusy: false, currentText: "manual draft", isEditorFocused: true) == .ignored)
}

@Test func cb10FocusedEmptyEditorMayAcceptClipboard() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/a"), autoReadEnabled: true, isBusy: false, currentText: "", isEditorFocused: true)
    #expect(extractedItem(outcome) != nil)
}

@Test func cb11BusyTaskQueuesSupportedURL() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://xhslink.com/queued"), autoReadEnabled: true, isBusy: true, currentText: "current")
    guard case .queued = outcome else { Issue.record("expected queued clipboard item"); return }
}

@Test func cb12LaterBusyClipboardObservationProducesLatestQueueItem() {
    var ingestor = ClipboardIngestor()
    _ = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/first"), autoReadEnabled: true, isBusy: true, currentText: "")
    let latest = ingestor.inspect(MockPasteboard(changeCount: 2, string: "https://xhslink.com/latest"), autoReadEnabled: true, isBusy: true, currentText: "")
    #expect(extractedItem(latest)?.normalizedURL == "https://xhslink.com/latest")
}

@Test func cb13DuplicateClipboardHashIsIgnored() {
    var ingestor = ClipboardIngestor()
    let text = "https://www.xiaohongshu.com/explore/abc"
    _ = ingestor.inspect(MockPasteboard(changeCount: 1, string: text), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(ingestor.inspect(MockPasteboard(changeCount: 2, string: text), autoReadEnabled: true, isBusy: false, currentText: "") == .unchanged)
}

@Test func cb14SameAttemptedURLDoesNotRetryAfterForegroundActivation() throws {
    var ingestor = ClipboardIngestor()
    let first = try #require(extractedItem(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/repeat"), autoReadEnabled: true, isBusy: false, currentText: "")))
    ingestor.markAutoAttempt(first)
    let second = ingestor.inspect(MockPasteboard(changeCount: 2, string: "新标题 https://v.douyin.com/repeat"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(second == .unchanged)
}

@Test func cb15DifferentURLMayRunAfterPreviousFailure() throws {
    var ingestor = ClipboardIngestor()
    let first = try #require(extractedItem(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://xhslink.com/first"), autoReadEnabled: true, isBusy: false, currentText: "")))
    ingestor.markAutoAttempt(first)
    let second = ingestor.inspect(MockPasteboard(changeCount: 2, string: "https://xhslink.com/second"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(second)?.normalizedURL.hasSuffix("/second") == true)
}

@Test func cb16NormalizationRemovesDefaultPortAndFragment() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://V.DOUYIN.COM:443/abc/#fragment"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(outcome)?.normalizedURL == "https://v.douyin.com/abc/")
}

@Test func cb17AnotherRemovedPlatformHostIsIgnored() {
    var ingestor = ClipboardIngestor()
    #expect(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://twitter.com/home"), autoReadEnabled: true, isBusy: false, currentText: "") == .ignored)
}

@Test func cb18AttemptStoresURLAndObservationTime() throws {
    var ingestor = ClipboardIngestor()
    let date = Date(timeIntervalSince1970: 1234)
    let item = try #require(extractedItem(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/a"), autoReadEnabled: true, isBusy: false, currentText: "", now: date)))
    ingestor.markAutoAttempt(item)
    #expect(ingestor.lastAutoAttemptedURL == "https://v.douyin.com/a")
    #expect(ingestor.lastAutoAttemptedAt == date)
}
