import Foundation

public protocol PhotoLibrarySaving: Sendable {
    func authorizationState() async -> PhotoAuthorizationState
    func requestAddOnlyAuthorization() async -> PhotoAuthorizationState
    func saveImage(_ image: DownloadedImage, index: Int, creationDate: Date) async throws
    func saveVideo(_ video: DownloadedVideo) async throws
    func saveLivePhoto(_ request: LivePhotoSaveRequest) async throws
}

public extension PhotoLibrarySaving {
    func saveLivePhoto(_ request: LivePhotoSaveRequest) async throws {
        throw LivePhotoError.photoLibrarySaveFailed
    }
    func saveImages(
        _ images: [DownloadedImage],
        batchCreationDate: Date = Date()
    ) async -> PhotoSaveBatchResult {
        var failures: [PhotoSaveFailure] = []
        var successCount = 0
        for (index, image) in images.enumerated() {
            do {
                try await saveImage(image, index: index, creationDate: batchCreationDate)
                successCount += 1
            } catch {
                failures.append(PhotoSaveFailure(
                    index: index,
                    identifier: image.candidate.id,
                    message: error.localizedDescription
                ))
            }
        }
        return PhotoSaveBatchResult(
            total: images.count,
            successCount: successCount,
            failureCount: failures.count,
            failureItems: failures
        )
    }
}
