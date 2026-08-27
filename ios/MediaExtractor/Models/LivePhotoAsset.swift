import Foundation

public enum MediaAssetKind: String, Codable, Equatable, Sendable {
    case image
    case video
    case livePhoto
}

public struct LivePhotoAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var imageIndex: Int
    public var logicalIndex: Int
    public var platform: Platform?
    public var resourceID: String?
    public var sourceID: String?
    public var imageCandidates: [ImageCandidate]
    public var videoCandidates: [VideoVariant]

    public init(
        id: String = UUID().uuidString,
        imageIndex: Int,
        logicalIndex: Int? = nil,
        platform: Platform? = nil,
        resourceID: String? = nil,
        sourceID: String? = nil,
        imageCandidates: [ImageCandidate],
        videoCandidates: [VideoVariant]
    ) {
        self.id = id
        self.imageIndex = imageIndex
        self.logicalIndex = logicalIndex ?? imageIndex
        self.platform = platform
        self.resourceID = resourceID
        self.sourceID = sourceID ?? resourceID
        self.imageCandidates = imageCandidates
        self.videoCandidates = videoCandidates
    }
}

public struct PairedLivePhotoResources: Equatable, Sendable {
    public var assetIdentifier: String
    public var pairedPhotoURL: URL
    public var pairedVideoURL: URL
    public var temporaryDirectory: URL
    public var trace: [LivePhotoStageTrace]

    public init(
        assetIdentifier: String,
        pairedPhotoURL: URL,
        pairedVideoURL: URL,
        temporaryDirectory: URL,
        trace: [LivePhotoStageTrace] = []
    ) {
        self.assetIdentifier = assetIdentifier
        self.pairedPhotoURL = pairedPhotoURL
        self.pairedVideoURL = pairedVideoURL
        self.temporaryDirectory = temporaryDirectory
        self.trace = trace
    }
}

public enum LivePhotoAssemblyStage: String, Codable, Equatable, Sendable {
    case pairedPhotoWritten
    case pairedPhotoMetadataVerified
    case passthroughVideoWritten
    case pairedVideoMetadataVerified
    case fastSmokeTestFailed
    case compatibilityTranscodeWritten
    case compatibilityVideoPaired
    case finalSmokeTestPassed
}

public struct LivePhotoStageTrace: Codable, Equatable, Sendable {
    public var stage: LivePhotoAssemblyStage
    public var detail: String

    public init(stage: LivePhotoAssemblyStage, detail: String = "") {
        self.stage = stage
        self.detail = detail
    }
}

public struct LivePhotoPairingMetadata: Equatable, Sendable {
    public static let imageAssetIdentifierKey = "17"
    public static let videoContentIdentifierKey = "com.apple.quicktime.content.identifier"
    public static let stillImageTimeKey = "com.apple.quicktime.still-image-time"

    public var assetIdentifier: String
    public var stillImageTimeFraction: Double

    public init(assetIdentifier: String = UUID().uuidString, stillImageTimeFraction: Double = 0.5) {
        self.assetIdentifier = assetIdentifier
        self.stillImageTimeFraction = min(max(stillImageTimeFraction, 0), 1)
    }
}
