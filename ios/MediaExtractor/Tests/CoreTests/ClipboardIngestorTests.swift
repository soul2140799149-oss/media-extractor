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

private func unsupportedObservation(_ outcome: ClipboardInspection) -> ClipboardObservationID? {
    guard case let .unsupported(observationID) = outcome else { return nil }
    return observationID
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
    let retry = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/ready"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(retry)?.supportedURLKey == "https://v.douyin.com/ready")
}

@Test func cb04UnsupportedTextIsIgnored() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "ordinary text"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(unsupportedObservation(outcome)?.changeCount == 1)
}

@Test("INPUT-01 / PLATFORM-06 Douyin raw share text is retained")
func cb05DouyinShareTextStartsAutomaticExtraction() {
    var ingestor = ClipboardIngestor()
    let raw = "今天发现一个作品\n3.45 复制打开抖音，看看【作品】\nhttps://v.douyin.com/abc/\n复制此链接，打开抖音搜索！"
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: raw), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(outcome)?.sourceText == raw)
    #expect(extractedItem(outcome)?.normalizedURL == "https://v.douyin.com/abc/")
}

@Test("INPUT-02/03 / PLATFORM-07 XHS raw text and query are retained")
func cb06XHSContextQueryIsPreserved() {
    var ingestor = ClipboardIngestor()
    let raw = "分享笔记\nhttps://www.xiaohongshu.com/explore/abc?xsec_token=ABC&xsec_source=pc_feed#fragment\n打开小红书查看"
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: raw), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(outcome)?.sourceText == raw)
    #expect(extractedItem(outcome)?.supportedURLKey == "https://www.xiaohongshu.com/explore/abc?xsec_token=ABC&xsec_source=pc_feed#fragment")
}

@Test("PLATFORM-05 clipboard ignores removed platform URLs")
func cb07RemovedPlatformURLIsIgnored() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://x.com/user/status/123"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(unsupportedObservation(outcome) != nil)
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

@Test("AUTO-03 re-copying the same raw text creates a new observation")
func cb13SameContentWithNewChangeCountMayRunAgain() {
    var ingestor = ClipboardIngestor()
    let text = "https://www.xiaohongshu.com/explore/abc"
    let first = extractedItem(ingestor.inspect(MockPasteboard(changeCount: 100, string: text), autoReadEnabled: true, isBusy: false, currentText: ""))
    if let first {
        ingestor.markAutoAttempt(first)
        ingestor.markAutoAttemptCompleted(first)
    }
    let second = extractedItem(ingestor.inspect(MockPasteboard(changeCount: 101, string: text), autoReadEnabled: true, isBusy: false, currentText: ""))
    #expect(first?.supportedURLKey == second?.supportedURLKey)
    #expect(first?.observationID != second?.observationID)
}

@Test("AUTO-01/02 the same observation starts exactly once across lifecycle events")
func cb14SameObservationDoesNotStartAgain() throws {
    var ingestor = ClipboardIngestor()
    let pasteboard = MockPasteboard(changeCount: 100, string: "https://v.douyin.com/repeat")
    let first = try #require(extractedItem(ingestor.inspect(pasteboard, autoReadEnabled: true, isBusy: false, currentText: "")))
    ingestor.markAutoAttempt(first)
    let second = ingestor.inspect(pasteboard, autoReadEnabled: true, isBusy: true, currentText: "")
    #expect(second == .unchanged)
    #expect(ingestor.lastStartedAutoAttemptID == first.autoAttemptID)
}

@Test func cb15DifferentURLMayRunAfterPreviousFailure() throws {
    var ingestor = ClipboardIngestor()
    let first = try #require(extractedItem(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://xhslink.com/first"), autoReadEnabled: true, isBusy: false, currentText: "")))
    ingestor.markAutoAttempt(first)
    let second = ingestor.inspect(MockPasteboard(changeCount: 2, string: "https://xhslink.com/second"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(second)?.normalizedURL.hasSuffix("/second") == true)
}

@Test func cb16NormalizationRemovesDefaultPortAndPreservesFragment() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://V.DOUYIN.COM:443/abc/#fragment"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(extractedItem(outcome)?.normalizedURL == "https://v.douyin.com/abc/#fragment")
}

@Test func cb17AnotherRemovedPlatformHostIsIgnored() {
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://twitter.com/home"), autoReadEnabled: true, isBusy: false, currentText: "")
    #expect(unsupportedObservation(outcome) != nil)
}

@Test func cb18AttemptStoresURLAndObservationTime() throws {
    var ingestor = ClipboardIngestor()
    let date = Date(timeIntervalSince1970: 1234)
    let item = try #require(extractedItem(ingestor.inspect(MockPasteboard(changeCount: 1, string: "https://v.douyin.com/a"), autoReadEnabled: true, isBusy: false, currentText: "", now: date)))
    ingestor.markAutoAttempt(item)
    #expect(ingestor.lastAutoAttemptedURL == "https://v.douyin.com/a")
    #expect(ingestor.lastAutoAttemptedAt == date)
}

