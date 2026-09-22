import Foundation
import Testing
@testable import MediaExtractorKit

@Test("AUTO-001/002 unlimited sequential retries reach third and ninth attempt") @MainActor
func continuousRetryReachesSuccess() async throws {
    for target in [3, 9] {
        var calls: [Int] = [], delays: [UInt64] = []
        try await ContinuousExtractionRetry.run { number in
            calls.append(number); return number < target
        } waiting: { _ in } sleep: { delays.append($0) }
        #expect(calls == Array(1...target))
        #expect(delays.count == target - 1)
        #expect(delays.prefix(3) == [800_000_000, 1_200_000_000, 1_800_000_000].prefix(target - 1))
        #expect(delays.dropFirst(3).allSatisfy { $0 == 3_000_000_000 })
    }
}

@Test("AUTO-003/005 cancellation joins the old task before new input or foreground resume") @MainActor
func retryCancellationAndResume() async throws {
    var count = 0
    var next = 1
    let first = Task { @MainActor in
        try await ContinuousExtractionRetry.run { _ in count += 1; return true }
            waiting: { next = $0 + 1 }
    }
    while count == 0 { await Task.yield() }
    first.cancel()
    _ = await first.result
    let stopped = count
    try await ContinuousExtractionRetry.run(startingAt: next) { attempt in
        #expect(attempt == 2); count += 1; return false
    } waiting: { _ in Issue.record("success must not retry") }
    #expect(count == stopped + 1)
    var gate = TaskGenerationGate()
    let old = gate.begin(); let latest = gate.begin()
    #expect(!gate.accepts(old)); #expect(gate.accepts(latest))
}

@Test("AUTO-004 terminal errors stop; transient empty, network, 403 and 5xx may retry")
func retryErrorClassification() {
    let terminal: [MediaError] = [.unsupportedURL, .invalidURL("bad"), .httpStatus(404, nil), .httpStatus(410, nil), .permissionDenied, .parse("作品已删除"), .webFallbackRequired("需要安全验证")]
    for error in terminal {
        #expect(!ContinuousExtractionRetry.isRetryable(error))
    }
    let transient: [MediaError] = [.missingMedia, .network("offline"), .timeout, .httpStatus(503, nil), .httpStatus(403, nil), .parse("未找到结构化状态")]
    for error in transient {
        #expect(ContinuousExtractionRetry.isRetryable(error))
    }
    #expect(!ContinuousExtractionRetry.isRetryable(URLError(.cancelled)))
}

@Test("terminal provider error ends the retry driver without a delay or second attempt") @MainActor
func terminalEndsRetryDriver() async throws {
    var calls = 0
    try await ContinuousExtractionRetry.run { _ in
        calls += 1
        return ContinuousExtractionRetry.isRetryable(MediaError.parse("作品已删除"))
    } waiting: { _ in Issue.record("terminal entered wait") }
      sleep: { _ in Issue.record("terminal scheduled another attempt") }
    #expect(calls == 1)
}

@Test("AUTO-006 success causes no requests during a further ten seconds") @MainActor
func successStopsRequests() async throws {
    var calls = 0
    try await ContinuousExtractionRetry.run { _ in calls += 1; return false } waiting: { _ in Issue.record("unexpected retry") }
    try await Task.sleep(nanoseconds: 10_000_000_000)
    #expect(calls == 1)
}
