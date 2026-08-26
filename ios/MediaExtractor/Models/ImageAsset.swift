import Foundation

public struct ImageAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var index: Int
    public var width: Int?
    public var height: Int?
    public var resourceID: String?
    public var candidates: [ImageCandidate]
    public var livePhotoVideoCandidates: [VideoVariant]
    public var sourceArray: String?
    public var candidateVersion: String

    public init(
        id: String = UUID().uuidString,
        index: Int,
        width: Int? = nil,
        height: Int? = nil,
        resourceID: String? = nil,
        candidates: [ImageCandidate] = [],
        livePhotoVideoCandidates: [VideoVariant] = [],
        sourceArray: String? = nil,
        candidateVersion: String = ""
    ) {
        self.id = id
        self.index = index
        self.width = width
        self.height = height
        self.resourceID = resourceID
        self.candidates = candidates
        self.livePhotoVideoCandidates = livePhotoVideoCandidates
        self.sourceArray = sourceArray
        self.candidateVersion = candidateVersion
    }
}
