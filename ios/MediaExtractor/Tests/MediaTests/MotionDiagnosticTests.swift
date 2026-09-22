import Foundation
import Testing
@testable import MediaExtractorKit

private actor DiagnosticTransport: HTTPTransport {
    let status: Int
    let mime: String
    let bytes: Data
    private(set) var files: [URL] = []
    init(status: Int = 200, mime: String = "video/mp4", bytes: Data) {
        self.status = status; self.mime = mime; self.bytes = bytes
    }
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) { throw NetworkError.invalidResponse }
    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file); files.append(file)
        return (file, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": mime, "Content-Length": String(bytes.count)])!)
    }
}

private actor DiagnosticReports {
    private(set) var values: [MotionProbeDiagnostic] = []
    func append(_ value: MotionProbeDiagnostic) { values.append(value) }
}

private struct DiagnosticInspector: MotionAssetInspecting {
    func inspect(_ url: URL) async throws -> MotionInspection {
        #expect(url.pathExtension == "mp4")
        let underlying = NSError(domain: "UnderlyingTest", code: -12, userInfo: [NSLocalizedDescriptionKey: "decode https://cdn.test/movie?token=secret"])
        let error = NSError(domain: "AVFoundationTest", code: -11800, userInfo: [NSUnderlyingErrorKey: underlying])
        throw MotionInspectionFailure(status: "MOTION AVASSET FAILED", detail: MotionErrorDetail.describe(error), videoTracks: 0, audioTracks: 0)
    }
}

@Test("motion diagnostics distinguish HTTP, HTML, JSON, invalid container and AVAsset NSError")
func motionDetailedFailures() async throws {
    let mp4 = Data([0, 0, 0, 24]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 1012)
    let cases: [(Int, String, Data, String)] = [
        (403, "text/html", Data("<html>denied</html>".utf8), "MOTION HTTP 403"),
        (200, "text/html", Data("<html>login</html>".utf8), "MOTION HTML RESPONSE"),
        (200, "application/json", Data("{\"error\":1}".utf8), "MOTION NOT VIDEO"),
        (200, "video/mp4", Data(repeating: 1, count: 1024), "MOTION INVALID CONTAINER"),
        (200, "video/mp4", mp4, "MOTION AVASSET FAILED")
    ]
    for (status, mime, bytes, expected) in cases {
        let transport = DiagnosticTransport(status: status, mime: mime, bytes: bytes)
        let reports = DiagnosticReports()
        let candidate = VideoVariant(url: URL(string: "https://sns-video-bd.xhscdn.com/video.mp4?signature=private")!,
            headers: ["Referer": "https://www.xiaohongshu.com/"], sourceField: "image.stream.h264.masterUrl", progressive: true, sourceTrust: .originalProbable, platform: .xiaohongshu)
        do {
            _ = try await MotionProbe(client: HTTPClient(transport: transport), inspector: DiagnosticInspector()).download(
                candidates: [candidate], platform: .xiaohongshu, diagnostics: { await reports.append($0) })
            Issue.record("invalid motion accepted")
        } catch { #expect(MotionProbe.status(for: error) == expected) }
        let report = try #require(await reports.values.last)
        #expect(report.status == expected)
        #expect(report.httpStatus == status)
        #expect(report.downloadedBytes == bytes.count)
        #expect(report.originalHost == "sns-video-bd.xhscdn.com")
        #expect(!report.summary.contains("signature=private"))
        if expected == "MOTION AVASSET FAILED" {
            #expect(report.fileExtension == ".mp4")
            #expect(report.signature == "ftyp")
            #expect(report.assetError.contains("AVFoundationTest"))
            #expect(report.assetError.contains("-11800"))
            #expect(report.assetError.contains("UnderlyingTest"))
            #expect(!report.assetError.contains("token=secret"))
        }
        #expect(await transport.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }
}

@Test("Live diagnostics retain media structure but redact credentials and signed URL queries")
func liveDiagnosticSanitization() throws {
    let raw: [String: Any] = ["cookie": "private", "xsec_token": "private", "sign": "private", "video": [
        "play_addr": ["uri": "motion-id", "url_list": ["https://user:pass@cdn.test/video.mp4?sign=private#private"]],
        "playAddr": ["urlList": ["//cdn.test/video.mp4?token=private"]]], "live_photo_type": 1, "clip_type": 2, "image_type": 3]
    let safe = try #require(LiveDebugStore.sanitize(raw) as? [String: Any])
    let data = try JSONSerialization.data(withJSONObject: safe, options: .sortedKeys)
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("private"))
    #expect(!text.contains("user:pass"))
    for field in ["video", "play_addr", "playAddr", "uri", "live_photo_type", "clip_type", "image_type"] {
        #expect(text.contains(field))
    }
}
