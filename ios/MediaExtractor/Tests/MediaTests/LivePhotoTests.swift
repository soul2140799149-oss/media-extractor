import Foundation
import Testing
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import AVFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
@preconcurrency import Photos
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

@Test("Live Photo fixtures retain existing still and motion mirror order")
func sharedLiveFixtures() throws {
    let dy = try TestFixtures.jsonObject("douyin_live_photo.json")
    let images = DouyinMapper().imageAssets(from: try #require(dy["item"] as? [String: Any]), referer: liveReferer)
    #expect(images.count == 1)
    #expect(images[0].motion?.candidates.map { $0.url.lastPathComponent } == ["live-motion-a", "live-motion-b"])
    let xhs = try TestFixtures.jsonObject("xhs_live_photo.json")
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
    private(set) var liveDates: [Date] = []
    private(set) var liveAttempts = 0
    let rejectsLive: Bool
    init(rejectsLive: Bool = false) { self.rejectsLive = rejectsLive }
    func authorizationState() async -> PhotoAuthorizationState { .authorized }
    func requestAddOnlyAuthorization() async -> PhotoAuthorizationState { .authorized }
    func saveImage(_ image: DownloadedImage, index: Int, creationDate: Date) async throws { dates.append(creationDate) }
    func saveVideo(_ video: DownloadedVideo) async throws { throw LivePhotoError.photoLibrarySaveFailed }
    func saveLivePhoto(_ request: LivePhotoSaveRequest) async throws {
        liveAttempts += 1
        if rejectsLive { throw LivePhotoError.photoLibrarySaveFailed }
        #expect(request.resources.map(\.kind) == [.photo, .pairedVideo])
        #expect(request.resources.allSatisfy { FileManager.default.fileExists(atPath: $0.fileURL.path) })
        liveDates.append(request.creationDate)
    }
}

@Test("Live saving is enabled; an ordinary still does not request motion")
func downloadFailureUsesStaticSaver() async throws {
    let transport = LiveTestTransport()
    let library = LiveTestLibrary()
    let service = LivePhotoImageSaver(downloader: VideoDownloader(client: HTTPClient(transport: transport)), library: library)
    let asset = try #require(DouyinMapper().imageAssets(from: ["images": [dyImage("a")]], referer: liveReferer).first)
    let candidate = try #require(asset.candidates.first)
    let image = DownloadedImage(data: Data([1]), contentType: "image/jpeg", sourceURL: candidate.url, candidate: candidate)
    let date = Date(timeIntervalSince1970: 123)
    let outcome = try await service.save(image: image, asset: asset, platform: .douyin, creationDate: date, requestID: nil)
    #expect(outcome == .stillSaved)
    #expect(await library.dates == [date])
    #expect((await transport.paths).isEmpty)
    #expect(LivePhotoRollout.allowsAssembly)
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

private func makeStill(in directory: URL, size: Int = 32) throws -> URL {
    let url = directory.appendingPathComponent("source.jpg")
    let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    let image = try #require(context.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    return url
}

func makeAudibleMovie(in directory: URL) async throws -> URL {
    try await makeMotionMovie(in: directory, audible: true)
}

func makeMotionMovie(in directory: URL, audible: Bool, size: Int = 32, frames: Int = 30) async throws -> URL {
    let videoURL = directory.appendingPathComponent("video.mov")
    let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size, AVVideoHeightKey: size])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: size, kCVPixelBufferHeightKey as String: size,
    ])
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<frames {
        let deadline = ContinuousClock.now + .seconds(15)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, ContinuousClock.now < deadline else {
                writer.cancelWriting()
                throw MediaError.mediaValidation("Fixture writer stalled at frame \(frame) / \(frames)")
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        var pixel: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32ARGB, nil, &pixel)
        let buffer = try #require(pixel)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        memset(base, Int32(80 + frame), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        try #require(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
    }
    writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 30))
    input.markAsFinished()
    await writer.finishWriting()
    try #require(writer.status == .completed)
    if !audible { return videoURL }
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

