import Foundation

public enum MediaContentType: String, Codable, Sendable {
    case image
    case video
    case mixed
}

public struct MediaDebugInfo: Codable, Equatable, Sendable {
    public var provider: String
    public var parserPath: String
    public var redirectChain: [RedirectHop]
    public var candidateCount: Int
    public var currentCandidate: String?
    public var fallbackReason: String?
    public var httpStatus: Int?
    public var errorSummary: String?
    public var requestID: String?
    public var attempts: [AttemptTrace]
    public var webFallbackReason: String?

    public init(
        provider: String = "",
        parserPath: String = "",
        redirectChain: [RedirectHop] = [],
        candidateCount: Int = 0,
        currentCandidate: String? = nil,
        fallbackReason: String? = nil,
        httpStatus: Int? = nil,
        errorSummary: String? = nil,
        requestID: String? = nil,
        attempts: [AttemptTrace] = [],
        webFallbackReason: String? = nil
    ) {
        self.provider = provider
        self.parserPath = parserPath
        self.redirectChain = redirectChain
        self.candidateCount = candidateCount
        self.currentCandidate = currentCandidate
        self.fallbackReason = fallbackReason
        self.httpStatus = httpStatus
        self.errorSummary = errorSummary
        self.requestID = requestID
        self.attempts = attempts
        self.webFallbackReason = webFallbackReason
    }
}

public struct MediaResult: Codable, Equatable, Sendable {
    public var platform: Platform
    public var sourceURL: URL
    public var resolvedURL: URL
    public var contentType: MediaContentType
    public var title: String
    public var author: String?
    public var text: String
    public var images: [ImageAsset]
    public var videos: [VideoAsset]
    public var livePhotos: [LivePhotoAsset]
    public var metadata: [String: String]
    public var debug: MediaDebugInfo

    public init(
        platform: Platform,
        sourceURL: URL,
        resolvedURL: URL,
        contentType: MediaContentType,
        title: String,
        author: String? = nil,
        text: String = "",
        images: [ImageAsset] = [],
        videos: [VideoAsset] = [],
        livePhotos: [LivePhotoAsset] = [],
        metadata: [String: String] = [:],
        debug: MediaDebugInfo = .init()
    ) {
        self.platform = platform
        self.sourceURL = sourceURL
        self.resolvedURL = resolvedURL
        self.contentType = contentType
        self.title = title
        self.author = author
        self.text = text
        self.images = images
        self.videos = videos
        self.livePhotos = livePhotos
        self.metadata = metadata
        self.debug = debug
    }
}
