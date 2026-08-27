import Foundation

public protocol PasteboardProviding {
    var hasStrings: Bool { get }
    var changeCount: Int { get }
    var string: String? { get }
}

public enum ClipboardInspection: Equatable, Sendable {
    case unchanged
    case ignored
    case readUnavailable
    case autoFill(String)
}

public struct ClipboardIngestor: Sendable {
    public private(set) var lastSeenPasteboardChangeCount: Int
    public private(set) var lastClipboardContentHash: UInt64?
    public private(set) var lastAutoFilledURL: String?

    public init(lastSeenPasteboardChangeCount: Int = -1) {
        self.lastSeenPasteboardChangeCount = lastSeenPasteboardChangeCount
    }

    public mutating func inspect(
        _ pasteboard: PasteboardProviding,
        autoReadEnabled: Bool,
        isBusy: Bool,
        currentText: String
    ) -> ClipboardInspection {
        guard pasteboard.changeCount != lastSeenPasteboardChangeCount else { return .unchanged }
        lastSeenPasteboardChangeCount = pasteboard.changeCount
        guard autoReadEnabled, !isBusy, pasteboard.hasStrings else { return .ignored }
        guard let text = pasteboard.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return .readUnavailable
        }
        let hash = Self.stableHash(text)
        guard hash != lastClipboardContentHash else { return .unchanged }
        lastClipboardContentHash = hash
        guard text != currentText,
              let url = try? URLExtractor().extractFirstURL(from: text),
              (try? PlatformRouter().identify(url)) != nil
        else { return .ignored }
        var safeComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
        safeComponents?.query = nil
        safeComponents?.fragment = nil
        lastAutoFilledURL = safeComponents?.url?.absoluteString
        return .autoFill(text)
    }

    private static func stableHash(_ value: String) -> UInt64 {
        value.utf8.reduce(14_695_981_039_346_656_037) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }
}
