import Foundation

public enum MediaFailureCategory: String, Codable, Sendable {
    case transientNetwork
    case rateLimited
    case candidateExpired
    case accessRestricted
    case deterministicParse
    case validation
    case permission
    case save
    case cancelled
}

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
    case noCleanVideo
    case noVerifiedCleanCandidate
    case livePhotoPairMissing
    case livePhotoAssemblyFailed(String)
    case clipboardPermissionUnavailable
    case cancelled
}

extension MediaError {
    public var category: MediaFailureCategory {
        switch self {
        case .timeout, .network, .redirectFailed: return .transientNetwork
        case let .httpStatus(status, _):
            if status == 429 { return .rateLimited }
            if [403, 404, 410].contains(status) { return .candidateExpired }
            return .accessRestricted
        case .candidateExhausted: return .candidateExpired
        case .unsupportedURL, .invalidURL, .parse, .missingMedia, .webFallbackRequired, .noCleanVideo, .noVerifiedCleanCandidate, .livePhotoPairMissing:
            return .deterministicParse
        case .invalidContentType, .mediaValidation: return .validation
        case .permissionDenied: return .permission
        case .photoSaveFailed, .videoSaveFailed, .livePhotoAssemblyFailed: return .save
        case .clipboardPermissionUnavailable: return .permission
        case .cancelled: return .cancelled
        }
    }
}

extension MediaError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unsupportedURL: "目前只支持抖音、小红书和 X/Twitter 的公开分享链接。"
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
        case .noCleanVideo: "只找到了已知带水印的视频源；为避免静默保存水印版，应用已停止。"
        case .noVerifiedCleanCandidate: "没有可验证的可信无水印候选；应用不会退回展示图或已知水印源。"
        case .livePhotoPairMissing: "没有找到与当前图片匹配的实况动态资源。"
        case let .livePhotoAssemblyFailed(message): "实况照片合成失败：\(message)"
        case .clipboardPermissionUnavailable: "系统未允许自动读取剪贴板，请使用“粘贴并识别”。"
        case .cancelled: "任务已取消。"
        }
    }
}
