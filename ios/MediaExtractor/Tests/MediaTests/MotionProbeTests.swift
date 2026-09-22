import Foundation
import Testing
@testable import MediaExtractorKit

private actor ProbeTransport: HTTPTransport {
    private var statuses: [Int]
    private(set) var requests: [URLRequest] = []
    private(set) var files: [URL] = []
    init(_ statuses: [Int]) { self.statuses = statuses }
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) { throw NetworkError.invalidResponse }
    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) {
        requests.append(request)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try (Data([0, 0, 0, 24]) + Data("ftypisom".utf8) + Data(repeating: 1, count: 1012)).write(to: url)
        files.append(url)
        return (url, HTTPURLResponse(url: request.url!, statusCode: statuses.removeFirst(), httpVersion: nil, headerFields: ["Content-Type": "video/mp4", "Content-Length": "1024"])!)
    }
}

private struct StubMotionInspector: MotionAssetInspecting {
    func inspect(_ url: URL) async throws -> MotionInspection { .init(duration: 1, videoTrackCount: 1, audioTrackCount: 1) }
}

private func probeCandidate(_ name: String) -> VideoVariant {
    .init(url: URL(string: "https://v3.douyinvod.com/\(name).mp4")!, headers: ["Referer": "https://www.douyin.com/"], sourceField: "image.video.play_addr", progressive: true, sourceTrust: .originalProbable, platform: .douyin)
}

@Test("motion GET switches 403 mirror, retains headers and cleans temporary files")
func motionGETMirrorValidation() async throws {
    let transport = ProbeTransport([403, 206])
    let probe = MotionProbe(client: HTTPClient(transport: transport), inspector: StubMotionInspector())
    let result = try await probe.download(candidates: [probeCandidate("first"), probeCandidate("second")], platform: .douyin)
    #expect(result.httpStatus == 206)
    #expect(result.byteCount == 1024)
    #expect(result.candidate.url.lastPathComponent == "second.mp4")
    #expect(await transport.requests.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "Referer") == "https://www.douyin.com/" })
    #expect(await transport.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    result.cleanup()
    #expect(!FileManager.default.fileExists(atPath: result.fileURL.path))
}

private actor RefreshCount {
    private(set) var count = 0
    func refresh() -> [VideoVariant] { count += 1; return [probeCandidate("fresh")] }
}

@Test("403 metadata refresh is attempted at most once and exposes a specific status")
func motionRefreshIsBounded() async {
    let transport = ProbeTransport([403, 403])
    let count = RefreshCount()
    do {
        _ = try await MotionProbe(client: HTTPClient(transport: transport), inspector: StubMotionInspector()).download(
            candidates: [probeCandidate("old")], platform: .douyin, refresh: { await count.refresh() })
        Issue.record("expected 403")
    } catch { #expect(MotionProbe.status(for: error) == "MOTION HTTP 403") }
    #expect(await count.count == 1)
    #expect(await transport.requests.count == 2)
}

@Test("actual AVAsset probe reads positive duration and rejects audio-only files")
func realMotionAssetInspection() async throws {
    let directory = try LivePhotoWorkspace.create()
    defer { LivePhotoWorkspace.cleanup(directory) }
    let movie = try await makeAudibleMovie(in: directory)
    let info = try await MotionAssetInspector().inspect(movie)
    #expect(info.videoTrackCount == 1)
    #expect(info.audioTrackCount == 1)
    #expect(info.duration > 0)
    do {
        _ = try await MotionAssetInspector().inspect(directory.appendingPathComponent("tone.wav"))
        Issue.record("audio-only file accepted")
    } catch { #expect(MotionProbe.status(for: error) == "MOTION NO VIDEO TRACK") }
}
