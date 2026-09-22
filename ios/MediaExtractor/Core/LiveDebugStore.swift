import Foundation

public extension Notification.Name { static let liveDebugChanged = Notification.Name("MediaExtractor.liveDebugChanged") }

public final class LiveDebugStore: @unchecked Sendable {
    public static let shared = LiveDebugStore()
    private let lock = NSLock()
    private var records: [String: [String: Data]] = [:]
    private var statuses: [String: String] = [:]
    public init() {}

    public static func workID(_ result: MediaResult) -> String {
        let id = result.metadata["contentID"] ?? ""
        return safeID(id) ? id : ColdLaunchDiagnosticBuffer.hash(result.sourceURL.absoluteString)
    }
    private static func safeID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    public func record(workID: String, name: String, value: Any) {
        #if DEBUG
        guard Self.safeID(workID), Self.safeID(name),
              let data = try? JSONSerialization.data(withJSONObject: Self.sanitize(value), options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return }
        lock.lock()
        if records.count >= 8, records[workID] == nil { records.removeAll(); statuses.removeAll() }
        records[workID, default: [:]][name] = data
        lock.unlock()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiveDebug").appendingPathComponent(workID)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(name + ".json"), options: .atomic)
        NotificationCenter.default.post(name: .liveDebugChanged, object: nil)
        #endif
    }

    public func setProbe(workID: String, index: Int, status: String, detail: String) {
        #if DEBUG
        lock.lock(); statuses["\(workID):\(index)"] = status; lock.unlock()
        record(workID: workID, name: "probe_\(index)", value: ["status": status, "detail": detail])
        #endif
    }
    public func probeStatus(workID: String, index: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        return statuses["\(workID):\(index)"] ?? "PROBE NOT RUN"
    }

    public func export(_ result: MediaResult) throws -> URL {
        let id = Self.workID(result)
        let rows: [[String: Any]] = result.images.map { image in
            ["sourceIndex": image.sourceIndex ?? image.index, "still": image.candidates.isEmpty ? "MISSING" : "FOUND",
             "isLiveCandidate": image.isLiveCandidate, "motionResolved": image.motionURL != nil,
             "livePhoto": image.livePhotoHint ?? false, "motionURL": image.motionURL == nil ? "NONE" : "FOUND",
             "motionSource": image.motion?.candidates.first?.sourceField ?? "NONE", "matchingEvidence": image.motion?.matchingEvidence ?? "NONE",
             "motionCandidateCount": image.motion?.candidates.count ?? 0,
             "probe": probeStatus(workID: id, index: image.sourceIndex ?? image.index)]
        }
        record(workID: id, name: "summary", value: ["workID": id, "platform": result.platform.rawValue, "imageCount": result.images.count, "images": rows, "metadata": result.metadata])
        lock.lock(); let saved = records[id] ?? [:]; lock.unlock()
        let contents = saved.mapValues { (try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed)) ?? NSNull() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiveDebug").appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("MediaExtractor-\(result.platform.rawValue)-diagnostic.json")
        try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        return url
    }

    public static func sanitize(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, value) in dictionary {
                let lower = key.lowercased()
                if ["cookie", "token", "password", "authorization", "signature", "secret", "xsec", "credential"].contains(where: lower.contains) { continue }
                if ["sig", "sign", "auth", "access_key", "api_key"].contains(lower) { continue }
                if ["desc", "title", "nickname", "author", "user", "share_info"].contains(lower) { continue }
                result[key] = sanitize(value)
            }
            return result
        }
        if let array = value as? [Any] { return array.prefix(500).map(sanitize) }
        if let string = value as? String { return safeText(string) }
        return value
    }

    public static func safeText(_ text: String) -> String {
        var result = text
        if let regex = try? NSRegularExpression(pattern: #"(?:https?:)?//[^\s\"'<>]+"#) {
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let range = Range(match.range, in: result), var url = URLComponents(string: String(result[range])) else { continue }
                url.query = nil; url.fragment = nil; url.user = nil; url.password = nil
                result.replaceSubrange(range, with: url.string ?? "[URL]")
            }
        }
        result = result.replacingOccurrences(of: #"(?i)(cookie|token|authorization|password|signature|xsec[^\s:=]*)\s*[:=]\s*[^\s,;]+"#, with: "$1=[REDACTED]", options: .regularExpression)
        return String(result.prefix(8000))
    }
}
