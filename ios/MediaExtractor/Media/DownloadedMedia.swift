import Foundation

public struct DownloadedImage: Sendable {
    public var data: Data
    public var contentType: String?
    public var sourceURL: URL
    public var candidate: ImageCandidate
    public var actualUTI: String?
    public var width: Int?
    public var height: Int?

    public init(
        data: Data,
        contentType: String?,
        sourceURL: URL,
        candidate: ImageCandidate,
        actualUTI: String? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.data = data
        self.contentType = contentType
        self.sourceURL = sourceURL
        self.candidate = candidate
        self.actualUTI = actualUTI
        self.width = width
        self.height = height
    }
}

public struct DownloadedVideo: Sendable {
    public var fileURL: URL
    public var contentType: String?
    public var sourceURL: URL
    public var candidate: VideoVariant

    public init(fileURL: URL, contentType: String?, sourceURL: URL, candidate: VideoVariant) {
        self.fileURL = fileURL
        self.contentType = contentType
        self.sourceURL = sourceURL
        self.candidate = candidate
    }
}
