import Foundation

public enum MediaError: Error, Equatable, Sendable {
    case unsupportedURL
    case invalidURL(String)
    case redirectFailed(String)
    case network(String)
    case httpStatus(Int, String?)
    case timeout
    case parse(String)
    case missingMedia
    case candidateExhausted([String])
    case invalidContentType(String?)
    case mediaValidation(String)
    case permissionDenied
    case photoSaveFailed(String)
    case videoSaveFailed(String)
    case webFallbackRequired(String)
    case cancelled
}

extension MediaError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unsupportedURL: "目前只支持抖音和小红书的公开分享链接。"
        case let .invalidURL(message): message
        case let .redirectFailed(message): message
        case let .network(message): message
        case let .httpStatus(status, _): "上游服务器返回 HTTP \(status)。"
        case .timeout: "网络请求超时，请稍后重试。"
        case let .parse(message): message
        case .missingMedia: "页面已打开，但没有可靠解析到公开图片或视频。"
        case .candidateExhausted: "所有媒体候选均不可用。"
        case .invalidContentType: "服务器返回的媒体类型无效。"
        case let .mediaValidation(message): message
        case .permissionDenied: "没有获得照片图库写入权限。"
        case let .photoSaveFailed(message): message
        case let .videoSaveFailed(message): message
        case let .webFallbackRequired(message): message
        case .cancelled: "任务已取消。"
        }
    }
}
