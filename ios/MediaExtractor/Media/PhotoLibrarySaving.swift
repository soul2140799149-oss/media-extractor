import Foundation

public protocol PhotoLibrarySaving: Sendable {
    func authorizationState() async -> PhotoAuthorizationState
    func requestAddOnlyAuthorization() async -> PhotoAuthorizationState
    func saveImage(_ image: DownloadedImage, index: Int) async throws
    func saveVideo(_ video: DownloadedVideo) async throws
    func saveLivePhoto(_ resources: PairedLivePhotoResources) async throws -> String?
}

public extension PhotoLibrarySaving {
    func saveLivePhoto(_ resources: PairedLivePhotoResources) async throws -> String? {
        throw MediaError.livePhotoAssemblyFailed("当前照片保存实现不支持配对资源。")
    }

    func saveImages(_ images: [DownloadedImage]) async -> PhotoSaveBatchResult {
        var failures: [PhotoSaveFailure] = []
        var successCount = 0
        for (index, image) in images.enumerated() {
            do {
                try await saveImage(image, index: index)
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
