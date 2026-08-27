import Foundation

public struct ImageCandidate: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var url: URL
    public var width: Int?
    public var height: Int?
    public var format: String?
    public var scene: String?
    public var priority: Int
    public var headers: [String: String]
    public var sourceField: String
    public var resourceID: String?
    public var fileID: String?
    public var dataSize: Int?
    public var isOriginal: Bool
    public var isKnownWatermarkedSource: Bool
    public var watermarkRisk: WatermarkRisk
    public var provenance: CandidateProvenance
    public var mirrorIndex: Int
    public var metadataRevision: Int
    public var selectionVersion: Int

    public init(
        id: String = UUID().uuidString,
        url: URL,
        width: Int? = nil,
        height: Int? = nil,
        format: String? = nil,
        scene: String? = nil,
        priority: Int = 100,
        headers: [String: String] = [:],
        sourceField: String,
        resourceID: String? = nil,
        fileID: String? = nil,
        dataSize: Int? = nil,
        isOriginal: Bool = false,
        isKnownWatermarkedSource: Bool = false,
        watermarkRisk: WatermarkRisk? = nil,
        provenance: CandidateProvenance? = nil,
        mirrorIndex: Int = 0,
        metadataRevision: Int = 0,
        selectionVersion: Int = 1
    ) {
        self.id = id
        self.url = url
        self.width = width
        self.height = height
        self.format = format
        self.scene = scene
        self.priority = priority
        self.headers = headers
        self.sourceField = sourceField
        self.resourceID = resourceID
        self.fileID = fileID
        self.dataSize = dataSize
        self.isOriginal = isOriginal
        self.isKnownWatermarkedSource = isKnownWatermarkedSource
        self.watermarkRisk = watermarkRisk ?? (isKnownWatermarkedSource ? .watermarked : (isOriginal ? .clean : .unknown))
        self.provenance = provenance ?? CandidateProvenance.infer(sourceField: sourceField)
        self.mirrorIndex = mirrorIndex
        self.metadataRevision = metadataRevision
        self.selectionVersion = selectionVersion
    }
}
