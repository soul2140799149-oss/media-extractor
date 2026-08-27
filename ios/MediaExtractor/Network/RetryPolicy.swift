import Foundation

public enum RetryDisposition: String, Codable, Sendable {
    case retrySameRequest
    case tryNextCandidate
    case refreshMetadata
    case doNotRetry
}

public struct RetryPolicy: Sendable {
    public var maximumAttempts: Int
    public var baseDelay: TimeInterval
    public var maximumDelay: TimeInterval
    public var retryableStatusCodes: Set<Int>

    public init(
        maximumAttempts: Int = 3,
        baseDelay: TimeInterval = 0.5,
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
            return disposition(for: urlError) == .retrySameRequest
        }
        if let networkError = error as? NetworkError {
            switch networkError {
            case let .httpStatus(status, _): return disposition(forHTTPStatus: status) == .retrySameRequest
            case .timeout, .connection: return true
            default: return false
            }
        } else {
            return false
        }
    }

    public func disposition(forHTTPStatus status: Int, candidatesExhausted: Bool = false) -> RetryDisposition {
        if retryableStatusCodes.contains(status) { return .retrySameRequest }
        if [403, 404, 410].contains(status) {
            return candidatesExhausted ? .refreshMetadata : .tryNextCandidate
        }
        return .doNotRetry
    }

    public func disposition(for error: URLError) -> RetryDisposition {
        if error.code == .cancelled { return .doNotRetry }
        let transient: Set<URLError.Code> = [
            .timedOut, .cannotConnectToHost, .networkConnectionLost,
            .dnsLookupFailed, .notConnectedToInternet, .internationalRoamingOff,
            .callIsActive, .dataNotAllowed,
        ]
        return transient.contains(error.code) ? .retrySameRequest : .doNotRetry
    }

    public func delayNanoseconds(for attempt: Int, retryAfter: String? = nil) -> UInt64 {
        if let seconds = Self.retryAfterSeconds(retryAfter), seconds >= 0 {
            return UInt64(min(seconds, maximumDelay) * 1_000_000_000)
        }
        guard baseDelay > 0 else { return 0 }
        let scale = baseDelay / 0.5
        let jitterRange = attempt <= 1 ? 0.35...0.7 : 1.2...1.8
        let delay = min(maximumDelay, Double.random(in: jitterRange) * scale)
        return UInt64(delay * 1_000_000_000)
    }

    private static func retryAfterSeconds(_ value: String?) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(value) { return seconds }
        for format in ["EEE',' dd MMM yyyy HH':'mm':'ss z", "EEEE',' dd-MMM-yy HH':'mm':'ss z"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return max(0, date.timeIntervalSinceNow) }
        }
        return nil
    }
}
