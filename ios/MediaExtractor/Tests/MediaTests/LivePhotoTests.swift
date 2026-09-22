import Foundation
import Testing
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import AVFoundation
import CoreVideo
@testable import MediaExtractorKit

private let liveReferer = URL(string: "https://www.douyin.com/note/123")!
private func motionVideo(_ id: String) -> [String: Any] {
    ["play_addr": ["url_list": ["https://v3.douyinvod.com/\(id).mp4"]]]
}
private func dyImage(_ id: String, live: Bool = false) -> [String: Any] {
    var item: [String: Any] = ["resource_id": id, "origin_image": ["url_list": ["https://p3.douyinpic.com/\(id).jpg"]]]
    if live { item["video"] = motionVideo(id) }
    return item
}

@Test("TEST-LIVE-001 / TEST-DY-LIVE-001 mixed gallery preserves each image's motion")
func mixedGalleryMotionNeverCompacts() {
    let images = DouyinMapper().imageAssets(from: ["images": [dyImage("a", live: true), dyImage("b"), dyImage("c", live: true)]], referer: liveReferer)
    #expect(images.map(\.sourceIndex) == [0, 1, 2])
    #expect(images[0].motionURL?.lastPathComponent == "a.mp4")
    #expect(images[1].motion == nil)
    #expect(images[2].motionURL?.lastPathComponent == "c.mp4")
}

@Test("TEST-DY-LIVE-002/003 slides match identity or explicit source index, never compressed position")
func slidesRequireReliableCorrespondence() throws {
    var a = dyImage("a"); a["live_photo_type"] = 1
    var c = dyImage("c"); c["live_photo_type"] = 1
    let images = DouyinMapper().imageAssets(from: ["images": [a, dyImage("b"), c]], referer: liveReferer)
    let payload: [String: Any] = ["slides": [
        ["resource_id": "c", "video": motionVideo("motionC")],
        ["source_index": 0, "video": motionVideo("motionA")],
    ]]
    let result = try DouyinSlidesMotion.merge(JSONSerialization.data(withJSONObject: payload), into: images, referer: liveReferer)
    #expect(result[0].motionURL?.lastPathComponent == "motionA.mp4")
    #expect(result[1].motion == nil)
    #expect(result[2].motionURL?.lastPathComponent == "motionC.mp4")
    let ambiguous = try DouyinSlidesMotion.merge(JSONSerialization.data(withJSONObject: ["slides": [["video": motionVideo("wrong")]]]), into: images, referer: liveReferer)
    #expect(ambiguous.allSatisfy { $0.motion == nil })
    let conflicts = try DouyinSlidesMotion.merge(JSONSerialization.data(withJSONObject: ["slides": [["source_index": 0, "resource_id": "wrong", "video": motionVideo("wrong")]]]), into: images, referer: liveReferer)
    #expect(conflicts[0].motion == nil)
    let foreign = try DouyinSlidesMotion.merge(JSONSerialization.data(withJSONObject: ["aweme_id": "456", "images": [["source_index": 0, "video": motionVideo("wrong")]]]), into: images, referer: liveReferer, expectedContentID: "123")
    #expect(foreign.allSatisfy { $0.motion == nil })
    let repeated = DouyinMapper().imageAssets(from: ["images": [a, a]], referer: liveReferer)
    let duplicate = try DouyinSlidesMotion.merge(JSONSerialization.data(withJSONObject: ["slides": [["resource_id": "a", "video": motionVideo("ambiguous")]]]), into: repeated, referer: liveReferer)
    #expect(duplicate.allSatisfy { $0.motion == nil })
}

@Test("filtering invalid still items does not renumber source indices or shift motion")
func originalSourceIndexSurvivesFiltering() {
    let images = DouyinMapper().imageAssets(from: ["images": [dyImage("a", live: true), ["invalid": true], dyImage("c", live: true)]], referer: liveReferer)
    #expect(images.map(\.index) == [0, 1])
    #expect(images.map(\.sourceIndex) == [0, 2])
    #expect(images.map { $0.motionURL?.lastPathComponent } == ["a.mp4", "c.mp4"])
}

