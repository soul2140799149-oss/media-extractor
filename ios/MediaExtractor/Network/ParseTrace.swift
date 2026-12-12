import Foundation

public struct AttemptTrace: Codable, Equatable, Sendable {
    public var requestID: String
    public var platform: Platform?
    public var phase: String
    public var attempt: Int
    public var safeURL: String
    public var host: String
    public var elapsedMilliseconds: Int
    public var statusCode: Int?
    public var contentType: String?
    public var byteCount: Int?
    public var retryReason: String?
    public var outcome: String
    public var candidateIndex: Int?
    public var candidateSource: String?

    public init(
        requestID: String,
        platform: Platform?,
        phase: String,
        attempt: Int,
        safeURL: String,
        host: String,
        elapsedMilliseconds: Int,
        statusCode: Int? = nil,
        contentType: String? = nil,
        byteCount: Int? = nil,
        retryReason: String? = nil,
        outcome: String,
        candidateIndex: Int? = nil,
        candidateSource: String? = nil
    ) {
        self.requestID = requestID
        self.platform = platform
        self.phase = phase
        self.attempt = attempt
        self.safeURL = safeURL
        self.host = host
        self.elapsedMilliseconds = elapsedMilliseconds
        self.statusCode = statusCode
        self.contentType = contentType
        self.byteCount = byteCount
        self.retryReason = retryReason
        self.outcome = outcome
        self.candidateIndex = candidateIndex
        self.candidateSource = candidateSource
    }
}

public actor ParseTraceRecorder {
    public let requestID: String
    private var attempts: [AttemptTrace] = []

    public init(requestID: String = UUID().uuidString) {
        self.requestID = requestID
    }

    public func record(_ attempt: AttemptTrace) {
        attempts.append(attempt)
    }

    public func snapshot() -> [AttemptTrace] {
        attempts
    }
}

public struct NetworkTraceContext: Sendable {
    public var requestID: String
    public var phase: String
    public var candidateIndex: Int?
    public var candidateSource: String?
    public var recorder: ParseTraceRecorder

    public init(
        requestID: String,
        phase: String,
        candidateIndex: Int? = nil,
        candidateSource: String? = nil,
        recorder: ParseTraceRecorder
    ) {
        self.requestID = requestID
        self.phase = phase
        self.candidateIndex = candidateIndex
        self.candidateSource = candidateSource
        self.recorder = recorder
    }
}

enum TraceSanitizer {
    static func safeURL(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil
        components?.password = nil
        components?.query = nil
        components?.fragment = nil
        return components?.url?.absoluteString ?? "invalid-url"
    }

    static func safeReason(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let urlError = error as? URLError { return "url_error_\(urlError.code.rawValue)" }
        if let networkError = error as? NetworkError {
            switch networkError {
            case let .httpStatus(status, _): return "http_\(status)"
            case .timeout: return "timeout"
            case .cancelled: return "cancelled"
            case .connection: return "connection"
            default: return String(describing: networkError)
            }
        }
        return String(describing: type(of: error))
    }
}
