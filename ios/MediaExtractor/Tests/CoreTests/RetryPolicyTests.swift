import Foundation
import Testing
@testable import MediaExtractorKit

private enum RetryOutcome: Sendable {
    case response(Int, [String: String], Data)
    case urlError(URLError.Code)
}

private actor RetryTransport: HTTPTransport {
    private var outcomes: [RetryOutcome]
    private(set) var requestCount = 0

    init(_ outcomes: [RetryOutcome]) {
        self.outcomes = outcomes
    }

    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        requestCount += 1
        let next = outcomes.removeFirst()
        switch next {
        case let .urlError(code): throw URLError(code)
        case let .response(status, headers, data):
            return (
                data,
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
            )
        }
    }

    func download(
        for request: URLRequest,
        maximumBytes: Int,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (URL, HTTPURLResponse) {
        throw NetworkError.invalidResponse
    }
}

private func retryClient(_ transport: RetryTransport, attempts: Int = 3) -> HTTPClient {
    HTTPClient(
        transport: transport,
        retryPolicy: RetryPolicy(maximumAttempts: attempts, baseDelay: 0, maximumDelay: 0)
    )
}

private func retryRequest() -> HTTPRequest {
    HTTPRequest(url: URL(string: "https://www.douyin.com/video/123")!, platform: .douyin)
}

@Test func retriesTransientURLSessionFailure() async throws {
    let transport = RetryTransport([
        .urlError(.networkConnectionLost),
        .response(200, ["Content-Type": "text/html"], Data("ok".utf8)),
    ])
    let response = try await retryClient(transport).send(retryRequest())
    #expect(response.statusCode == 200)
    #expect(await transport.requestCount == 2)
}

@Test func retries503ThenSucceeds() async throws {
    let transport = RetryTransport([
        .response(503, ["Content-Type": "text/html"], Data()),
        .response(200, ["Content-Type": "text/html"], Data("ok".utf8)),
    ])
    _ = try await retryClient(transport).send(retryRequest())
    #expect(await transport.requestCount == 2)
}

@Test func honorsBoundedRetryAfterFor429() async throws {
    let transport = RetryTransport([
        .response(429, ["Retry-After": "0", "Content-Type": "text/plain"], Data()),
        .response(200, ["Content-Type": "text/html"], Data("ok".utf8)),
    ])
    _ = try await retryClient(transport).send(retryRequest())
    #expect(await transport.requestCount == 2)
    #expect(RetryPolicy(maximumDelay: 2).delayNanoseconds(for: 1, retryAfter: "20") == 2_000_000_000)
}

@Test func cancellationDoesNotRetry() async {
    let transport = RetryTransport([.urlError(.cancelled)])
    await #expect(throws: NetworkError.self) {
        _ = try await retryClient(transport).send(retryRequest())
    }
    #expect(await transport.requestCount == 1)
}

@Test func status404DoesNotLoopSameRequest() async {
    let transport = RetryTransport([.response(404, ["Content-Type": "text/html"], Data())])
    await #expect(throws: NetworkError.self) {
        _ = try await retryClient(transport).send(retryRequest())
    }
    #expect(await transport.requestCount == 1)
    #expect(RetryPolicy().disposition(forHTTPStatus: 404) == .tryNextCandidate)
    #expect(RetryPolicy().disposition(forHTTPStatus: 404, candidatesExhausted: true) == .refreshMetadata)
}

@Test("cold diagnostics distinguish actual first HTTP request and response")
func coldDiagnosticsCaptureTransportBoundary() async throws {
    let transport = RetryTransport([
        .response(200, ["Content-Type": "text/html"], Data("ok".utf8)),
    ])
    let buffer = ColdLaunchDiagnosticBuffer(processLaunchID: "process", maximumEvents: 20)
    let client = HTTPClient(
        transport: transport,
        retryPolicy: RetryPolicy(maximumAttempts: 1, baseDelay: 0, maximumDelay: 0),
        diagnosticBuffer: buffer
    )
    let recorder = ParseTraceRecorder(requestID: "generation-id")
    var request = retryRequest()
    request.trace = NetworkTraceContext(requestID: "generation-id", phase: "page", recorder: recorder)
    _ = try await client.send(request)
    let events = buffer.snapshot()
    #expect(events.contains { $0.event == "first_http_request" && $0.taskGenerationID == "generation-id" })
    #expect(events.contains { $0.event == "first_http_response" && $0.httpStatusCode == 200 })
    #expect(events.contains { $0.event == "redirect_finished" && $0.redirectCount == 0 })
}
