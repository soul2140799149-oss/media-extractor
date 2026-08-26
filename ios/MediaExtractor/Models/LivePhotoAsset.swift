import Foundation

public struct LivePhotoAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var imageIndex: Int
    public var resourceID: String?
    public var imageCandidates: [ImageCandidate]
    public var videoCandidates: [VideoVariant]

    public init(
        id: String = UUID().uuidString,
        imageIndex: Int,
        resourceID: String? = nil,
        imageCandidates: [ImageCandidate],
        videoCandidates: [VideoVariant]
    ) {
        self.id = id
        self.imageIndex = imageIndex
        self.resourceID = resourceID
        self.imageCandidates = imageCandidates
        self.videoCandidates = videoCandidates
    }
}
