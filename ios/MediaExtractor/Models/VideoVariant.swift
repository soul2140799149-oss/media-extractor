import Foundation

public enum WatermarkRisk: String, Codable, Equatable, Sendable {
    case cleanPreferred = "clean"
    case unknown
    case watermarkedKnown = "watermarked"
}

public enum SourceTrust: String, Codable, Equatable, Sendable {
    case originalStrong
    case originalProbable
    case displayUnknown
    case watermarkedKnown
}

public enum MediaCandidateKind: String, Codable, Equatable, Sendable {
    case image
    case video
}

public enum CandidateProvenance: String, Codable, Equatable, Sendable {
    case unknown
    case douyinWatermarkFreeImage
    case douyinOriginImage
    case douyinDisplayImage
    case douyinOwnerWatermarkImage
    case douyinBitRatePlayAddr
    case douyinRootPlayAddrH264
    case douyinRootPlayAddrH265
    case douyinRootPlayAddr256
    case douyinRootPlayAddr
    case douyinDerivedPlay
    case douyinPlaybackEndpoint
    case douyinWebKitStructuredPlayAddr
    case douyinWebKitVideoElement
    case douyinDownloadAddr
    case xhsInfoOriginal
    case xhsGeneratedCI
    case xhsGeneratedSNS
    case xhsURLDefault
    case xhsURLPre
    case xhsWebpicDisplay
    case xhsPreview
    case xhsOriginVideoKey
    case xhsStreamOrigin
    case xhsStreamMaster
    case xhsStreamBackup
    case xhsLegacyVideo
    case xhsOGVideo
    case xhsMetaVideo
    case douyinLiveMotion
    case xhsLiveMotion
    case xHLS
    case xMP4
    case xWebKitVideo

    public static func infer(sourceField: String) -> CandidateProvenance {
        let field = sourceField.lowercased()
        if field == "watermark_free_download_url_list" { return .douyinWatermarkFreeImage }
        if field == "origin_image" { return .douyinOriginImage }
        if field == "display_image" { return .douyinDisplayImage }
        if field == "owner_watermark_image" { return .douyinOwnerWatermarkImage }
        if (field.contains("bit_rate[") || field.contains("bitrateinfo["))
            && (field.contains("play_addr") || field.contains("playaddr")) {
            return .douyinBitRatePlayAddr
        }
        if field.contains("play_addr_h264") || field.contains("playaddrh264") { return .douyinRootPlayAddrH264 }
        if field.contains("play_addr_h265") || field.contains("playaddrh265")
            || field.contains("play_addr_265") || field.contains("playaddr265") {
            return .douyinRootPlayAddrH265
        }
        if field.contains("play_addr_256") || field.contains("playaddr256") { return .douyinRootPlayAddr256 }
        if field.contains("download_addr") || field.contains("downloadaddr") { return .douyinDownloadAddr }
        if field.contains("play_addr") || field.contains("playaddr") { return .douyinRootPlayAddr }
        if field.contains("originvideokey") { return .xhsOriginVideoKey }
        if field.contains("video.media.stream.origin") { return .xhsStreamOrigin }
        if field.contains("backupurls") || field.contains("backup_urls") { return .xhsStreamBackup }
        if field.contains("video.media.stream") { return .xhsStreamMaster }
        if field.hasPrefix("token.ci") || field.hasPrefix("file_id.ci") { return .xhsGeneratedCI }
        if field.hasPrefix("token.sns") || field.hasPrefix("file_id.sns") { return .xhsGeneratedSNS }
        if field.hasPrefix("infolist.") {
            return field.contains("ori") || field.contains("original") || field.contains("raw")
                ? .xhsInfoOriginal : .xhsPreview
        }
        if field == "urldefault" { return .xhsURLDefault }
        if field == "urlpre" { return .xhsURLPre }
        if field.contains("webpic") { return .xhsWebpicDisplay }
        if field.contains("preview") { return .xhsPreview }
        return .unknown
    }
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
    public var sourceTrust: SourceTrust
    public var provenance: CandidateProvenance
    public var platform: Platform?
    public var mediaKind: MediaCandidateKind
    public var parserSource: String
    public var classifierReason: [String]
    public var status: String
    public var sourceStrategy: String
    public var mirrorGroupID: String
    public var qualityGroupID: String
    public var mirrorIndex: Int
    public var metadataRevision: Int
    public var selectionVersion: Int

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
        sourceTrust: SourceTrust = .displayUnknown,
        provenance: CandidateProvenance? = nil,
        platform: Platform? = nil,
        mediaKind: MediaCandidateKind = .video,
        parserSource: String = "structured_state",
        classifierReason: [String] = [],
        status: String = "fallback_playback",
        sourceStrategy: String = "structured_unknown",
        mirrorGroupID: String = "",
        qualityGroupID: String = "",
        mirrorIndex: Int = 0,
        metadataRevision: Int = 0,
        selectionVersion: Int = 1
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
        self.sourceTrust = sourceTrust
        self.provenance = provenance ?? CandidateProvenance.infer(sourceField: sourceField)
        self.platform = platform
        self.mediaKind = mediaKind
        self.parserSource = parserSource
        self.classifierReason = classifierReason
        self.status = status
        self.sourceStrategy = sourceStrategy
        self.mirrorGroupID = mirrorGroupID
        self.qualityGroupID = qualityGroupID
        self.mirrorIndex = mirrorIndex
        self.metadataRevision = metadataRevision
        self.selectionVersion = selectionVersion
    }

    public var watermarkState: String {
        switch watermarkRisk {
        case .cleanPreferred: return "clean"
        case .unknown: return "unknown"
        case .watermarkedKnown: return "watermarked"
        }
    }
}
