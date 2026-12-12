import Foundation

public actor LivePhotoAssembler: LivePhotoAssembling {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    public init() {}

    public func assemble(stillImageURL: URL, motionVideoURL: URL) async throws -> LivePhotoPair {
        if busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: stillImageURL.path) else { throw LivePhotoError.missingStillImage }
        guard FileManager.default.fileExists(atPath: motionVideoURL.path) else { throw LivePhotoError.missingMotionVideo }
        // A file signature or an audio track is not proof of playable image motion.
        // Silent videos pass; audio-only, corrupt and zero-duration files do not.
        let writer = LivePhotoVideoMetadataWriter()
        let source = try await writer.prepare(motionVideoURL)
        try Task.checkCancellation()
        let directory = try LivePhotoWorkspace.create()
        do {
            let identifier = UUID().uuidString
            let photo = try LivePhotoImageMetadataWriter().write(source: stillImageURL, identifier: identifier, directory: directory)
            let video = try await writer.write(source, identifier: identifier, directory: directory)
            return LivePhotoPair(photoURL: photo, pairedVideoURL: video, assetIdentifier: identifier, temporaryDirectory: directory)
        } catch {
            LivePhotoWorkspace.cleanup(directory)
            throw error
        }
    }
}
