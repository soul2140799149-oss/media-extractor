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
    case unknown

    public var isHighConfidenceOriginal: Bool {
        switch self {
        case .notesPrePost, .spectrum, .uhdr, .direct1040, .direct1000, .otherOriginalToken:
            return true
        case .uuidDisplayDerivative, .legacyDisplayPath, .unknown:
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
    public var livePhotoVideoCandidates: [VideoVariant]
    public var sourceArray: String?
    public var resourcePath: String?
    public var resourceIdentityClass: XHSResourceIdentityClass
    public var candidateVersion: String
    public var resolutionState: ImageAssetResolutionState

    public init(
        id: String = UUID().uuidString,
        index: Int,
        width: Int? = nil,
        height: Int? = nil,
        resourceID: String? = nil,
        candidates: [ImageCandidate] = [],
        livePhotoVideoCandidates: [VideoVariant] = [],
        sourceArray: String? = nil,
        resourcePath: String? = nil,
        resourceIdentityClass: XHSResourceIdentityClass = .unknown,
        candidateVersion: String = "",
        resolutionState: ImageAssetResolutionState = .unresolved
    ) {
        self.id = id
        self.index = index
        self.width = width
        self.height = height
        self.resourceID = resourceID
        self.candidates = candidates
        self.livePhotoVideoCandidates = livePhotoVideoCandidates
        self.sourceArray = sourceArray
        self.resourcePath = resourcePath
        self.resourceIdentityClass = resourceIdentityClass
        self.candidateVersion = candidateVersion
        self.resolutionState = resolutionState
    }
}