@Test("TEST-XHS-LIVE-001/002 flagged image streams keep original candidates")
func xhsMixedGalleryKeepsOriginals() {
    let still = "https://sns-webpic-qc.xhscdn.com/notes_pre_post/test!webp"
    let plain: [String: Any] = ["urlDefault": still]
    let a: [String: Any] = ["urlDefault": still, "livePhoto": true, "stream": ["h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/a.mp4"]]]]
    let c: [String: Any] = ["urlDefault": still, "livePhoto": true, "stream": ["h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/c.mp4"]]]]
    let mapper = XiaohongshuMapper()
    let images = mapper.imageAssets(from: ["images": [a, plain, c]], suspectedDiscovery: false, referer: liveReferer)
    #expect(images[0].motionURL?.lastPathComponent == "a.mp4")
    #expect(images[1].motion == nil)
    #expect(images[2].motionURL?.lastPathComponent == "c.mp4")
    #expect(images[0].candidates.map(\.url) == images[1].candidates.map(\.url))
    #expect(images[2].candidates.map(\.url) == images[1].candidates.map(\.url))
    var disabled = c; disabled["livePhoto"] = false
    #expect(mapper.imageAsset(from: disabled, index: 0, referer: liveReferer)?.motion == nil)
    for url in ["https://sns-video-bd.xhscdn.com/playwm/a.mp4", "https://sns-video-bd.xhscdn.com/a.m3u8"] {
        let rejected: [String: Any] = ["urlDefault": still, "live_photo_url": url]
        #expect(mapper.imageAsset(from: rejected, index: 0, referer: liveReferer)?.motion == nil)
    }
}

@Test("legacy image JSON decodes without new motion fields")
func imageModelIsBackwardCompatible() throws {
    let image = ImageAsset(index: 4)
    let data = try JSONEncoder().encode(image)
    var dictionary = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    dictionary.removeValue(forKey: "sourceIndex")
    let decoded = try JSONDecoder().decode(ImageAsset.self, from: JSONSerialization.data(withJSONObject: dictionary))
    #expect(decoded.motion == nil)
    #expect(decoded.index == 4)
}

@Test("TEST-XHS-LIVE-003 all live stages failing still save exactly once with batch date")
func failedMotionOrAssemblyOrPhotoKitSavesStill() async throws {
    for failure in [LivePhotoError.missingMotionVideo, .videoMetadataWriteFailed, .photoLibrarySaveFailed] {
        var saves = 0
        let outcome = try await LivePhotoSaveFallback.save(hasMotion: true) {
            throw failure
        } still: { saves += 1 }
        #expect(outcome == .liveSaveFailedButStillSaved)
        #expect(saves == 1)
    }
    var saves = 0
    let outcome = try await LivePhotoSaveFallback.save(hasMotion: true, live: {}, still: { saves += 1 })
    #expect(outcome == .liveSaved)
    #expect(saves == 0)
}

@Test("one live creation plan contains photo + pairedVideo and the exact batch timestamp")
func pairedCreationPlan() {
    let photo = URL(fileURLWithPath: "/tmp/still.jpg")
    let video = URL(fileURLWithPath: "/tmp/paired.mov")
    let pair = LivePhotoPair(photoURL: photo, pairedVideoURL: video, assetIdentifier: "id", temporaryDirectory: photo.deletingLastPathComponent())
    let date = Date(timeIntervalSince1970: 123)
    let request = LivePhotoSaveRequest(pair: pair, creationDate: date)
    #expect(request.resources.map(\.kind) == [.photo, .pairedVideo])
    #expect(request.resources.map(\.fileURL) == [photo, video])
    #expect(request.creationDate == date)
}

