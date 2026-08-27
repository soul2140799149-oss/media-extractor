import Foundation

public protocol PasteboardProviding {
    var hasStrings: Bool { get }
    var changeCount: Int { get }
    var string: String? { get }
}

public struct ClipboardExtractionItem: Equatable, Sendable {
    public var sourceText: String
    public var normalizedURL: String
    public var contentHash: UInt64
    public var observedAt: Date

    public init(sourceText: String, normalizedURL: String, contentHash: UInt64, observedAt: Date) {
        self.sourceText = sourceText
        self.normalizedURL = normalizedURL
        self.contentHash = contentHash
        self.observedAt = observedAt
    }
}

public enum ClipboardInspection: Equatable, Sendable {
    case unchanged
    case ignored
    case readUnavailable
    case autoExtract(ClipboardExtractionItem)
    case queued(ClipboardExtractionItem)
}

public struct ClipboardIngestor: Sendable {
    public private(set) var lastSeenPasteboardChangeCount: Int
    public private(set) var lastClipboardContentHash: UInt64?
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
        lastSeenPasteboardChangeCount = pasteboard.changeCount
        guard autoReadEnabled, pasteboard.hasStrings else { return .ignored }
        guard let text = pasteboard.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return .readUnavailable
        }
        let hash = Self.stableHash(text)
        guard hash != lastClipboardContentHash else { return .unchanged }
        lastClipboardContentHash = hash
        guard let url = supportedURL(in: text),
              let normalizedURL = Self.normalize(url)
        else { return .ignored }
        guard normalizedURL != lastAutoAttemptedURL else { return .unchanged }
        if isEditorFocused, !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .ignored
        }
        let item = ClipboardExtractionItem(
            sourceText: normalizedURL,
            normalizedURL: normalizedURL,
            contentHash: hash,
            observedAt: now
        )
        return isBusy ? .queued(item) : .autoExtract(item)
    }

    public mutating func markAutoAttempt(_ item: ClipboardExtractionItem) {
        lastAutoAttemptedURL = item.normalizedURL
        lastAutoAttemptedAt = item.observedAt
    }

    private func supportedURL(in text: String) -> URL? {
        URLExtractor().extractURLs(from: text).first { url in
            guard let platform = try? PlatformRouter().identify(url) else { return false }
            return platform != .twitter || URLSafetyPolicy.isTwitterStatusURL(url)
        }
    }

    private static func normalize(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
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
