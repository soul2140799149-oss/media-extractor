import Foundation
import Testing
@testable import MediaExtractorKit

private actor XFixtureTransport: HTTPTransport {
    private var responses: [(Int, [String: String], Data)]
    private(set) var requests: [URLRequest] = []

    init(_ object: Any) throws {
        responses = [(200, ["Content-Type": "application/json"], try JSONSerialization.data(withJSONObject: object))]
    }

    init(objects: [Any]) throws {
        responses = try objects.map {
            (200, ["Content-Type": "application/json"], try JSONSerialization.data(withJSONObject: $0))
        }
    }

    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let response = responses.count > 1 ? responses.removeFirst() : responses[0]
        return (
            response.2,
            HTTPURLResponse(
                url: request.url!, statusCode: response.0, httpVersion: "HTTP/1.1",
                headerFields: response.1
            )!
        )
    }

    func download(
        for request: URLRequest,
        maximumBytes: Int,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (URL, HTTPURLResponse) {
        throw NetworkError.invalidResponse
    }
}

@Test func syndicationTokenMatchesJavaScriptNumberSemantics() throws {
    let fixtures = [
        ("20", "6dq1a2xwd93"),
        ("123456789012345678", "arumtis9w99"),
        ("1738228743961026705", "47ot1f634pn"),
        ("18446744073709551615", "18ps5lqos4lc"),
        ("1964084223871971826", "4recoxg3yfh"),
    ]
    for fixture in fixtures {
        #expect(try XSyndicationToken.make(for: fixture.0) == fixture.1)
    }
}

@Test(arguments: [
    "https://x.com/user/status/1841206275088290279?s=20",
    "https://twitter.com/user/status/1841206275088290279",
    "https://mobile.twitter.com/user/status/1841206275088290279",
    "https://x.com/i/web/status/1841206275088290279",
])
func parsesEverySupportedXStatusPath(value: String) {
    let url = URL(string: value)!
    #expect(URLSafetyPolicy.isTwitterStatusURL(url))
    #expect(XVideoProvider.postID(from: url) == "1841206275088290279")
}

@Test func syndicationMapsTargetVideosOnlyWithHLSPreviewAndDescendingMP4Save() throws {
    let payload: [String: Any] = [
        "id_str": "1841206275088290279",
        "text": "target post",
        "user": ["name": "Author"],
        "mediaDetails": [
            [
                "id_str": "video-1", "type": "video",
                "media_url_https": "https://pbs.twimg.com/poster.jpg",
                "video_info": ["duration_millis": 2_000, "variants": [
                    ["content_type": "video/mp4", "bitrate": 256_000, "url": "https://video.twimg.com/480x270/a.mp4"],
                    ["content_type": "application/x-mpegURL", "url": "https://video.twimg.com/a.m3u8"],
                    ["content_type": "video/mp4", "bitrate": 2_176_000, "url": "https://video.twimg.com/1280x720/b.mp4"],
                ]],
            ],
            ["id_str": "photo-1", "type": "photo", "media_url_https": "https://pbs.twimg.com/photo.jpg"],
            [
                "id_str": "gif-1", "type": "animated_gif",
                "video_info": ["variants": [
                    ["content_type": "video/mp4", "url": "https://video.twimg.com/640x360/loop.mp4"],
                ]],
            ],
        ],
        "quoted_tweet": [
            "mediaDetails": [[
                "id_str": "quoted-video", "type": "video",
                "video_info": ["variants": [[
                    "content_type": "video/mp4", "url": "https://video.twimg.com/quoted.mp4",
                ]]],
            ]],
        ],
    ]
    let source = URL(string: "https://x.com/user/status/1841206275088290279")!
    let response = HTTPResponse(finalURL: source, statusCode: 200, headers: [:], body: Data())
    let result = try XVideoProvider.map(
        payload: payload, postID: "1841206275088290279", sourceURL: source,
        response: response, requestID: "fixture"
    )
    #expect(result.videos.count == 2)
    #expect(result.metadata["xVideoSourceGroup"] == "target")
    #expect(result.videos[0].variants.first?.provenance == .xHLS)
    #expect(result.videos[0].downloadVariants.map(\.bitrate) == [2_176_000, 256_000])
    #expect(result.videos.allSatisfy { !$0.variants.contains { $0.url.lastPathComponent == "quoted.mp4" } })
    #expect(result.images.isEmpty)
}

