public enum CanaryCheckID: String, CaseIterable, Identifiable, Hashable, Sendable {
    case appLaunch
    case httpsRequest
    case redirect
    case downloadTask
    case temporaryFile
    case webView
    case javaScript
    case cookieStore
    case photoAuthorization
    case savePhoto
    case saveVideo

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appLaunch: "App 启动"
        case .httpsRequest: "URLSession HTTPS"
        case .redirect: "HTTP redirect"
        case .downloadTask: "URLSessionDownloadTask"
        case .temporaryFile: "临时目录写入"
        case .webView: "WKWebView 页面加载"
        case .javaScript: "WKWebView JavaScript"
        case .cookieStore: "WKHTTPCookieStore"
        case .photoAuthorization: "Photos add-only 权限"
        case .savePhoto: "保存测试图片"
        case .saveVideo: "保存测试视频"
        }
    }
}

public enum CanaryCheckStatus: Equatable, Sendable {
    case pending
    case running
    case passed(String)
    case failed(String)
    case needsDevice(String)
}

public struct CanaryCheck: Identifiable, Equatable, Sendable {
    public let id: CanaryCheckID
    public var status: CanaryCheckStatus

    public init(id: CanaryCheckID, status: CanaryCheckStatus = .pending) {
        self.id = id
        self.status = status
    }
}

public struct CanaryChecklist: Equatable, Sendable {
    public private(set) var checks: [CanaryCheck]

    public init(ids: [CanaryCheckID] = CanaryCheckID.allCases) {
        checks = ids.map { CanaryCheck(id: $0) }
    }

    public mutating func set(_ status: CanaryCheckStatus, for id: CanaryCheckID) {
        guard let index = checks.firstIndex(where: { $0.id == id }) else { return }
        checks[index].status = status
    }

    public func status(for id: CanaryCheckID) -> CanaryCheckStatus? {
        checks.first(where: { $0.id == id })?.status
    }
}
