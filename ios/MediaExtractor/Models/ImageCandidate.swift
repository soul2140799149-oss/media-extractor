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
        isKnownWatermarkedSource: Bool = false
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
    }
}
