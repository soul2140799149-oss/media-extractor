import Foundation

public struct VideoAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var thumbnail: ImageCandidate?
    public var duration: Double?
    public var width: Int?
    public var height: Int?
    public var variants: [VideoVariant]
    public var downloadVariants: [VideoVariant]
    public var posterCandidates: [ImageCandidate]
    public var resourceID: String?
    public var candidateVersion: String
    public var diagnosticVariants: [VideoVariant]

    public init(
        id: String = UUID().uuidString,
        thumbnail: ImageCandidate? = nil,
        duration: Double? = nil,
        width: Int? = nil,
        height: Int? = nil,
        variants: [VideoVariant] = [],
        downloadVariants: [VideoVariant] = [],
        posterCandidates: [ImageCandidate] = [],
        resourceID: String? = nil,
        candidateVersion: String = "",
        diagnosticVariants: [VideoVariant] = []
    ) {
        self.id = id
        self.thumbnail = thumbnail
        self.duration = duration
        self.width = width
        self.height = height
        self.variants = variants
        self.downloadVariants = downloadVariants
        self.posterCandidates = posterCandidates
        self.resourceID = resourceID
        self.candidateVersion = candidateVersion
        self.diagnosticVariants = diagnosticVariants
    }
}
