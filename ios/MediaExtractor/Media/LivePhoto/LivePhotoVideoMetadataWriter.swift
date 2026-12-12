import Foundation
@preconcurrency import AVFoundation
import CoreMedia

public struct LivePhotoVideoMetadataWriter: Sendable {
    public init() {}
    public static let contentKey = "com.apple.quicktime.content.identifier"
    public static let stillKey = "com.apple.quicktime.still-image-time"

    struct Source {
        let asset: AVURLAsset
        let video: AVAssetTrack
        let audio: [AVAssetTrack]
        let duration: CMTime
    }

    // Inspect the precise asset once, then pass its loaded tracks directly to the reader.
    func prepare(_ source: URL) async throws -> Source {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (tracks, duration, playable) = try await asset.load(.tracks, .duration, .isPlayable)
        let videos = tracks.filter { $0.mediaType == .video }
        guard playable, duration.isNumeric, duration > .zero, videos.count == 1,
              let video = videos.first else { throw LivePhotoError.unsupportedVideoTrack }
        return Source(asset: asset, video: video, audio: tracks.filter { $0.mediaType == .audio }, duration: duration)
    }

    public func write(source: URL, identifier: String, directory: URL) async throws -> URL {
        let prepared = try await prepare(source)
        return try await write(prepared, identifier: identifier, directory: directory)
    }

    func write(_ source: Source, identifier: String, directory: URL) async throws -> URL {
        try Task.checkCancellation()
        let asset = source.asset
        let videoTrack = source.video
        let audio = source.audio
        let sourceDuration = source.duration
        let sourceVideoRange = try await videoTrack.load(.timeRange)
        guard sourceVideoRange.duration > .zero else {
            throw LivePhotoError.unsupportedVideoTrack
        }
        let destination = directory.appendingPathComponent("paired.mov")
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        writer.movieTimeScale = max(600, sourceDuration.timescale, sourceVideoRange.duration.timescale)
        var channels: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in [videoTrack] + audio {
            let formats = try await track.load(.formatDescriptions)
            guard let format = formats.first else { throw LivePhotoError.unsupportedVideoTrack }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
            guard reader.canAdd(output), writer.canAdd(input) else { throw LivePhotoError.unsupportedVideoTrack }
            reader.add(output)
            writer.add(input)
            channels.append((output, input))
        }
        let content = AVMutableMetadataItem()
        content.keySpace = .quickTimeMetadata
        content.key = Self.contentKey as NSString
        content.value = identifier as NSString
        content.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [content]
        var format: CMFormatDescription?
        let specification: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/\(Self.stillKey)",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8,
        ]
        guard CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &format
        ) == noErr else { throw LivePhotoError.videoMetadataWriteFailed }
        let metadataInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        guard writer.canAdd(metadataInput) else { throw LivePhotoError.videoMetadataWriteFailed }
        writer.add(metadataInput)
        guard writer.startWriting(), reader.startReading() else { throw LivePhotoError.assetWriterFailed }
        writer.startSession(atSourceTime: .zero)
        do {
            let time = AVMutableMetadataItem()
            time.keySpace = .quickTimeMetadata
            time.key = Self.stillKey as NSString
            time.value = NSNumber(value: Int8(0))
            time.dataType = kCMMetadataBaseDataType_SInt8 as String
            // This is a marker for the still, not the duration of the video.
            let stillStart = max(.zero, sourceVideoRange.start)
            let stillDuration = min(CMTime(value: 1, timescale: 30), sourceDuration - stillStart)
            guard stillDuration > .zero, adaptor.append(AVTimedMetadataGroup(items: [time], timeRange: CMTimeRange(
                start: stillStart, duration: stillDuration
            ))) else { throw LivePhotoError.videoMetadataWriteFailed }
            metadataInput.markAsFinished()
            // Interleave compressed track samples with bounded memory. Preserve every audio track.
            var finished = Set<Int>()
            var lastProgress = ContinuousClock.now
            while finished.count < channels.count {
                try Task.checkCancellation()
                guard lastProgress.duration(to: .now) < .seconds(30) else { throw LivePhotoError.assetWriterFailed }
                guard writer.status == .writing else { throw LivePhotoError.assetWriterFailed }
                var advanced = false
                for (index, channel) in channels.enumerated() where !finished.contains(index) {
                    guard channel.1.isReadyForMoreMediaData else { continue }
                    if let sample = channel.0.copyNextSampleBuffer() {
                        guard channel.1.append(sample) else { throw LivePhotoError.assetWriterFailed }
                    } else {
                        guard reader.status != .failed else { throw LivePhotoError.assetWriterFailed }
                        channel.1.markAsFinished()
                        finished.insert(index)
                    }
                    advanced = true
                }
                if advanced { lastProgress = .now }
                else { try await Task.sleep(nanoseconds: 2_000_000) }
            }
            // An implicit end uses the last appended sample's timestamp, not necessarily
            // the source end (which includes the final sample's presentation duration).
            writer.endSession(atSourceTime: sourceDuration)
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw LivePhotoError.assetWriterFailed }
            let verified = AVURLAsset(url: destination, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let (outputDuration, tracks, metadata) = try await verified.load(.duration, .tracks, .metadata)
            let outputVideos = tracks.filter { $0.mediaType == .video }
            guard let outputVideo = outputVideos.first, outputVideos.count == 1 else {
                throw LivePhotoError.pairedPhotoValidationFailed
            }
            let outputVideoRange = try await outputVideo.load(.timeRange)
            let rounding = 1.0 / 600.0 + 0.000_001
            guard abs(sourceDuration.seconds - outputDuration.seconds) <= rounding,
                  abs(sourceVideoRange.end.seconds - outputVideoRange.end.seconds) <= rounding else {
                throw LivePhotoError.pairedPhotoValidationFailed
            }
            let outputAudio = tracks.filter { $0.mediaType == .audio }
            let outputMetadata = tracks.filter { $0.mediaType == .metadata }
            var matchingID = false
            for entry in metadata where entry.key as? String == Self.contentKey {
                if try await entry.load(.stringValue) == identifier { matchingID = true }
            }
            guard matchingID, !outputMetadata.isEmpty, outputAudio.count == audio.count else {
                throw LivePhotoError.pairedPhotoValidationFailed
            }
            return destination
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
    }
}
