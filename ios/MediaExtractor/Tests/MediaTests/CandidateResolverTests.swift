import Foundation
import Testing
@testable import MediaExtractorKit

private actor AttemptRecorder {
    var URLs: [URL] = []
    func append(_ url: URL) { URLs.append(url) }
}

@Test func fallsBackFrom403ToNextCandidateInOrder() async throws {
    let candidates = [
        ImageCandidate(id: "first", url: URL(string: "https://p3.douyinpic.com/first?token=secret")!, priority: 10, sourceField: "first"),
        ImageCandidate(id: "second", url: URL(string: "https://p3.douyinpic.com/second")!, priority: 20, sourceField: "second"),
    ]
    let recorder = AttemptRecorder()
    let result = try await MediaCandidateResolver().resolve(candidates) { candidate, _ in
        await recorder.append(candidate.url)
        if candidate.id == "first" { throw NetworkError.httpStatus(403, "text/html") }
        return "ok"
    }
    #expect(result.value == "ok")
    #expect(result.candidate.id == "second")
    #expect(result.failures.count == 1)
    #expect(result.failures[0].safeURL == "https://p3.douyinpic.com/first")
    #expect(await recorder.URLs == candidates.map(\.url))
}

@Test func duplicateCandidateURLIsAttemptedOnlyOnce() async {
    let url = URL(string: "https://sns-img-bd.xhscdn.com/same")!
    let candidates = [
        ImageCandidate(id: "a", url: url, priority: 10, sourceField: "a"),
        ImageCandidate(id: "b", url: url, priority: 20, sourceField: "b"),
    ]
    let recorder = AttemptRecorder()
    await #expect(throws: MediaError.self) {
        _ = try await MediaCandidateResolver().resolve(candidates) { candidate, _ in
            await recorder.append(candidate.url)
            throw MediaError.mediaValidation("invalid")
        } as CandidateResolution<String, ImageCandidate>
    }
    #expect(await recorder.URLs.count == 1)
}
