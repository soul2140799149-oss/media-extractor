import Foundation

public protocol PasteboardProviding {
    var hasStrings: Bool { get }
    var changeCount: Int { get }
    var string: String? { get }
}

public struct ClipboardSnapshot: PasteboardProviding, Equatable, Sendable {
    public var hasStrings: Bool
    public var changeCount: Int
    public var string: String?

    public init(hasStrings: Bool, changeCount: Int, string: String?) {
        self.hasStrings = hasStrings
        self.changeCount = changeCount
        self.string = string
    }

    public var hasReadableText: Bool {
        hasStrings && !(string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

public struct ClipboardStabilitySelection: Equatable, Sendable {
    public var snapshot: ClipboardSnapshot
    public var isStable: Bool
    public var usedLatestObservation: Bool
}

public enum ClipboardStabilityPolicy {
    public static func select(
        initial: ClipboardSnapshot,
        confirmation: ClipboardSnapshot
    ) -> ClipboardStabilitySelection {
        let isStable = initial.hasReadableText
            && confirmation.hasReadableText
            && initial.changeCount == confirmation.changeCount
            && initial.string == confirmation.string
        if confirmation.hasReadableText,
           (!initial.hasReadableText
            || confirmation.changeCount != initial.changeCount
            || confirmation.string != initial.string) {
            return ClipboardStabilitySelection(
                snapshot: confirmation,
                isStable: false,
                usedLatestObservation: true
            )
        }
        return ClipboardStabilitySelection(
            snapshot: initial.hasReadableText ? initial : confirmation,
            isStable: isStable,
            usedLatestObservation: false
        )
    }
}

public struct ClipboardObservationID: Equatable, Hashable, Sendable {
    public var changeCount: Int
    public var contentHash: UInt64

    public init(changeCount: Int, contentHash: UInt64) {
        self.changeCount = changeCount
        self.contentHash = contentHash
    }
}

public struct ClipboardAutoAttemptID: Equatable, Hashable, Sendable {
    public var observationID: ClipboardObservationID
    public var supportedURLKey: String

    public init(observationID: ClipboardObservationID, supportedURLKey: String) {
        self.observationID = observationID
        self.supportedURLKey = supportedURLKey
    }
}

public struct ClipboardExtractionItem: Equatable, Sendable {
    public var sourceText: String
    public var supportedURLKey: String
    public var observationID: ClipboardObservationID
    public var observedAt: Date

    public init(
        sourceText: String,
        supportedURLKey: String,
        observationID: ClipboardObservationID,
        observedAt: Date
    ) {
        self.sourceText = sourceText
        self.supportedURLKey = supportedURLKey
        self.observationID = observationID
        self.observedAt = observedAt
    }

    public var normalizedURL: String { supportedURLKey }
    public var contentHash: UInt64 { observationID.contentHash }
    public var autoAttemptID: ClipboardAutoAttemptID {
        ClipboardAutoAttemptID(observationID: observationID, supportedURLKey: supportedURLKey)
    }
}

public enum ClipboardInspection: Equatable, Sendable {
    case unchanged
    case ignored
    case readUnavailable
    case unsupported(ClipboardObservationID)
    case autoExtract(ClipboardExtractionItem)
    case queued(ClipboardExtractionItem)
}

public struct ClipboardIngestor: Sendable {
    public private(set) var lastSeenPasteboardChangeCount: Int
    public private(set) var lastClipboardContentHash: UInt64?
    public private(set) var lastObservedClipboardObservationID: ClipboardObservationID?
    public private(set) var lastStartedAutoAttemptID: ClipboardAutoAttemptID?
    public private(set) var lastCompletedAutoAttemptID: ClipboardAutoAttemptID?
    public private(set) var currentSupportedURLKey: String?
    public private(set) var lastAutoAttemptedURL: String?
    public private(set) var lastAutoAttemptedAt: Date?

    public init(lastSeenPasteboardChangeCount: Int = -1) {
        self.lastSeenPasteboardChangeCount = lastSeenPasteboardChangeCount
    }

    public mutating func inspect(
        _ pasteboard: PasteboardProviding,
        autoReadEnabled: Bool,
        isBusy: Bool,
        currentText: String,
        isEditorFocused: Bool = false,
        now: Date = Date()
    ) -> ClipboardInspection {
        guard pasteboard.changeCount != lastSeenPasteboardChangeCount else { return .unchanged }
        guard autoReadEnabled else { return .ignored }
        guard pasteboard.hasStrings else { return .readUnavailable }
        guard let sourceText = pasteboard.string,
              !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .readUnavailable
        }
        let hash = Self.stableHash(sourceText)
        let observationID = ClipboardObservationID(changeCount: pasteboard.changeCount, contentHash: hash)
        lastSeenPasteboardChangeCount = pasteboard.changeCount
        lastClipboardContentHash = hash
        lastObservedClipboardObservationID = observationID
        guard let url = URLExtractor().extractFirstSupportedURL(from: sourceText),
              let supportedURLKey = Self.supportedURLKey(url)
        else {
            currentSupportedURLKey = nil
            return .unsupported(observationID)
        }
        currentSupportedURLKey = supportedURLKey
        if isEditorFocused, !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .ignored
        }
        let item = ClipboardExtractionItem(
            sourceText: sourceText,
            supportedURLKey: supportedURLKey,
            observationID: observationID,
            observedAt: now
        )
        return isBusy ? .queued(item) : .autoExtract(item)
    }

    public mutating func markAutoAttempt(_ item: ClipboardExtractionItem) {
        lastStartedAutoAttemptID = item.autoAttemptID
        lastAutoAttemptedURL = item.supportedURLKey
        lastAutoAttemptedAt = item.observedAt
    }

    public mutating func markAutoAttemptCompleted(_ item: ClipboardExtractionItem) {
        guard lastStartedAutoAttemptID == item.autoAttemptID else { return }
        lastCompletedAutoAttemptID = item.autoAttemptID
    }

    private static func supportedURLKey(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.port == 80 && components.scheme == "http" { components.port = nil }
        if components.port == 443 && components.scheme == "https" { components.port = nil }
        return components.url?.absoluteString
    }

    private static func stableHash(_ value: String) -> UInt64 {
        value.utf8.reduce(14_695_981_039_346_656_037) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }
}
