@preconcurrency import AVFoundation
import Foundation
import ImageIO
@preconcurrency import Photos
import UniformTypeIdentifiers

public actor AppleLivePhotoAssembler {
    public static let version = 2

    public init() {}

    public func assemble(
        staticImage: DownloadedImage,
        motionVideo: DownloadedVideo,
        metadata: LivePhotoPairingMetadata = .init()
    ) async throws -> PairedLivePhotoResources {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaExtractorLivePhoto", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            var trace: [LivePhotoStageTrace] = []
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let pairedPhotoURL = directory.appendingPathComponent("paired.jpg")
            let pairedVideoURL = directory.appendingPathComponent("paired.mov")
            try Self.writePairedPhoto(
                data: staticImage.data,
                assetIdentifier: metadata.assetIdentifier,
                destination: pairedPhotoURL
            )
            trace.append(.init(stage: .pairedPhotoWritten))
            guard try Self.readPairedPhotoIdentifier(from: pairedPhotoURL) == metadata.assetIdentifier else {
                throw MediaError.livePhotoAssemblyFailed("静态图片 MakerApple 17 配对标识回读不一致。")
            }
            trace.append(.init(stage: .pairedPhotoMetadataVerified))
            try await Self.writePairedVideo(
                source: motionVideo.fileURL,
                assetIdentifier: metadata.assetIdentifier,
                stillImageTimeFraction: metadata.stillImageTimeFraction,
                destination: pairedVideoURL
            )
            trace.append(.init(stage: .passthroughVideoWritten))
            try await Self.verifyPairedVideo(
                pairedVideoURL,
                assetIdentifier: metadata.assetIdentifier
            )
            trace.append(.init(stage: .pairedVideoMetadataVerified))
            var resources = PairedLivePhotoResources(
                assetIdentifier: metadata.assetIdentifier,
                pairedPhotoURL: pairedPhotoURL,
                pairedVideoURL: pairedVideoURL,
                temporaryDirectory: directory,
                trace: trace
            )
            if await smokeTest(resources) {
                resources.trace.append(.init(stage: .finalSmokeTestPassed, detail: "passthrough"))
                return resources
            }
            resources.trace.append(.init(stage: .fastSmokeTestFailed))
            let compatibilityURL = directory.appendingPathComponent("compatibility-h264.mov")
            try await Self.transcodeCompatibilityVideo(source: motionVideo.fileURL, destination: compatibilityURL)
            resources.trace.append(.init(stage: .compatibilityTranscodeWritten))
            try FileManager.default.removeItem(at: pairedVideoURL)
            try await Self.writePairedVideo(
                source: compatibilityURL,
                assetIdentifier: metadata.assetIdentifier,
                stillImageTimeFraction: metadata.stillImageTimeFraction,
                destination: pairedVideoURL
            )
            try await Self.verifyPairedVideo(pairedVideoURL, assetIdentifier: metadata.assetIdentifier)
            resources.trace.append(.init(stage: .compatibilityVideoPaired))
            guard await smokeTest(resources) else {
                throw MediaError.livePhotoAssemblyFailed("H.264 兼容重试后，PhotoKit 仍未能生成 PHLivePhoto。")
            }
            resources.trace.append(.init(stage: .finalSmokeTestPassed, detail: "h264_compatibility"))
            return resources
        } catch {
            try? FileManager.default.removeItem(at: directory)
            if let mediaError = error as? MediaError { throw mediaError }
            throw MediaError.livePhotoAssemblyFailed(error.localizedDescription)
        }
    }

    public func smokeTest(_ resources: PairedLivePhotoResources) async -> Bool {
        await withCheckedContinuation { continuation in
            PHLivePhoto.request(
                withResourceFileURLs: [resources.pairedPhotoURL, resources.pairedVideoURL],
                placeholderImage: nil,
                targetSize: .zero,
                contentMode: .aspectFit
            ) { livePhoto, info in
                if (info[PHLivePhotoInfoIsDegradedKey] as? Bool) == true { return }
                continuation.resume(returning: livePhoto != nil && info[PHLivePhotoInfoErrorKey] == nil)
            }
        }
    }

    public func cleanup(_ resources: PairedLivePhotoResources) {
        try? FileManager.default.removeItem(at: resources.temporaryDirectory)
    }

    private static func writePairedPhoto(
        data: Data,
        assetIdentifier: String,
        destination: URL
    ) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let imageDestination = CGImageDestinationCreateWithURL(
                destination as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
              )
        else {
            throw MediaError.livePhotoAssemblyFailed("静态图片无法由 ImageIO 解码。")
        }
        var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        var makerApple = properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] ?? [:]
        makerApple[LivePhotoPairingMetadata.imageAssetIdentifierKey] = assetIdentifier
        properties[kCGImagePropertyMakerAppleDictionary as String] = makerApple
        CGImageDestinationAddImageFromSource(imageDestination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(imageDestination) else {
            throw MediaError.livePhotoAssemblyFailed("无法写入静态图的 Apple 配对标识。")
        }
    }

    private static func readPairedPhotoIdentifier(from url: URL) throws -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let makerApple = properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]
        else { throw MediaError.livePhotoAssemblyFailed("无法回读静态图片配对元数据。") }
        return makerApple[LivePhotoPairingMetadata.imageAssetIdentifierKey] as? String
    }

    private static func writePairedVideo(
        source: URL,
        assetIdentifier: String,
        stillImageTimeFraction: Double,
        destination: URL
    ) async throws {
        let writer = try await LivePhotoVideoWriter(
            source: source,
            destination: destination,
            assetIdentifier: assetIdentifier,
            stillImageTimeFraction: stillImageTimeFraction
        )
        try await withCheckedThrowingContinuation { continuation in
            writer.start { result in continuation.resume(with: result) }
        }
    }

    private static func verifyPairedVideo(_ url: URL, assetIdentifier: String) async throws {
        let asset = AVURLAsset(url: url)
        let metadata = try await asset.load(.metadata)
        let identifier = metadata.first { item in
            item.identifier?.rawValue.hasSuffix(LivePhotoPairingMetadata.videoContentIdentifierKey) == true
        }
        let value = try await identifier?.load(.stringValue)
        guard value == assetIdentifier else {
            throw MediaError.livePhotoAssemblyFailed("paired MOV content identifier 回读不一致。")
        }
        let metadataTracks = try await asset.loadTracks(withMediaType: .metadata)
        guard !metadataTracks.isEmpty else {
            throw MediaError.livePhotoAssemblyFailed("paired MOV 缺少 still-image-time 元数据轨。")
        }
    }

    private static func transcodeCompatibilityVideo(source: URL, destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            throw MediaError.livePhotoAssemblyFailed("无法创建 H.264 兼容转码会话。")
        }
        exporter.outputURL = destination
        exporter.outputFileType = .mov
        exporter.shouldOptimizeForNetworkUse = false
        let exportBox = LivePhotoExportSessionBox(exporter)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            exportBox.exporter.exportAsynchronously {
                switch exportBox.exporter.status {
                case .completed: continuation.resume()
                case .cancelled: continuation.resume(throwing: MediaError.cancelled)
                default:
                    continuation.resume(throwing: exportBox.exporter.error ?? MediaError.livePhotoAssemblyFailed("H.264 兼容转码失败。"))
                }
            }
        }
    }
}

