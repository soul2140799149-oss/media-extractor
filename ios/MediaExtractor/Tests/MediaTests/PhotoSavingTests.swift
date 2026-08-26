import Foundation
import Testing
@testable import MediaExtractorKit

private actor MockPhotoSaver: PhotoLibrarySaving {
    let failingIndex: Int
    init(failingIndex: Int) { self.failingIndex = failingIndex }
    func authorizationState() async -> PhotoAuthorizationState { .authorized }
    func requestAddOnlyAuthorization() async -> PhotoAuthorizationState { .authorized }
    func saveImage(_ image: DownloadedImage, index: Int) async throws {
        if index == failingIndex { throw MediaError.photoSaveFailed("fixture failure") }
    }
    func saveVideo(_ video: DownloadedVideo) async throws {}
}

@Test func batchPhotoSaveContinuesAfterSingleFailure() async {
    let images = (0..<3).map { index in
        let candidate = ImageCandidate(id: "image-\(index)", url: URL(string: "https://p3.douyinpic.com/\(index)")!, sourceField: "fixture")
        return DownloadedImage(data: Data([1]), contentType: "image/jpeg", sourceURL: candidate.url, candidate: candidate)
    }
    let result = await MockPhotoSaver(failingIndex: 1).saveImages(images)
    #expect(result.total == 3)
    #expect(result.successCount == 2)
    #expect(result.failureCount == 1)
    #expect(result.failureItems[0].index == 1)
}
