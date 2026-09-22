import Foundation

public struct MotionProbeDiagnostic: Codable, Sendable {
    public var motionSource = ""
    public var status = "MOTION DOWNLOADING"
    public var originalHost = ""
    public var finalHost = ""
    public var httpStatus: Int?
    public var contentType = "unknown"
    public var contentLength: Int?
    public var downloadedBytes: Int?
    public var fileExtension = "unknown"
    public var signature = "unknown"
    public var assetError = "not inspected"
    public var videoTracks: Int?
    public var audioTracks: Int?
    public var duration: Double?
    public var redirectCount = 0
    public var summary: String {
        """
        Motion source: \(motionSource)
        Status: \(status)
        HTTP status: \(httpStatus.map(String.init) ?? "unknown")
        Original motion host: \(originalHost)
        Final URL host: \(finalHost)
        Redirects: \(redirectCount)
        Content-Type: \(contentType)
        Content-Length: \(contentLength.map(String.init) ?? "unknown")
        Downloaded bytes: \(downloadedBytes.map(String.init) ?? "unknown")
        Temp file extension: \(fileExtension)
        File signature: \(signature)
        AVAsset error: \(assetError)
        Video tracks: \(videoTracks.map(String.init) ?? "unknown")
        Audio tracks: \(audioTracks.map(String.init) ?? "unknown")
        Duration: \(duration.map { String(format: "%.3fs", $0) } ?? "unknown")
        """
    }
}

public struct MotionInspectionFailure: Error, Sendable {
    public var status: String
    public var detail: String
    public var videoTracks: Int?
    public var audioTracks: Int?
    public var duration: Double?
}

public enum MotionErrorDetail {
    public static func describe(_ error: Error, depth: Int = 0) -> String {
        let ns = error as NSError
        var description = "domain=\(ns.domain), code=\(ns.code), description=\(LiveDebugStore.safeText(ns.localizedDescription))"
        if depth < 3, let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            description += "; underlyingError={\(describe(underlying, depth: depth + 1))}"
        }
        return description
    }
}