@Test("XHS alternate image-local encodings preserve order and never borrow a note video")
func xhsMotionEncodingFallbacks() throws {
    let image: [String: Any] = ["livePhoto": true, "stream": [
        "h264": [["masterUrl": "https://sns-video-bd.xhscdn.com/silent.mp4", "audioChannels": 0]],
        "h265": [["master_url": "http://sns-video-bd.xhscdn.com/hevc.mp4", "backup_urls": ["https://sns-bak-v1.xhscdn.com/hevc.mp4"]]],
    ]]
    let candidates = try #require(ImageMotionExtractor.xiaohongshu(image, referer: liveReferer)).candidates
    #expect(candidates.map(\.url.lastPathComponent) == ["silent.mp4", "hevc.mp4", "hevc.mp4"])
    #expect(candidates.allSatisfy { $0.url.scheme == "https" })
    #expect(candidates[0].sourceField == "image.stream.h264[0].masterUrl")
    let native: [String: Any] = ["live_photo": ["media": ["stream": image["stream"]!]]]
    #expect(ImageMotionExtractor.xiaohongshu(native, referer: liveReferer)?.candidates.count == 3)
    #expect(ImageMotionExtractor.xiaohongshu(["video": ["media": ["stream": image["stream"]!]]], referer: liveReferer) == nil)
    #expect(ImageMotionExtractor.xiaohongshu(["livePhoto": false, "stream": image["stream"]!], referer: liveReferer) == nil)
}

private actor LiveMediaTransport: HTTPTransport {
    let movie: Data
    let corruptFirst: Bool
    private(set) var paths: [String] = []
    private(set) var files: [URL] = []
    init(movie: Data, corruptFirst: Bool = false) { self.movie = movie; self.corruptFirst = corruptFirst }
    func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) { throw NetworkError.invalidResponse }
    func download(for request: URLRequest, maximumBytes: Int, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse) {
        paths.append(request.url!.path)
        let bytes = corruptFirst && paths.count == 1
            ? Data([0, 0, 0, 24]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 1024)
            : movie
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        try bytes.write(to: file)
        files.append(file)
        return (file, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "video/quicktime", "Content-Length": String(bytes.count)])!)
    }
}

@Test("both providers save silent motion as a paired Live Photo, including a corrupt first mirror", arguments: [Platform.douyin, .xiaohongshu])
func silentMotionSavesForBothPlatforms(platform: Platform) async throws {
    let directory = try LivePhotoWorkspace.create()
    defer { LivePhotoWorkspace.cleanup(directory) }
    let still = try makeStill(in: directory)
    let movie = try await makeMotionMovie(in: directory, audible: false)
    let info = try await MotionAssetInspector().inspect(movie)
    #expect(info.videoTrackCount == 1 && info.audioTrackCount == 0 && info.duration > 0)
    let host = platform == .douyin ? "v3.douyinvod.com" : "sns-video-bd.xhscdn.com"
    let urls = ["https://\(host)/broken.mp4", "https://\(host)/live.mp4"]
    let asset: ImageAsset
    if platform == .douyin {
        var image = dyImage("live")
        image["video"] = ["play_addr": ["url_list": urls]]
        asset = try #require(DouyinMapper().imageAssets(from: ["images": [image]], referer: liveReferer).first)
    } else {
        let image: [String: Any] = ["urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/test!webp",
            "livePhoto": true, "stream": ["h264": [["masterUrl": urls[0], "backupUrls": [urls[1]], "audioChannels": 0]]]]
        asset = try #require(XiaohongshuMapper().imageAssets(from: ["imageList": [image]], suspectedDiscovery: false, referer: liveReferer).first)
    }
    let transport = LiveMediaTransport(movie: try Data(contentsOf: movie), corruptFirst: true)
    let library = LiveTestLibrary()
    let saver = LivePhotoImageSaver(downloader: VideoDownloader(client: HTTPClient(transport: transport)), library: library)
    let candidate = try #require(asset.candidates.first)
    let image = DownloadedImage(data: try Data(contentsOf: still), contentType: "image/jpeg", sourceURL: candidate.url, candidate: candidate)
    let date = Date(timeIntervalSince1970: 456)
    // A valid embedded motion candidate must not trigger download or a paired
    // resources transaction when the user has not enabled Live mode.
    let staticOutcome = try await saver.save(image: image, asset: asset, platform: platform,
                                             creationDate: date, requestID: nil, allowLivePhoto: false)
    #expect(staticOutcome == .stillSaved)
    #expect(await transport.paths.isEmpty)
    #expect(await library.liveDates.isEmpty)
    #expect(await library.dates == [date])
    let outcome = try await saver.save(image: image, asset: asset, platform: platform, creationDate: date, requestID: nil)
    #expect(outcome == .liveSaved)
    #expect(await library.liveDates == [date])
    #expect(await library.dates == [date])
    #expect(await transport.paths.count == 2)
    #expect(await transport.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })

    // A PhotoKit failure is a single Live attempt followed by one static save,
    // not a retry that could create duplicate assets after an ambiguous commit.
    let rejectingLibrary = LiveTestLibrary(rejectsLive: true)
    let fallbackTransport = LiveMediaTransport(movie: try Data(contentsOf: movie))
    let fallbackSaver = LivePhotoImageSaver(downloader: VideoDownloader(client: HTTPClient(transport: fallbackTransport)), library: rejectingLibrary)
    let fallback = try await fallbackSaver.save(image: image, asset: asset, platform: platform, creationDate: date, requestID: nil)
    #expect(fallback == .liveSaveFailedButStillSaved)
    #expect(await rejectingLibrary.liveAttempts == 1)
    #expect(await rejectingLibrary.dates == [date])
    #expect(await fallbackTransport.paths.count == 1)
}

