import Foundation

public enum LivePhotoError: String, Error, Sendable {
    case missingStillImage, missingMotionVideo, imageMetadataWriteFailed
    case videoMetadataWriteFailed, unsupportedVideoTrack, assetWriterFailed
    case pairedPhotoValidationFailed, photoLibrarySaveFailed
}

public struct LivePhotoPair: Sendable {
    public var photoURL: URL
    public var pairedVideoURL: URL
    public var assetIdentifier: String
    public var temporaryDirectory: URL
}

public protocol LivePhotoAssembling: Sendable {
    func assemble(stillImageURL: URL, motionVideoURL: URL) async throws -> LivePhotoPair
}

public enum LivePhotoSaveOutcome: Sendable, Equatable {
    case stillSaved
    case liveSaved
    case liveSaveFailedButStillSaved
}

/// One transaction with both resources; the PhotoKit adapter consumes this exact plan.
public struct LivePhotoSaveRequest: Sendable {
    public enum ResourceKind: Sendable, Equatable { case photo, pairedVideo }
    public struct Resource: Sendable {
        public var kind: ResourceKind
        public var fileURL: URL
    }
    public var creationDate: Date
    public var resources: [Resource]
    public init(pair: LivePhotoPair, creationDate: Date) {
        self.creationDate = creationDate
        self.resources = [
            Resource(kind: .photo, fileURL: pair.photoURL),
            Resource(kind: .pairedVideo, fileURL: pair.pairedVideoURL),
        ]
    }
}

public enum LivePhotoSaveFallback {
    /// Cancellation must not create an unexpected static asset after the user stops saving.
    public static func save(
        hasMotion: Bool,
        live: () async throws -> Void,
        still: () async throws -> Void
    ) async throws -> LivePhotoSaveOutcome {
        try Task.checkCancellation()
        if hasMotion {
            do {
                try await live()
                return .liveSaved
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                if (error as? URLError)?.code == .cancelled || (error as? MediaError) == .permissionDenied { throw error }
                if (error as? MediaError) == .cancelled || (error as? NetworkError) == .cancelled { throw error }
                try await still()
                return .liveSaveFailedButStillSaved
            }
        }
        try await still()
        return .stillSaved
    }
}

enum LivePhotoWorkspace {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("MediaExtractorLivePhoto", isDirectory: true)
    static func create() throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
    static func cleanup(_ directory: URL) {
        // Delete only a single owned operation directory, never caller-provided input locations.
        guard directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
              UUID(uuidString: directory.lastPathComponent) != nil else { return }
        try? FileManager.default.removeItem(at: directory)
    }
    static func cleanupStale() {
        let keys: [URLResourceKey] = [.creationDateKey, .isSymbolicLinkKey]
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
        for directory in children {
            guard let values = try? directory.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true,
                  let date = values.creationDate, date < Date().addingTimeInterval(-86400) else { continue }
            cleanup(directory)
        }
    }
}