private final class LivePhotoVideoWriter: @unchecked Sendable {
    private final class TrackPipe: @unchecked Sendable {
        let input: AVAssetWriterInput
        let output: AVAssetReaderTrackOutput
        let queue: DispatchQueue

        init(input: AVAssetWriterInput, output: AVAssetReaderTrackOutput, queue: DispatchQueue) {
            self.input = input
            self.output = output
            self.queue = queue
        }
    }

    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let pipes: [TrackPipe]
    private let metadataInput: AVAssetWriterInput
    private let metadataAdaptor: AVAssetWriterInputMetadataAdaptor
    private let stillTime: CMTime
    private let stillDuration: CMTime

    init(
        source: URL,
        destination: URL,
        assetIdentifier: String,
        stillImageTimeFraction: Double
    ) async throws {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.livePhotoAssemblyFailed("动态资源没有视频轨。")
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        reader = try AVAssetReader(asset: asset)
        writer = try AVAssetWriter(outputURL: destination, fileType: .mov)

        var trackPipes: [TrackPipe] = []
        for track in [videoTrack] + audioTracks {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw MediaError.livePhotoAssemblyFailed("无法读取动态资源轨道。")
            }
            reader.add(output)

            let formatHint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(
                mediaType: track.mediaType,
                outputSettings: nil,
                sourceFormatHint: formatHint
            )
            input.expectsMediaDataInRealTime = false
            if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
            guard writer.canAdd(input) else {
                throw MediaError.livePhotoAssemblyFailed("无法写入动态资源轨道。")
            }
            writer.add(input)
            trackPipes.append(TrackPipe(
                input: input,
                output: output,
                queue: DispatchQueue(label: "mediaextractor.livephoto.\(track.mediaType.rawValue)")
            ))
        }
        pipes = trackPipes

