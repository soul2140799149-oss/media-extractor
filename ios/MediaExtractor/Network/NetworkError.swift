import Foundation

public enum NetworkError: Error, Equatable, Sendable {
    case invalidResponse
    case timeout
    case connection(String)
    case httpStatus(Int, String?)
    case responseTooLarge(Int)
    case invalidContentType(String?)
    case missingRedirectLocation
    case redirectLoop
    case tooManyRedirects(Int)
    case cancelled
}

extension NetworkError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "服务器返回了无效响应。"
        case .timeout: "网络请求超时。"
        case let .connection(message): message
        case let .httpStatus(status, _): "上游服务器返回 HTTP \(status)。"
        case .responseTooLarge: "响应超过允许的大小限制。"
        case .invalidContentType: "服务器返回了不符合预期的 Content-Type。"
        case .missingRedirectLocation: "重定向响应缺少 Location。"
        case .redirectLoop: "检测到重定向循环。"
        case .tooManyRedirects: "重定向次数过多。"
        case .cancelled: "网络任务已取消。"
        }
    }
}
