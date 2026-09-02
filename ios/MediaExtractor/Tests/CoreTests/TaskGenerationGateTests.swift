import Foundation
import Testing
@testable import MediaExtractorKit

@Test("AUTO-04 internal retry keeps observation identity but receives a new generation")
func internalRetryIdentityIsSeparateFromClipboardDedupe() {
    let observation = ClipboardObservationID(changeCount: 100, contentHash: 42)
    let attempt = ClipboardAutoAttemptID(
        observationID: observation,
        supportedURLKey: "https://v.douyin.com/a"
    )
    var gate = TaskGenerationGate()
    let firstGeneration = gate.begin()
    let retryGeneration = gate.begin()
    #expect(firstGeneration != retryGeneration)
    #expect(attempt.observationID == observation)
    #expect(gate.accepts(retryGeneration))
}

@Test("AUTO-05 manual extraction of the same URL always receives a new generation")
func manualRetryIsNotClipboardDeduped() {
    let rawInput = "https://xhslink.com/same"
    #expect(URLExtractor().extractFirstSupportedURL(from: rawInput) != nil)
    var gate = TaskGenerationGate()
    let firstManual = gate.begin()
    let secondManual = gate.begin()
    #expect(firstManual != secondManual)
    #expect(gate.accepts(secondManual))
}

@Test("AUTO-09 old generation callbacks cannot overwrite the current task")
func oldGenerationIsRejected() {
    var gate = TaskGenerationGate()
    let oldGeneration = gate.begin()
    let currentGeneration = gate.begin()
    #expect(!gate.accepts(oldGeneration))
    #expect(gate.accepts(currentGeneration))
}

@Test("AUTO-10 cancellation is not presented as an ordinary extraction failure")
func cancellationPresentationPolicy() {
    #expect(!ExtractionTaskOutcomePolicy.shouldPresentFailure(isCurrent: true, isCancelled: true))
    #expect(!ExtractionTaskOutcomePolicy.shouldPresentFailure(isCurrent: false, isCancelled: false))
    #expect(ExtractionTaskOutcomePolicy.shouldPresentFailure(isCurrent: true, isCancelled: false))
}