        let contentIdentifier = AVMutableMetadataItem()
        contentIdentifier.key = LivePhotoPairingMetadata.videoContentIdentifierKey as NSString
        contentIdentifier.keySpace = .quickTimeMetadata
        contentIdentifier.value = assetIdentifier as NSString
        contentIdentifier.dataType = "com.apple.metadata.datatype.UTF-8"
        writer.metadata = [contentIdentifier]

        var formatDescription: CMFormatDescription?
        let specification: [NSString: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier:
                "mdta/\(LivePhotoPairingMetadata.stillImageTimeKey)",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType:
                "com.apple.metadata.datatype.int8",
        ]
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray,
            formatDescriptionOut: &formatDescription
        )
        guard status == noErr, let formatDescription else {
            throw MediaError.livePhotoAssemblyFailed("无法创建 still-image-time 元数据轨。")
        }
        metadataInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: formatDescription)
        metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        guard writer.canAdd(metadataInput) else {
            throw MediaError.livePhotoAssemblyFailed("无法加入 still-image-time 元数据轨。")
        }
        writer.add(metadataInput)

        let duration = try await asset.load(.duration)
        stillTime = CMTimeMultiplyByFloat64(duration, multiplier: stillImageTimeFraction)
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        let fps = max(1, Int32(nominalFrameRate.rounded()))
        stillDuration = CMTime(value: 1, timescale: fps)
    }

    func start(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        guard writer.startWriting(), reader.startReading() else {
            completion(.failure(reader.error ?? writer.error ?? MediaError.livePhotoAssemblyFailed("无法启动 Live Photo 视频配对。")))
            return
        }
        writer.startSession(atSourceTime: .zero)

        let stillItem = AVMutableMetadataItem()
        stillItem.key = LivePhotoPairingMetadata.stillImageTimeKey as NSString
        stillItem.keySpace = .quickTimeMetadata
        stillItem.value = NSNumber(value: Int8(0))
        stillItem.dataType = "com.apple.metadata.datatype.int8"
        let didAppendMetadata = metadataAdaptor.append(AVTimedMetadataGroup(
            items: [stillItem],
            timeRange: CMTimeRange(start: stillTime, duration: stillDuration)
        ))
        metadataInput.markAsFinished()
        guard didAppendMetadata else {
            reader.cancelReading()
            writer.cancelWriting()
            completion(.failure(MediaError.livePhotoAssemblyFailed("无法写入 still-image-time 元数据。")))
            return
        }

        let group = DispatchGroup()
        for pipe in pipes {
            group.enter()
            var finished = false
            pipe.input.requestMediaDataWhenReady(on: pipe.queue) {
                guard !finished else { return }
                while pipe.input.isReadyForMoreMediaData {
                    if let sample = pipe.output.copyNextSampleBuffer() {
                        guard pipe.input.append(sample) else {
                            finished = true
                            pipe.input.markAsFinished()
                            group.leave()
                            return
                        }
                    } else {
                        finished = true
                        pipe.input.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }
        group.notify(queue: DispatchQueue(label: "mediaextractor.livephoto.finish")) { [self] in
            if self.reader.status == .failed {
                self.writer.cancelWriting()
                completion(.failure(self.reader.error ?? MediaError.livePhotoAssemblyFailed("读取动态资源失败。")))
                return
            }
            self.writer.finishWriting {
                if self.writer.status == .completed {
                    completion(.success(()))
                } else {
                    completion(.failure(self.writer.error ?? MediaError.livePhotoAssemblyFailed("写入 paired MOV 失败。")))
                }
            }
        }
    }
}

private final class LivePhotoExportSessionBox: @unchecked Sendable {
    let exporter: AVAssetExportSession

    init(_ exporter: AVAssetExportSession) {
        self.exporter = exporter
    }
}