@Test("INPUT-07 a new unsupported observation never reuses the old candidate")
func unsupportedObservationClearsCandidateAtTheBoundary() throws {
    var ingestor = ClipboardIngestor()
    let first = try #require(extractedItem(ingestor.inspect(
        MockPasteboard(changeCount: 1, string: "https://v.douyin.com/old"),
        autoReadEnabled: true,
        isBusy: false,
        currentText: ""
    )))
    ingestor.markAutoAttempt(first)
    let unsupported = ingestor.inspect(
        MockPasteboard(changeCount: 2, string: "plain clipboard text"),
        autoReadEnabled: true,
        isBusy: true,
        currentText: first.sourceText
    )
    #expect(unsupportedObservation(unsupported)?.changeCount == 2)
    #expect(extractedItem(unsupported) == nil)
    #expect(ingestor.currentSupportedURLKey == nil)
}

@Test("AUTO-06/07 running extraction keeps only each latest supported observation")
func busyInspectionReturnsTheLatestPendingIdentity() throws {
    var ingestor = ClipboardIngestor()
    let b = try #require(extractedItem(ingestor.inspect(
        MockPasteboard(changeCount: 2, string: "B https://v.douyin.com/b"),
        autoReadEnabled: true,
        isBusy: true,
        currentText: "A"
    )))
    let c = try #require(extractedItem(ingestor.inspect(
        MockPasteboard(changeCount: 3, string: "C https://xhslink.com/c"),
        autoReadEnabled: true,
        isBusy: true,
        currentText: "A"
    )))
    #expect(b.observationID.changeCount == 2)
    #expect(c.observationID.changeCount == 3)
    #expect(c.sourceText.hasPrefix("C "))
}

@Test("AUTO-08 latest unsupported observation is explicit so pending can be cleared")
func busyUnsupportedObservationIsNotCollapsedIntoUnchanged() {
    var ingestor = ClipboardIngestor()
    _ = ingestor.inspect(
        MockPasteboard(changeCount: 2, string: "https://v.douyin.com/b"),
        autoReadEnabled: true,
        isBusy: true,
        currentText: "A"
    )
    let latest = ingestor.inspect(
        MockPasteboard(changeCount: 3, string: "ordinary text C"),
        autoReadEnabled: true,
        isBusy: true,
        currentText: "A"
    )
    #expect(unsupportedObservation(latest)?.changeCount == 3)
}

@Test("AUTO-11 auto dedupe state is process-local value state")
func autoDedupeStateIsNotPersisted() throws {
    var firstProcess = ClipboardIngestor()
    let item = try #require(extractedItem(firstProcess.inspect(
        MockPasteboard(changeCount: 7, string: "https://v.douyin.com/a"),
        autoReadEnabled: true,
        isBusy: false,
        currentText: ""
    )))
    firstProcess.markAutoAttempt(item)
    let newProcess = ClipboardIngestor()
    #expect(newProcess.lastStartedAutoAttemptID == nil)
    #expect(newProcess.lastCompletedAutoAttemptID == nil)
}

@Test("cold clipboard confirmation accepts an unchanged stable observation")
func clipboardStabilityAcceptsMatchingReads() {
    let initial = ClipboardSnapshot(hasStrings: true, changeCount: 7, string: "https://v.douyin.com/a")
    let selected = ClipboardStabilityPolicy.select(initial: initial, confirmation: initial)
    #expect(selected.snapshot == initial)
    #expect(selected.isStable)
    #expect(!selected.usedLatestObservation)
}

@Test("cold clipboard confirmation uses the newest changed observation")
func clipboardStabilityUsesLatestObservation() {
    let initial = ClipboardSnapshot(hasStrings: true, changeCount: 7, string: "https://v.douyin.com/a")
    let latest = ClipboardSnapshot(hasStrings: true, changeCount: 8, string: "https://xhslink.com/b")
    let selected = ClipboardStabilityPolicy.select(initial: initial, confirmation: latest)
    #expect(selected.snapshot == latest)
    #expect(!selected.isStable)
    #expect(selected.usedLatestObservation)
}

@Test("cold clipboard confirmation can recover when the first read is unavailable")
func clipboardStabilityRecoversFromUnavailableFirstRead() {
    let initial = ClipboardSnapshot(hasStrings: false, changeCount: 7, string: nil)
    let latest = ClipboardSnapshot(hasStrings: true, changeCount: 7, string: "https://v.douyin.com/ready")
    let selected = ClipboardStabilityPolicy.select(initial: initial, confirmation: latest)
    #expect(selected.snapshot == latest)
    #expect(selected.usedLatestObservation)
}