@Test("shared Python Live Photo fixtures retain existing still and motion mirror order")
func sharedLiveFixtures() throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    func fixture(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("tests/fixtures/\(name)"))) as? [String: Any])
    }
    let dy = try fixture("douyin_live_photo.json")
    let images = DouyinMapper().imageAssets(from: try #require(dy["item"] as? [String: Any]), referer: liveReferer)
    #expect(images.count == 1)
    #expect(images[0].motion?.candidates.map { $0.url.lastPathComponent } == ["live-motion-a", "live-motion-b"])
    let xhs = try fixture("xhs_live_photo.json")
    let xhsImages = XiaohongshuMapper().imageAssets(from: try #require(xhs["note"] as? [String: Any]), suspectedDiscovery: false, referer: liveReferer)
    #expect(xhsImages.count == 1)
    #expect(xhsImages[0].motionURL?.lastPathComponent == "live.mp4")
}

private actor LiveTestTransport: HTTPTransport {
    let page: Data
    let supplement: Data?
    private(set) var paths: [String] = []
    init(page: Data = Data(), supplement: Data? = nil) { self.page = page; self.supplement = supplement }
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        paths.append(request.url!.path)
        let isSlides = request.url!.path.contains("slidesinfo")
        let response = HTTPURLResponse(url: request.url!, statusCode: isSlides && supplement == nil ? 404 : 200,
            httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        return (isSlides ? supplement ?? Data() : page, response)
    }
    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) {
        paths.append(request.url!.path)
        throw NetworkError.invalidResponse
    }
}

@Test("TEST-DY-LIVE-004 only unresolved Live images request slidesinfo; failures keep still")
func slidesProviderGating() async throws {
    for mode in ["plain", "video", "embedded", "supplement", "failed"] {
        var item: [String: Any] = ["aweme_id": "123", "desc": "fixture"]
        var image = dyImage("a", live: mode == "embedded")
        if ["supplement", "failed"].contains(mode) { image["live_photo_type"] = 1 }
        if mode == "video" { item["video"] = motionVideo("regular") }
        else { item["images"] = [image] }
        let state = try JSONSerialization.data(withJSONObject: ["aweme_detail": item])
        let encoded = String(decoding: state, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let page = Data("<script id=\"RENDER_DATA\">\(encoded)</script>".utf8)
        let slides = try JSONSerialization.data(withJSONObject: ["slides": [["resource_id": "a", "video": motionVideo("supplement")]]])
        let transport = LiveTestTransport(page: page, supplement: mode == "supplement" ? slides : nil)
        let result = try await DouyinProvider(client: HTTPClient(transport: transport), allowsSlidesExperiment: true).parse(sourceText: "fixture", sourceURL: liveReferer)
        #expect((await transport.paths).filter { $0.contains("slidesinfo") }.count == (["supplement", "failed"].contains(mode) ? 1 : 0))
        if mode != "video" { #expect(result.images.count == 1) }
        if mode == "supplement" { #expect(result.images[0].motionURL?.lastPathComponent == "supplement.mp4") }
        if mode == "failed" { #expect(result.images[0].motion == nil) }
    }
}

private actor LiveTestLibrary: PhotoLibrarySaving {
    private(set) var dates: [Date] = []
    func authorizationState() async -> PhotoAuthorizationState { .authorized }
    func requestAddOnlyAuthorization() async -> PhotoAuthorizationState { .authorized }
    func saveImage(_ image: DownloadedImage, index: Int, creationDate: Date) async throws { dates.append(creationDate) }
    func saveVideo(_ video: DownloadedVideo) async throws { throw LivePhotoError.photoLibrarySaveFailed }
}

@Test("phase gate saves only static until both platforms have device evidence")
func downloadFailureUsesStaticSaver() async throws {
    let transport = LiveTestTransport()
    let library = LiveTestLibrary()
    let service = LivePhotoImageSaver(downloader: VideoDownloader(client: HTTPClient(transport: transport)), library: library)
    let asset = try #require(DouyinMapper().imageAssets(from: ["images": [dyImage("a", live: true)]], referer: liveReferer).first)
    let candidate = try #require(asset.candidates.first)
    let image = DownloadedImage(data: Data([1]), contentType: "image/jpeg", sourceURL: candidate.url, candidate: candidate)
    let date = Date(timeIntervalSince1970: 123)
    let outcome = try await service.save(image: image, asset: asset, platform: .douyin, creationDate: date, requestID: nil)
    #expect(outcome == .stillSaved)
    #expect(await library.dates == [date])
    #expect((await transport.paths).isEmpty)
    #expect(!LivePhotoRollout.allowsAssembly)
}

@Test("cancelled Live operation does not fall back to an unexpected Photos save")
func cancellationDoesNotSaveStill() async {
    var saved = false
    do {
        _ = try await LivePhotoSaveFallback.save(hasMotion: true, live: { throw CancellationError() }, still: { saved = true })
        Issue.record("cancellation was swallowed")
    } catch { #expect(error is CancellationError) }
    #expect(!saved)
}

private func makeStill(in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent("source.jpg")
    let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let image = try #require(context.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    return url
}

private func makeAudibleMovie(in directory: URL) async throws -> URL {
    let videoURL = directory.appendingPathComponent("video.mov")
    let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 32, AVVideoHeightKey: 32])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: 32, kCVPixelBufferHeightKey as String: 32,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<30 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
        var pixel: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 32, 32, kCVPixelFormatType_32ARGB, nil, &pixel)
        let buffer = try #require(pixel)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        memset(base, Int32(80 + frame), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
    // A synthetic audible PCM WAV avoids downloaded/copyrighted fixtures and external test dependencies.
    var wave = Data()
    func text(_ string: String) { wave.append(contentsOf: string.utf8) }
    func u16(_ value: UInt16) { wave.append(UInt8(value & 255)); wave.append(UInt8(value >> 8)) }
    func u32(_ value: UInt32) { u16(UInt16(value & 65535)); u16(UInt16(value >> 16)) }
    text("RIFF"); u32(36 + 44100 * 2); text("WAVEfmt "); u32(16)
    u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16); text("data"); u32(88200)
    for sample in 0..<44100 { u16(UInt16(bitPattern: Int16(sin(Double(sample) * 440 * 2 * .pi / 44100) * 8000))) }
    let audioURL = directory.appendingPathComponent("tone.wav")
    try wave.write(to: audioURL)
    let composition = AVMutableComposition()
    for (url, type) in [(videoURL, AVMediaType.video), (audioURL, AVMediaType.audio)] {
        let source = AVURLAsset(url: url)
        let track = try #require(try await source.loadTracks(withMediaType: type).first)
        let target = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
        try target.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 9, timescale: 10)), of: track, at: .zero)
    }
    let output = directory.appendingPathComponent("motion.mov")
    let exporter = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    exporter.outputURL = output; exporter.outputFileType = .mov
    await exporter.export()
    #expect(exporter.status == .completed)
    return output
}

