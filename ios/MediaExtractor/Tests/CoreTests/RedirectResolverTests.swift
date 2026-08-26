import Foundation
import Testing
@testable import MediaExtractorKit

private actor RedirectTransport: HTTPTransport {
    private var responses: [(Int, [String: String], Data)]

    init(responses: [(Int, [String: String], Data)]) {
        self.responses = responses
    }

    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let next = responses.removeFirst()
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: next.0,
            httpVersion: "HTTP/1.1",
            headerFields: next.1
        )!
        return (next.2, response)
    }

    func download(
        for request: URLRequest,
        maximumBytes: Int,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (URL, HTTPURLResponse) {
        throw NetworkError.invalidResponse
    }
}

@Test func followsAndRecordsValidatedRedirect() async throws {
    let transport = RedirectTransport(responses: [
        (302, ["Location": "https://www.douyin.com/note/123", "Content-Type": "text/html"], Data()),
        (200, ["Content-Type": "text/html"], Data("ok".utf8)),
    ])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1))
    let response = try await RedirectResolver(client: client).resolve(
        URL(string: "https://v.douyin.com/code/")!,
        platform: .douyin
    )
    #expect(response.finalURL.absoluteString == "https://www.douyin.com/note/123")
    #expect(response.redirectChain.count == 1)
    #expect(response.text() == "ok")
}

@Test func rejectsCrossPlatformRedirect() async {
    let transport = RedirectTransport(responses: [
        (302, ["Location": "https://www.xiaohongshu.com/explore/123", "Content-Type": "text/html"], Data()),
    ])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1))
    await #expect(throws: MediaError.self) {
        _ = try await RedirectResolver(client: client).resolve(
            URL(string: "https://v.douyin.com/code/")!,
            platform: .douyin
        )
    }
}

@Test func detectsRedirectLoop() async {
    let transport = RedirectTransport(responses: [
        (302, ["Location": "https://v.douyin.com/code/", "Content-Type": "text/html"], Data()),
    ])
    let client = HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1))
    await #expect(throws: NetworkError.self) {
        _ = try await RedirectResolver(client: client).resolve(
            URL(string: "https://v.douyin.com/code/")!,
            platform: .douyin
        )
    }
}
