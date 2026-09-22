import Foundation

public enum AutomaticExtractionState: Equatable, Sendable {
    case idle, extracting(Int), waitingRetry(Int), paused(Int), success, cancelled, terminal
}

public enum ContinuousExtractionRetry {
    public static func delayNanoseconds(after attempt: Int) -> UInt64 {
        // Fixed short spacing: never grow to seconds and never overlap attempts.
        200_000_000
    }

    public static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let network = error as? NetworkError {
            switch network {
            case .cancelled: return false
            case let .httpStatus(code, _): return code == 403 || code == 429 || code >= 500
            case .invalidResponse, .timeout, .connection, .invalidContentType: return true
            default: return false
            }
        }
        guard let media = error as? MediaError else {
            return (error as? URLError).map { ![.cancelled, .badURL, .unsupportedURL, .userAuthenticationRequired].contains($0.code) } ?? false
        }
        switch media {
        case .network, .timeout, .missingMedia, .invalidContentType: return true
        case let .httpStatus(code, _): return code == 403 || code == 429 || code >= 500
        case let .parse(message):
            return !["已删除", "不存在", "私密", "无权限", "不可见", "安全验证", "ID 与分享"].contains(where: message.contains)
        default: return false
        }
    }

    /// Await one complete attempt before sleeping. No timers or fixed retry-count limit.
    @MainActor
    public static func run(
        startingAt: Int = 1,
        attempt: (Int) async -> Bool,
        waiting: (Int) -> Void,
        sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) async throws {
        var number = startingAt
        while true {
            try Task.checkCancellation()
            let shouldContinue = await attempt(number)
            try Task.checkCancellation()
            guard shouldContinue else { return }
            waiting(number)
            try await sleep(delayNanoseconds(after: number))
            number += 1
        }
    }
}
