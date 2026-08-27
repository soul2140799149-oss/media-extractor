import Foundation

public enum ImageAssetResolutionState: String, Codable, Equatable, Sendable {
    case unresolved
    case resolving
    case resolvedOriginal
    case previewOnly
    case failed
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
        self.candidateVersion = candidateVersion
        self.resolutionState = resolutionState
    }
}
