import Foundation

public enum WatermarkRisk: String, Codable, Equatable, Sendable {
    case clean
    case unknown
    case watermarked
}

public struct VideoVariant: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var url: URL
    public var quality: String?
    public var width: Int?
    public var height: Int?
    public var codec: String?
    public var bitrate: Int?
    public var fps: Int?
    public var dataSize: Int?
    public var priority: Int
    public var headers: [String: String]
    public var sourceField: String
    public var resourceID: String?
    public var progressive: Bool?
    public var watermarkRisk: WatermarkRisk
    public var classifierReason: [String]
    public var status: String
    public var sourceStrategy: String
    public var mirrorGroupID: String
    public var qualityGroupID: String

    public init(
        id: String = UUID().uuidString,
        url: URL,
        quality: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        codec: String? = nil,
        bitrate: Int? = nil,
        fps: Int? = nil,
        dataSize: Int? = nil,
        priority: Int = 100,
        headers: [String: String] = [:],
        sourceField: String,
        resourceID: String? = nil,
        progressive: Bool? = nil,
        watermarkRisk: WatermarkRisk = .unknown,
        classifierReason: [String] = [],
        status: String = "fallback_playback",
        sourceStrategy: String = "structured_unknown",
        mirrorGroupID: String = "",
        qualityGroupID: String = ""
    ) {
        self.id = id
        self.url = url
        self.quality = quality
        self.width = width
        self.height = height
        self.codec = codec
        self.bitrate = bitrate
        self.fps = fps
        self.dataSize = dataSize
        self.priority = priority
        self.headers = headers
        self.sourceField = sourceField
        self.resourceID = resourceID
        self.progressive = progressive
        self.watermarkRisk = watermarkRisk
        self.classifierReason = classifierReason
        self.status = status
        self.sourceStrategy = sourceStrategy
        self.mirrorGroupID = mirrorGroupID
        self.qualityGroupID = qualityGroupID
    }

    public var watermarkState: String {
        switch watermarkRisk {
        case .clean: return "clean"
        case .unknown: return "unknown"
        case .watermarked: return "watermarked"
        }
    }
}
