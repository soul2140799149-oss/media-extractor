import Foundation

public struct DownloadedImage: Sendable {
    public var data: Data
    public var contentType: String?
    public var sourceURL: URL
    public var candidate: ImageCandidate

    public init(data: Data, contentType: String?, sourceURL: URL, candidate: ImageCandidate) {
        self.data = data
        self.contentType = contentType
        self.sourceURL = sourceURL
        self.candidate = candidate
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
