import Foundation
import Testing
@testable import MediaExtractorKit

private func coldItem(
    changeCount: Int = 10,
    raw: String = "分享 https://v.douyin.com/cold",
    key: String = "https://v.douyin.com/cold"
) -> ClipboardExtractionItem {
    ClipboardExtractionItem(
        sourceText: raw,
        supportedURLKey: key,
        observationID: ClipboardObservationID(changeCount: changeCount, contentHash: UInt64(changeCount)),
        observedAt: Date(timeIntervalSince1970: 1)
    )
}

@Test("TEST-COLD-01 first cold auto failure receives exactly one retry identity")
func coldAutoFailureSchedulesOneRetryIdentity() {
    let item = coldItem()
    var gate = TaskGenerationGate()
    var sequence = ExtractionAttemptSequence(processLaunchID: "process")
    let firstGeneration = gate.begin()
    let first = sequence.beginClipboardAuto(generation: firstGeneration, item: item)

    #expect(ColdLaunchRetryPolicy.shouldRetry(
        error: MediaError.missingMedia,
        attempt: first,
        isCurrentGeneration: gate.accepts(firstGeneration),
        latestClipboardObservationID: item.observationID
    ))

    let retryGeneration = gate.begin()
    let retry = sequence.beginInternalRetry(generation: retryGeneration, item: item)
    #expect(first.source == .coldLaunchAuto)
    #expect(first.attemptNumber == 1)
    #expect(retry.source == .internalAutoRetry)
    #expect(retry.attemptNumber == 2)
    #expect(retry.taskGenerationID != first.taskGenerationID)
    #expect(retry.clipboardObservationID == first.clipboardObservationID)
    #expect(retry.supportedURLKey == first.supportedURLKey)
    #expect(!ColdLaunchRetryPolicy.shouldRetry(
        error: MediaError.missingMedia,
        attempt: retry,
        isCurrentGeneration: true,
        latestClipboardObservationID: item.observationID
    ))
}

@Test("TEST-COLD-02 unsupported input and permanent 404/410 never retry")
func permanentColdFailuresDoNotRetry() {
    let item = coldItem()
    var sequence = ExtractionAttemptSequence(processLaunchID: "process")
    let attempt = sequence.beginClipboardAuto(generation: UUID(), item: item)
    for error in [MediaError.unsupportedURL, .httpStatus(404, nil), .httpStatus(410, nil)] {
        #expect(!ColdLaunchRetryPolicy.shouldRetry(
            error: error,
            attempt: attempt,
            isCurrentGeneration: true,
            latestClipboardObservationID: item.observationID
        ))
    }
}

@Test("TEST-COLD-03 manual generation invalidates a waiting internal retry")
func manualWinsOverWaitingRetry() {
    let item = coldItem()
    var gate = TaskGenerationGate()
    var sequence = ExtractionAttemptSequence(processLaunchID: "process")
    _ = sequence.beginClipboardAuto(generation: gate.begin(), item: item)
    let retryGeneration = gate.begin()
    _ = sequence.beginInternalRetry(generation: retryGeneration, item: item)
    let manualGeneration = gate.begin()
    let manual = sequence.beginManual(generation: manualGeneration)
    #expect(!gate.accepts(retryGeneration))
    #expect(gate.accepts(manual.taskGenerationID))
    #expect(manual.source == .manual)
}

@Test("TEST-COLD-04 a newer clipboard observation supersedes retry A")
func latestClipboardWinsOverRetry() {
    let a = coldItem(changeCount: 1)
    let b = coldItem(changeCount: 2, raw: "B https://xhslink.com/b", key: "https://xhslink.com/b")
    #expect(!ColdLaunchRetryPolicy.ownsLatestObservation(
        original: a.observationID,
        latest: b.observationID,
        isCurrentGeneration: true
    ))
}

@Test("TEST-COLD-05 cancellation neither retries nor presents ordinary failure")
func cancellationDoesNotRetryOrPresentFailure() {
    let item = coldItem()
    var sequence = ExtractionAttemptSequence(processLaunchID: "process")
    let attempt = sequence.beginClipboardAuto(generation: UUID(), item: item)
    #expect(!ColdLaunchRetryPolicy.shouldRetry(
        error: MediaError.cancelled,
        attempt: attempt,
        isCurrentGeneration: true,
        latestClipboardObservationID: item.observationID
    ))
    #expect(!ExtractionTaskOutcomePolicy.shouldPresentFailure(isCurrent: true, isCancelled: true))
}

@Test("AUTO and manual derive the same supported key from unchanged raw input")
func autoAndManualInputUseOneURLExtractionRule() throws {
    let raw = "完整文案 https://www.xiaohongshu.com/explore/abc?xsec_token=secret#context 保留"
    var ingestor = ClipboardIngestor()
    let outcome = ingestor.inspect(
        ClipboardSnapshot(hasStrings: true, changeCount: 1, string: raw),
        autoReadEnabled: true,
        isBusy: false,
        currentText: ""
    )
    guard case let .autoExtract(item) = outcome else {
        Issue.record("expected supported clipboard item")
        return
    }
    let manualCandidate = try #require(URLExtractor().extractFirstSupportedURL(from: raw))
    #expect(item.sourceText == raw)
    #expect(item.supportedURLKey == manualCandidate.absoluteString)
}

@Test("diagnostic buffer is bounded and exports only supplied sanitized fields")
func diagnosticBufferIsBounded() {
    let buffer = ColdLaunchDiagnosticBuffer(processLaunchID: "process", maximumEvents: 2)
    buffer.record(ColdLaunchDiagnosticEvent(event: "one", rawInputHash: ColdLaunchDiagnosticBuffer.hash("secret")))
    buffer.record(ColdLaunchDiagnosticEvent(event: "two", supportedHost: "v.douyin.com"))
    buffer.record(ColdLaunchDiagnosticEvent(event: "three", httpStatusCode: 200))
    #expect(buffer.snapshot().map(\.event) == ["two", "three"])
    let exported = buffer.exportText()
    #expect(exported.contains("processLaunchID=process"))
    #expect(!exported.contains("event=one"))
    #expect(!exported.contains("secret"))
}
