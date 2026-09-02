import Foundation

public enum ExtractionAttemptSource: String, Codable, Sendable {
    case coldLaunchAuto
    case foregroundAuto
    case manual
    case internalAutoRetry
}

public struct ExtractionAttemptIdentity: Equatable, Sendable {
    public var source: ExtractionAttemptSource
    public var attemptNumber: Int
    public var processLaunchID: String
    public var taskGenerationID: UUID
    public var clipboardObservationID: ClipboardObservationID?
    public var supportedURLKey: String?

    public init(
        source: ExtractionAttemptSource,
        attemptNumber: Int,
        processLaunchID: String,
        taskGenerationID: UUID,
        clipboardObservationID: ClipboardObservationID?,
        supportedURLKey: String?
    ) {
        self.source = source
        self.attemptNumber = attemptNumber
        self.processLaunchID = processLaunchID
        self.taskGenerationID = taskGenerationID
        self.clipboardObservationID = clipboardObservationID
        self.supportedURLKey = supportedURLKey
    }
}

public struct ExtractionAttemptSequence: Sendable {
    public let processLaunchID: String
    public private(set) var attemptCount = 0
    public private(set) var hasStartedFirstClipboardAuto = false

    public init(processLaunchID: String = UUID().uuidString) {
        self.processLaunchID = processLaunchID
    }

    public mutating func beginManual(generation: UUID) -> ExtractionAttemptIdentity {
        begin(source: .manual, generation: generation, item: nil)
    }

    public mutating func beginClipboardAuto(
        generation: UUID,
        item: ClipboardExtractionItem
    ) -> ExtractionAttemptIdentity {
        let source: ExtractionAttemptSource = hasStartedFirstClipboardAuto ? .foregroundAuto : .coldLaunchAuto
        hasStartedFirstClipboardAuto = true
        return begin(source: source, generation: generation, item: item)
    }

    public mutating func beginInternalRetry(
        generation: UUID,
        item: ClipboardExtractionItem
    ) -> ExtractionAttemptIdentity {
        begin(source: .internalAutoRetry, generation: generation, item: item)
    }

    private mutating func begin(
        source: ExtractionAttemptSource,
        generation: UUID,
        item: ClipboardExtractionItem?
    ) -> ExtractionAttemptIdentity {
        attemptCount += 1
        return ExtractionAttemptIdentity(
            source: source,
            attemptNumber: attemptCount,
            processLaunchID: processLaunchID,
            taskGenerationID: generation,
            clipboardObservationID: item?.observationID,
            supportedURLKey: item?.supportedURLKey
        )
    }
}

public enum ColdLaunchRetryPolicy {
    public static func shouldRetry(
        error: Error,
        attempt: ExtractionAttemptIdentity,
        isCurrentGeneration: Bool,
        latestClipboardObservationID: ClipboardObservationID?
    ) -> Bool {
        guard attempt.source == .coldLaunchAuto,
              isCurrentGeneration,
              attempt.clipboardObservationID == latestClipboardObservationID,
              !isPermanent(error),
              !isCancellation(error)
        else { return false }
        return true
    }

    public static func ownsLatestObservation(
        original: ClipboardObservationID,
        latest: ClipboardObservationID?,
        isCurrentGeneration: Bool
    ) -> Bool {
        isCurrentGeneration && latest == original
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let mediaError = error as? MediaError, mediaError == .cancelled { return true }
        if let networkError = error as? NetworkError, networkError == .cancelled { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private static func isPermanent(_ error: Error) -> Bool {
        if let mediaError = error as? MediaError {
            switch mediaError {
            case .unsupportedURL, .invalidURL, .clipboardPermissionUnavailable,
                 .permissionDenied, .photoSaveFailed, .videoSaveFailed:
                return true
            case let .httpStatus(status, _):
                return status == 404 || status == 410
            default:
                return false
            }
        }
        if let networkError = error as? NetworkError,
           case let .httpStatus(status, _) = networkError {
            return status == 404 || status == 410
        }
        return false
    }
}

public enum ColdLaunchFailureStage: String, Codable, Sendable {
    case clipboard
    case urlDetection
    case routing
    case redirect
    case firstHTTP
    case providerParse
    case mediaValidation
    case cancellation
    case other

    public static func classify(_ error: Error) -> ColdLaunchFailureStage {
        if error is CancellationError { return .cancellation }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? .cancellation : .firstHTTP
        }
        if let networkError = error as? NetworkError {
            switch networkError {
            case .cancelled: return .cancellation
            case .redirectLoop, .tooManyRedirects, .missingRedirectLocation: return .redirect
            default: return .firstHTTP
            }
        }
        guard let mediaError = error as? MediaError else { return .other }
        switch mediaError {
        case .unsupportedURL, .invalidURL: return .urlDetection
        case .redirectFailed: return .redirect
        case .network, .httpStatus, .timeout, .invalidContentType: return .firstHTTP
        case .parse, .webFallbackRequired: return .providerParse
        case .missingMedia, .candidateExhausted, .mediaValidation,
             .noCleanVideo, .noVerifiedCleanCandidate: return .mediaValidation
        case .cancelled: return .cancellation
        case .clipboardPermissionUnavailable: return .clipboard
        default: return .other
        }
    }
}