@Test("paired video preserves the source duration and final frame at different lengths", arguments: [37, 173])
func pairedVideoPreservesSourceTimeline(frames: Int) async throws {
    let directory = try LivePhotoWorkspace.create()
    defer { LivePhotoWorkspace.cleanup(directory) }
    let movie = try await makeMotionMovie(in: directory, audible: false, frames: frames)
    let pair = try await LivePhotoVideoMetadataWriter().write(source: movie, identifier: UUID().uuidString, directory: directory)
    let input = AVURLAsset(url: movie)
    let output = AVURLAsset(url: pair)
    let expected = Double(frames) / 30
    #expect(abs(try await input.load(.duration).seconds - expected) < 0.002)
    #expect(abs(try await output.load(.duration).seconds - expected) < 0.002)
    // Compressed reads may include timing/decoder-preroll samples that are not display frames.
    func decodedFrameTimes(_ asset: AVURLAsset) async throws -> [Double] {
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(samples)
        try #require(reader.startReading())
        var times: [Double] = []
        while let sample = samples.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil { times.append(sample.presentationTimeStamp.seconds) }
        }
        #expect(reader.status == .completed)
        return times.sorted()
    }
    let originalFrames = try await decodedFrameTimes(input)
    let savedFrames = try await decodedFrameTimes(output)
    #expect(originalFrames.count == frames)
    #expect(savedFrames.count == frames)
    #expect(zip(originalFrames, savedFrames).allSatisfy { abs($0.0 - $0.1) < 0.002 })
    let last = try #require(savedFrames.last)
    #expect(abs(last - Double(frames - 1) / 30) < 0.002)
}

private final class LiveValidationCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }
    @discardableResult func finish(_ result: Result<Void, Error>) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
        return pending != nil
    }
}

@Test("Apple Photos recognizes an assembled Live Photo with no audio track")
@MainActor
func appleRecognizesSilentLivePhoto() async throws {
    let directory = try LivePhotoWorkspace.create()
    defer { LivePhotoWorkspace.cleanup(directory) }
    let still = try makeStill(in: directory, size: 256)
    let movie = try await makeMotionMovie(in: directory, audible: false, size: 256, frames: 90)
    let pair = try await LivePhotoAssembler().assemble(stillImageURL: still, motionVideoURL: movie)
    defer { LivePhotoWorkspace.cleanup(pair.temporaryDirectory) }
    let output = try await MotionAssetInspector().inspect(pair.pairedVideoURL)
    #expect(output.videoTrackCount == 1 && output.audioTrackCount == 0 && output.duration > 0)
    // Decode the paired MOV, not just its headers, to prove it retains the full motion.
    let pairedAsset = AVURLAsset(url: pair.pairedVideoURL)
    let pairedTrack = try #require(try await pairedAsset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: pairedAsset)
    let decoded = AVAssetReaderTrackOutput(track: pairedTrack,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(decoded)
    #expect(reader.startReading())
    var frameCount = 0
    while decoded.copyNextSampleBuffer() != nil { frameCount += 1 }
    #expect(reader.status == .completed)
    #expect(frameCount == 90)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        let completion = LiveValidationCompletion(continuation)
        let requestID = PHLivePhoto.request(withResourceFileURLs: [pair.photoURL, pair.pairedVideoURL],
            placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit) { photo, info in
            if info[PHLivePhotoInfoIsDegradedKey] as? Bool == true { return }
            if let error = info[PHLivePhotoInfoErrorKey] as? Error { completion.finish(.failure(error)) }
            // Headless macOS runners return a recognized PHLivePhoto with size zero.
            // Its MOV is decoded above; view rendering remains an iPhone device check.
            else if photo != nil { completion.finish(.success(())) }
            else { completion.finish(.failure(MediaError.mediaValidation("PHLivePhoto resource validation: photo=\(photo != nil), size=\(String(describing: photo?.size)), info=\(info)"))) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
            if completion.finish(.failure(LivePhotoError.pairedPhotoValidationFailed)) {
                PHLivePhoto.cancelRequest(withRequestID: requestID)
            }
        }
    }
}