@Test("TEST-LP-META-001..004 actual image/MOV metadata round trip preserves audio")
func metadataRoundTrip() async throws {
    let directory = try LivePhotoWorkspace.create()
    defer { LivePhotoWorkspace.cleanup(directory) }
    let still = try makeStill(in: directory)
    let motion = try await makeAudibleMovie(in: directory)
    let pair = try await LivePhotoAssembler().assemble(stillImageURL: still, motionVideoURL: motion)
    defer { LivePhotoWorkspace.cleanup(pair.temporaryDirectory) }
    #expect(LivePhotoImageMetadataWriter.identifier(at: pair.photoURL) == pair.assetIdentifier)
    let source = try #require(CGImageSourceCreateWithURL(pair.photoURL as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    #expect(props[kCGImagePropertyOrientation as String] as? Int == 6)
    let asset = AVURLAsset(url: pair.pairedVideoURL)
    #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    let items = try await asset.load(.metadata)
    let content = try #require(items.first { $0.key as? String == LivePhotoVideoMetadataWriter.contentKey })
    #expect(try await content.load(.stringValue) == pair.assetIdentifier)
    let track = try #require(try await asset.loadTracks(withMediaType: .metadata).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
    #expect(reader.startReading())
    let group = try #require(adaptor.nextTimedMetadataGroup())
    #expect(group.items.contains { $0.key as? String == LivePhotoVideoMetadataWriter.stillKey })
    #expect(group.timeRange.start == .zero)
}