@Test func quotedTweetIsUsedOnlyWhenTargetHasNoVideo() throws {
    let payload: [String: Any] = [
        "text": "target with photo",
        "mediaDetails": [["type": "photo", "media_url_https": "https://pbs.twimg.com/photo.jpg"]],
        "quoted_tweet": [
            "mediaDetails": [[
                "id_str": "quoted-video", "type": "video",
                "video_info": ["variants": [[
                    "content_type": "video/mp4", "url": "https://video.twimg.com/640x360/quoted.mp4",
                ]]],
            ]],
        ],
    ]
    let source = URL(string: "https://x.com/i/web/status/1")!
    let result = try XVideoProvider.map(
        payload: payload, postID: "1", sourceURL: source,
        response: HTTPResponse(finalURL: source, statusCode: 200, headers: [:], body: Data()),
        requestID: "fixture"
    )
    #expect(result.videos.count == 1)
    #expect(result.metadata["xVideoSourceGroup"] == "quoted")
}

@Test func providerUsesMinimalAnonymousRequestAWithBrowserHeaders() async throws {
    let payload: [String: Any] = [
        "text": "fixture",
        "mediaDetails": [[
            "type": "video",
            "video_info": ["variants": [[
                "content_type": "video/mp4", "url": "https://video.twimg.com/640x360/a.mp4",
            ]]],
        ]],
    ]
    let transport = try XFixtureTransport(payload)
    let provider = XVideoProvider(client: HTTPClient(
        transport: transport,
        retryPolicy: .init(maximumAttempts: 1, baseDelay: 0)
    ))
    let source = URL(string: "https://x.com/user/status/1964084223871971826")!
    let result = try await provider.parse(sourceText: source.absoluteString, sourceURL: source)
    #expect(result.videos.count == 1)
    let requests = await transport.requests
    let request = try #require(requests.first)
    #expect(request.url?.host == "cdn.syndication.twimg.com")
    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.first { $0.name == "id" }?.value == "1964084223871971826")
    #expect(query.first { $0.name == "token" }?.value == "a")
    #expect(query.first { $0.name == "lang" }?.value == "en")
    #expect(query.first { $0.name == "features" } == nil)
    #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("iPhone") == true)
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/json,text/plain,*/*")
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://platform.twitter.com/")
    #expect(result.metadata["xRequestStrategy"] == "A")
    #expect(result.metadata["xDecoderPath"] == "codable")
}

@Test func requestBUsesComputedTokenAfterRequestAHasNoMedia() async throws {
    let empty: [String: Any] = [:]
    let video: [String: Any] = [
        "mediaDetails": [[
            "type": "video",
            "video_info": ["variants": [[
                "content_type": "video/mp4", "url": "https://video.twimg.com/640x360/b.mp4",
            ]]],
        ]],
    ]
    let transport = try XFixtureTransport(objects: [empty, video])
    let provider = XVideoProvider(client: HTTPClient(transport: transport, retryPolicy: .init(maximumAttempts: 1, baseDelay: 0)))
    let source = URL(string: "https://x.com/user/status/1964084223871971826")!
    let result = try await provider.parse(sourceText: source.absoluteString, sourceURL: source)
    let requests = await transport.requests
    #expect(requests.count == 2)
    let query = URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.first { $0.name == "token" }?.value == "4recoxg3yfh")
    #expect(query.first { $0.name == "features" }?.value?.contains("tfw_tweet_edit_backend:on") == true)
    #expect(result.metadata["xRequestStrategy"] == "B")
}

@Test func tolerantCodableKeepsMissingBitrateAndUnknownContentType() throws {
    let data = try JSONSerialization.data(withJSONObject: [
        "entities": ["unexpected": ["shape": true]],
        "mediaDetails": [[
            "type": "video",
            "video_info": ["variants": [
                ["content_type": "application/x-mpegURL", "url": "https://video.twimg.com/a.m3u8"],
                ["content_type": "video/future", "url": "https://video.twimg.com/future.bin"],
                ["content_type": "video/mp4", "url": "https://video.twimg.com/640x360/a.mp4"],
            ]],
        ]],
    ])
    let decoded = try XSyndicationDecoder.decode(data)
    #expect(decoded.decoderPath == .codable)
    let source = URL(string: "https://x.com/user/status/1")!
    let result = try XVideoProvider.map(
        payload: decoded.payload, postID: "1", sourceURL: source,
        response: HTTPResponse(finalURL: source, statusCode: 200, headers: [:], body: data), requestID: "fixture"
    )
    #expect(result.videos[0].variants.count == 2)
    #expect(result.videos[0].variants.first?.provenance == .xHLS)
    #expect(result.videos[0].downloadVariants.first?.bitrate == nil)
}

@Test func schemaDriftFallsBackToJSONSerialization() throws {
    let data = try JSONSerialization.data(withJSONObject: [
        "id_str": 123,
        "mediaDetails": [[
            "type": "video",
            "video_info": ["variants": [[
                "content_type": "video/mp4", "url": "https://video.twimg.com/640x360/fallback.mp4",
            ]]],
        ]],
    ])
    let decoded = try XSyndicationDecoder.decode(data)
    #expect(decoded.decoderPath == .jsonSerialization)
    #expect(decoded.decoderError?.contains("typeMismatch:id_str") == true)
}

@Test func topLevelVideoVariantsAreAcceptedWithoutBitrate() throws {
    let payload: [String: Any] = [
        "video": [
            "poster": "https://pbs.twimg.com/poster.jpg",
            "variants": [
                ["type": "application/x-mpegURL", "src": "https://video.twimg.com/top.m3u8"],
                ["type": "video/mp4", "src": "https://video.twimg.com/640x360/top.mp4"],
            ],
        ],
    ]
    let source = URL(string: "https://x.com/user/status/1")!
    let result = try XVideoProvider.map(
        payload: payload, postID: "1", sourceURL: source,
        response: HTTPResponse(finalURL: source, statusCode: 200, headers: [:], body: Data()), requestID: "fixture"
    )
    #expect(result.videos[0].variants.first?.provenance == .xHLS)
    #expect(result.videos[0].downloadVariants.count == 1)
}

@Test func webKitFallbackKeepsOfficialXVideoCDNAndIgnoresImagesAndForeignHosts() throws {
    let html = #"""
    <video src="https://video.twimg.com/640x360/fallback.mp4?tag=12"></video>
    <img src="https://pbs.twimg.com/photo.jpg">
    <video src="https://third-party.example/bad.mp4"></video>
    """#
    let source = URL(string: "https://x.com/user/status/123")!
    let result = try XVideoProvider(client: HTTPClient()).parseWebSnapshot(
        html: html,
        sourceURL: source,
        resolvedURL: source
    )
    #expect(result.videos.count == 1)
    #expect(result.videos[0].variants.count == 1)
    #expect(result.videos[0].variants[0].provenance == .xWebKitVideo)
    #expect(result.images.isEmpty)
    #expect(result.metadata["xProvider"] == "webkit_resource_timing")
}

@Test func webKitResourceTimingKeepsOnlyOfficialVideoCDN() throws {
    let source = URL(string: "https://x.com/user/status/123")!
    let result = try XVideoProvider(client: HTTPClient()).parseWebSnapshot(
        html: "<html></html>",
        sourceURL: source,
        resolvedURL: source,
        resourceURLs: [
            URL(string: "https://video.twimg.com/path/master.m3u8")!,
            URL(string: "https://video.twimg.com/1280x720/save.mp4")!,
            URL(string: "https://third-party.example/bad.mp4")!,
        ]
    )
    #expect(result.videos[0].variants.count == 2)
    #expect(result.videos[0].variants.first?.provenance == .xWebKitVideo)
    #expect(result.metadata["xWebKitUsed"] == "true")
}
