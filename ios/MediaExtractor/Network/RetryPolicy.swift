import Foundation

public struct RetryPolicy: Sendable {
    public var maximumAttempts: Int
    public var baseDelay: TimeInterval
    public var maximumDelay: TimeInterval
    public var retryableStatusCodes: Set<Int>

    public init(
        maximumAttempts: Int = 2,
        baseDelay: TimeInterval = 0.35,
        maximumDelay: TimeInterval = 3,
        retryableStatusCodes: Set<Int> = [408, 425, 429, 500, 502, 503, 504]
    ) {
        self.maximumAttempts = max(1, maximumAttempts)
        self.baseDelay = max(0, baseDelay)
        self.maximumDelay = max(baseDelay, maximumDelay)
        self.retryableStatusCodes = retryableStatusCodes
    }

    public func shouldRetry(error: Error, attempt: Int) -> Bool {
        guard attempt < maximumAttempts else { return false }
        if error is CancellationError { return false }
        if let urlError = error as? URLError {
            return [.timedOut, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet].contains(urlError.code)
        }
        if let networkError = error as? NetworkError {
            switch networkError {
            case let .httpStatus(status, _): return retryableStatusCodes.contains(status)
            case .timeout, .connection: return true
            default: return false
            }
        } else {
            return false
        }
    }

    public func delayNanoseconds(for attempt: Int, retryAfter: String? = nil) -> UInt64 {
        if let retryAfter, let seconds = TimeInterval(retryAfter), seconds >= 0 {
            return UInt64(min(seconds, maximumDelay) * 1_000_000_000)
        }
        let delay = min(maximumDelay, baseDelay * pow(2, Double(max(0, attempt - 1))))
        return UInt64(delay * 1_000_000_000)
    }
}
