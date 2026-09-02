import Foundation

public struct ColdLaunchDiagnosticEvent: Equatable, Sendable {
    public var timestamp: Date
    public var event: String
    public var attemptSource: ExtractionAttemptSource?
    public var attemptNumber: Int?
    public var taskGenerationID: String?
    public var clipboardObservationID: String?
    public var scenePhase: String?
    public var appActiveMilliseconds: Int?
    public var rawInputLength: Int?
    public var rawInputHash: String?
    public var supportedHost: String?
    public var supportedURLHash: String?
    public var networkSessionIdentity: String?
    public var cookieStoreReadyState: String?
    public var cookieCount: Int?
    public var requestPhase: String?
    public var httpStatusCode: Int?
    public var redirectCount: Int?
    public var finalHost: String?
    public var failureStage: ColdLaunchFailureStage?
    public var failureErrorType: String?
    public var resultMediaCount: Int?
    public var note: String?

    public init(
        timestamp: Date = Date(),
        event: String,
        attemptSource: ExtractionAttemptSource? = nil,
        attemptNumber: Int? = nil,
        taskGenerationID: String? = nil,
        clipboardObservationID: String? = nil,
        scenePhase: String? = nil,
        appActiveMilliseconds: Int? = nil,
        rawInputLength: Int? = nil,
        rawInputHash: String? = nil,
        supportedHost: String? = nil,
        supportedURLHash: String? = nil,
        networkSessionIdentity: String? = nil,
        cookieStoreReadyState: String? = nil,
        cookieCount: Int? = nil,
        requestPhase: String? = nil,
        httpStatusCode: Int? = nil,
        redirectCount: Int? = nil,
        finalHost: String? = nil,
        failureStage: ColdLaunchFailureStage? = nil,
        failureErrorType: String? = nil,
        resultMediaCount: Int? = nil,
        note: String? = nil
    ) {
        self.timestamp = timestamp
        self.event = event
        self.attemptSource = attemptSource
        self.attemptNumber = attemptNumber
        self.taskGenerationID = taskGenerationID
        self.clipboardObservationID = clipboardObservationID
        self.scenePhase = scenePhase
        self.appActiveMilliseconds = appActiveMilliseconds
        self.rawInputLength = rawInputLength
        self.rawInputHash = rawInputHash
        self.supportedHost = supportedHost
        self.supportedURLHash = supportedURLHash
        self.networkSessionIdentity = networkSessionIdentity
        self.cookieStoreReadyState = cookieStoreReadyState
        self.cookieCount = cookieCount
        self.requestPhase = requestPhase
        self.httpStatusCode = httpStatusCode
        self.redirectCount = redirectCount
        self.finalHost = finalHost
        self.failureStage = failureStage
        self.failureErrorType = failureErrorType
        self.resultMediaCount = resultMediaCount
        self.note = note
    }
}

public final class ColdLaunchDiagnosticBuffer: @unchecked Sendable {
    public let processLaunchID: String
    public let maximumEvents: Int

    private let lock = NSLock()
    private var events: [ColdLaunchDiagnosticEvent] = []

    public init(processLaunchID: String = UUID().uuidString, maximumEvents: Int = 100) {
        self.processLaunchID = processLaunchID
        self.maximumEvents = max(1, maximumEvents)
    }

    public func record(_ event: ColdLaunchDiagnosticEvent) {
        lock.lock()
        events.append(event)
        if events.count > maximumEvents {
            events.removeFirst(events.count - maximumEvents)
        }
        lock.unlock()
    }

    public func snapshot() -> [ColdLaunchDiagnosticEvent] {
        lock.lock()
        let copy = events
        lock.unlock()
        return copy
    }

    public func clear() {
        lock.lock()
        events.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    public func exportText() -> String {
        let formatter = ISO8601DateFormatter()
        let header = "MediaExtractor cold launch diagnostic v4\nprocessLaunchID=\(processLaunchID) maxEvents=\(maximumEvents)"
        let lines = snapshot().map { event in
            var fields = [
                "time=\(formatter.string(from: event.timestamp))",
                "event=\(event.event)",
                "processLaunchID=\(processLaunchID)",
            ]
            func append(_ key: String, _ value: String?) {
                if let value, !value.isEmpty { fields.append("\(key)=\(value)") }
            }
            append("attemptSource", event.attemptSource?.rawValue)
            append("attemptNumber", event.attemptNumber.map(String.init))
            append("taskGenerationID", event.taskGenerationID)
            append("clipboardObservationID", event.clipboardObservationID)
            append("scenePhase", event.scenePhase)
            append("appActiveMs", event.appActiveMilliseconds.map(String.init))
            append("rawInputLength", event.rawInputLength.map(String.init))
            append("rawInputHash", event.rawInputHash)
            append("supportedHost", event.supportedHost)
            append("supportedURLHash", event.supportedURLHash)
            append("networkSessionIdentity", event.networkSessionIdentity)
            append("cookieStoreReadyState", event.cookieStoreReadyState)
            append("cookieCount", event.cookieCount.map(String.init))
            append("requestPhase", event.requestPhase)
            append("httpStatus", event.httpStatusCode.map(String.init))
            append("redirectCount", event.redirectCount.map(String.init))
            append("finalHost", event.finalHost)
            append("failureStage", event.failureStage?.rawValue)
            append("failureErrorType", event.failureErrorType)
            append("resultMediaCount", event.resultMediaCount.map(String.init))
            append("note", event.note)
            return fields.joined(separator: " ")
        }
        return ([header] + lines).joined(separator: "\n")
    }

    public static func hash(_ value: String) -> String {
        let hash = value.utf8.reduce(14_695_981_039_346_656_037) { partial, byte in
            (partial ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }

    public static func observationDescription(_ observationID: ClipboardObservationID?) -> String? {
        observationID.map { "\($0.changeCount):\(String(format: "%016llx", $0.contentHash))" }
    }
}
