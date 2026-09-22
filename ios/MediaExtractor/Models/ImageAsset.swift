import Foundation

public enum ImageAssetResolutionState: String, Codable, Equatable, Sendable {
    case unresolved
    case resolving
    case resolvedOriginal
    case previewOnly
    case failed
}

public enum XHSResourceIdentityClass: String, Codable, Equatable, Sendable {
    case notesPrePost
    case spectrum
    case uhdr
    case direct1040
    case direct1000
    case otherOriginalToken
    case uuidDisplayDerivative
    case legacyDisplayPath
    case webpicDisplay
    case unknown

    public var isHighConfidenceOriginal: Bool {
        switch self {
        case .notesPrePost, .spectrum, .uhdr, .direct1040, .direct1000, .otherOriginalToken:
            return true
        case .uuidDisplayDerivative, .legacyDisplayPath, .webpicDisplay, .unknown:
            return false
        }
    }
}

public struct ImageAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var index: Int
    public var width: Int?
    public var height: Int?
    public var resourceID: String?
    public var candidates: [ImageCandidate]
    public var sourceArray: String?
    public var resourcePath: String?
    public var resourceIdentityClass: XHSResourceIdentityClass
    public var candidateVersion: String
    public var resolutionState: ImageAssetResolutionState
    /// Original position before invalid still items are filtered from the gallery.
    public var sourceIndex: Int?
    public var motion: ImageMotionResource?
    public var livePhotoHint: Bool?
    public var motionURL: URL? { motion?.candidates.first?.url }
    public var motionHeaders: [String: String]? { motion?.candidates.first?.headers }
    public var isLiveCandidate: Bool { livePhotoHint == true || motion != nil }

    public init(
        id: String = UUID().uuidString,
        index: Int,
        width: Int? = nil,
        height: Int? = nil,
        resourceID: String? = nil,
        candidates: [ImageCandidate] = [],
        sourceArray: String? = nil,
        resourcePath: String? = nil,
        resourceIdentityClass: XHSResourceIdentityClass = .unknown,
        candidateVersion: String = "",
        resolutionState: ImageAssetResolutionState = .unresolved,
        motion: ImageMotionResource? = nil,
        livePhotoHint: Bool? = nil
    ) {
        self.id = id
        self.index = index
        self.width = width
        self.height = height
        self.resourceID = resourceID
        self.candidates = candidates
        self.sourceArray = sourceArray
        self.resourcePath = resourcePath
        self.resourceIdentityClass = resourceIdentityClass
        self.candidateVersion = candidateVersion
        self.resolutionState = resolutionState
        self.sourceIndex = index
        self.motion = motion
        self.livePhotoHint = livePhotoHint
    }
}

public struct ImageMotionResource: Codable, Equatable, Sendable {
    public var candidates: [VideoVariant]
    public var matchingEvidence: String

    public init(candidates: [VideoVariant], matchingEvidence: String) {
        self.candidates = candidates
        self.matchingEvidence = matchingEvidence
    }
}
