import Foundation
import OSLog

struct ExtractionLifecycleTrace {
    private let logger = Logger(subsystem: "com.soul.mediaextractor", category: "lifecycle")

    func record(
        event: String,
        trigger: String = "lifecycle",
        taskID: UUID? = nil,
        observation: Int? = nil,
        host: String? = nil,
        reason: String? = nil,
        running: Bool = false,
        pending: Bool = false
    ) {
        let task = taskID.map { String($0.uuidString.prefix(8)) } ?? "none"
        let observationValue = observation.map(String.init) ?? "none"
        let safeHost = host ?? "none"
        let safeReason = reason ?? "none"
        logger.debug(
            "event=\(event, privacy: .public) trigger=\(trigger, privacy: .public) task=\(task, privacy: .public) observation=\(observationValue, privacy: .public) host=\(safeHost, privacy: .public) reason=\(safeReason, privacy: .public) running=\(running, privacy: .public) pending=\(pending, privacy: .public)"
        )
    }
}
