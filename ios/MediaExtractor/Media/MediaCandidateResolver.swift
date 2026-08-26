import Foundation

public protocol MediaCandidateRepresentable: Sendable {
    var candidateIdentifier: String { get }
    var candidateURL: URL { get }
}

extension ImageCandidate: MediaCandidateRepresentable {
    public var candidateIdentifier: String { id }
    public var candidateURL: URL { url }
}

extension VideoVariant: MediaCandidateRepresentable {
    public var candidateIdentifier: String { id }
    public var candidateURL: URL { url }
}

public struct CandidateFailure: Equatable, Sendable {
    public var candidateIdentifier: String
    public var safeURL: String
    public var reason: String

    public init(candidateIdentifier: String, safeURL: String, reason: String) {
        self.candidateIdentifier = candidateIdentifier
        self.safeURL = safeURL
        self.reason = reason
    }
}

public struct CandidateResolution<Value: Sendable, Candidate: MediaCandidateRepresentable>: Sendable {
    public var value: Value
    public var candidate: Candidate
    public var candidateIndex: Int
    public var failures: [CandidateFailure]
    public var attempts: [AttemptTrace]
    public var metadataRefreshed: Bool

    public init(
        value: Value,
        candidate: Candidate,
        candidateIndex: Int,
        failures: [CandidateFailure] = [],
        attempts: [AttemptTrace] = [],
        metadataRefreshed: Bool = false
    ) {
        self.value = value
        self.candidate = candidate
        self.candidateIndex = candidateIndex
        self.failures = failures
        self.attempts = attempts
        self.metadataRefreshed = metadataRefreshed
    }
}

public enum CandidateBatchOutcome<Value: Sendable, Candidate: MediaCandidateRepresentable>: Sendable {
    case success(CandidateResolution<Value, Candidate>)
    case failure(MediaError)
}

public struct MediaCandidateResolver: Sendable {
    public init() {}

    public func resolve<Candidate: MediaCandidateRepresentable, Value: Sendable>(
        _ candidates: [Candidate],
        attempt: @escaping @Sendable (Candidate, Int) async throws -> Value
    ) async throws -> CandidateResolution<Value, Candidate> {
        var seen: Set<String> = []
        let unique = candidates.filter { seen.insert($0.candidateURL.absoluteString).inserted }
        var failures: [CandidateFailure] = []
        for (index, candidate) in unique.enumerated() {
            try Task.checkCancellation()
            do {
                let value = try await attempt(candidate, index)
                return CandidateResolution(
                    value: value,
                    candidate: candidate,
                    candidateIndex: index,
                    failures: failures,
                    attempts: [],
                    metadataRefreshed: false
                )
            } catch is CancellationError {
                throw MediaError.cancelled
            } catch let error as MediaError where error == .cancelled {
                throw error
            } catch {
                failures.append(CandidateFailure(
                    candidateIdentifier: candidate.candidateIdentifier,
                    safeURL: Self.safeURL(candidate.candidateURL),
                    reason: Self.safeReason(error)
                ))
            }
        }
        throw MediaError.candidateExhausted(failures.map { $0.reason })
    }

    public func resolveAll<Candidate: MediaCandidateRepresentable, Value: Sendable>(
        _ candidateGroups: [[Candidate]],
        maximumConcurrent: Int = 4,
        attempt: @escaping @Sendable (Candidate, Int) async throws -> Value
    ) async -> [CandidateBatchOutcome<Value, Candidate>] {
        let limit = max(1, min(4, maximumConcurrent))
        return await withTaskGroup(
            of: (Int, CandidateBatchOutcome<Value, Candidate>).self,
            returning: [CandidateBatchOutcome<Value, Candidate>].self
        ) { group in
            var iterator = candidateGroups.enumerated().makeIterator()
            for _ in 0..<min(limit, candidateGroups.count) {
                guard let item = iterator.next() else { break }
                group.addTask { await resolveGroup(item, attempt: attempt) }
            }
            var completed: [(Int, CandidateBatchOutcome<Value, Candidate>)] = []
            while let result = await group.next() {
                completed.append(result)
                if let item = iterator.next() {
                    group.addTask { await resolveGroup(item, attempt: attempt) }
                }
            }
            return completed.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    private func resolveGroup<Candidate: MediaCandidateRepresentable, Value: Sendable>(
        _ item: (offset: Int, element: [Candidate]),
        attempt: @escaping @Sendable (Candidate, Int) async throws -> Value
    ) async -> (Int, CandidateBatchOutcome<Value, Candidate>) {
        do {
            return (item.offset, .success(try await resolve(item.element, attempt: attempt)))
        } catch let error as MediaError {
            return (item.offset, .failure(error))
        } catch {
            return (item.offset, .failure(.network(error.localizedDescription)))
        }
    }

    private static func safeURL(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        return components?.url?.absoluteString ?? "invalid-url"
    }

    private static func safeReason(_ error: Error) -> String {
        if let network = error as? NetworkError {
            switch network {
            case let .httpStatus(status, _): return "HTTP \(status)"
            case .timeout: return "timeout"
            case .connection: return "connection"
            case .invalidContentType: return "invalid content type"
            case .responseTooLarge: return "response too large"
            default: return network.localizedDescription
            }
        }
        if let media = error as? MediaError { return media.localizedDescription }
        return String(describing: type(of: error))
    }
}
