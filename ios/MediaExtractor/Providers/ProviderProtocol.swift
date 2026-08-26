import Foundation

public protocol MediaProvider: Sendable {
    var platform: Platform { get }
    func canHandle(_ url: URL) -> Bool
    func parse(sourceText: String, sourceURL: URL, requestID: String?) async throws -> MediaResult
}
