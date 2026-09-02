import Foundation

public struct TaskGenerationGate: Sendable {
    public private(set) var current: UUID

    public init(current: UUID = UUID()) {
        self.current = current
    }

    @discardableResult
    public mutating func begin() -> UUID {
        let generation = UUID()
        current = generation
        return generation
    }

    public mutating func invalidate() {
        current = UUID()
    }

    public func accepts(_ generation: UUID) -> Bool {
        generation == current
    }
}

public enum ExtractionTaskOutcomePolicy {
    public static func shouldPresentFailure(isCurrent: Bool, isCancelled: Bool) -> Bool {
        isCurrent && !isCancelled
    }
}
