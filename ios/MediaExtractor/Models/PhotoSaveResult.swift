import Foundation

public enum PhotoAuthorizationState: String, Codable, Sendable {
    case notDetermined
    case denied
    case restricted
    case authorized
    case limited
}

public struct PhotoSaveFailure: Codable, Equatable, Sendable {
    public var index: Int
    public var identifier: String
    public var message: String

    public init(index: Int, identifier: String, message: String) {
        self.index = index
        self.identifier = identifier
        self.message = message
    }
}

public struct PhotoSaveBatchResult: Codable, Equatable, Sendable {
    public var total: Int
    public var successCount: Int
    public var failureCount: Int
    public var failureItems: [PhotoSaveFailure]

    public init(total: Int, successCount: Int, failureCount: Int, failureItems: [PhotoSaveFailure]) {
        self.total = total
        self.successCount = successCount
        self.failureCount = failureCount
        self.failureItems = failureItems
    }
}
