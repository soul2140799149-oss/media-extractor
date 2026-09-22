import Foundation
@preconcurrency import AVFoundation
import CoreMedia

public struct LivePhotoVideoMetadataWriter: Sendable {
    public init() {}
    public static let contentKey = "com.apple.quicktime.content.identifier"
    public static let stillKey = "com.apple.quicktime.still-image-time"

    public func write(source: URL, identifier: String, directory: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard videos.count == 1 else { throw LivePhotoError.unsupportedVideoTrack }
        let destination = directory.appendingPathComponent("paired.mov")
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        var channels: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in videos + audio {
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
            guard adaptor.append(AVTimedMetadataGroup(items: [time], timeRange: CMTimeRange(
                start: .zero, duration: CMTime(value: 1, timescale: 30)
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
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw LivePhotoError.assetWriterFailed }
            let verified = AVURLAsset(url: destination)
            let outputAudio = try await verified.loadTracks(withMediaType: .audio)
            let outputMetadata = try await verified.loadTracks(withMediaType: .metadata)
            let metadata = try await verified.load(.metadata)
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
