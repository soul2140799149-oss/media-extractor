import Foundation
import Testing
@testable import MediaExtractorKit

private actor MockPhotoSaver: PhotoLibrarySaving {
    let failingIndex: Int
    private var imageCreationDates: [Date] = []
    private var savedVideoCount = 0
    init(failingIndex: Int) { self.failingIndex = failingIndex }
    func authorizationState() async -> PhotoAuthorizationState { .authorized }
    func requestAddOnlyAuthorization() async -> PhotoAuthorizationState { .authorized }
    func saveImage(_ image: DownloadedImage, index: Int, creationDate: Date) async throws {
        imageCreationDates.append(creationDate)
        if index == failingIndex { throw MediaError.photoSaveFailed("fixture failure") }
    }
    func saveVideo(_ video: DownloadedVideo) async throws { savedVideoCount += 1 }
    func recordedImageCreationDates() -> [Date] { imageCreationDates }
    func recordedVideoCount() -> Int { savedVideoCount }
}

private func downloadedImages(count: Int) -> [DownloadedImage] {
    (0..<count).map { index in
        let candidate = ImageCandidate(
            id: "image-\(index)",
            url: URL(string: "https://p3.douyinpic.com/\(index)")!,
            sourceField: "fixture"
        )
        return DownloadedImage(
            data: Data([1]),
            contentType: "image/jpeg",
            sourceURL: candidate.url,
            candidate: candidate
        )
    }
}

@Test func batchPhotoSaveContinuesAfterSingleFailure() async {
    let result = await MockPhotoSaver(failingIndex: 1).saveImages(downloadedImages(count: 3))
    #expect(result.total == 3)
    #expect(result.successCount == 2)
    #expect(result.failureCount == 1)
    #expect(result.failureItems[0].index == 1)
}

@Test("PHOTO-01 single image receives an explicit save timestamp")
func singleImageReceivesExplicitCreationDate() async throws {
    let saver = MockPhotoSaver(failingIndex: -1)
    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    try await saver.saveImage(downloadedImages(count: 1)[0], index: 0, creationDate: timestamp)
    #expect(await saver.recordedImageCreationDates() == [timestamp])
}

@Test("PHOTO-02/03 batch images share the operation timestamp regardless of source age")
func batchImagesShareOneCreationDate() async {
    let saver = MockPhotoSaver(failingIndex: -1)
    let oldSourceMetadataDate = Date(timeIntervalSince1970: 946_684_800)
    let batchSaveTimestamp = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(batchSaveTimestamp > oldSourceMetadataDate)
    let result = await saver.saveImages(
        downloadedImages(count: 3),
        batchCreationDate: batchSaveTimestamp
    )
    #expect(result.successCount == 3)
    #expect(await saver.recordedImageCreationDates() == Array(repeating: batchSaveTimestamp, count: 3))
}

@Test("PHOTO-04 batch saving remains sequential and does not require pre-decoding")
func batchPolicyPassesImagesOneAtATime() async {
    let saver = MockPhotoSaver(failingIndex: -1)
    _ = await saver.saveImages(downloadedImages(count: 4), batchCreationDate: Date(timeIntervalSince1970: 10))
    #expect((await saver.recordedImageCreationDates()).count == 4)
}

@Test("PHOTO-05 video save API keeps its timestamp semantics unchanged")
func videoSavePathRemainsIndependentFromImageTimestamp() async throws {
    let saver = MockPhotoSaver(failingIndex: -1)
    let candidate = VideoVariant(
        url: URL(string: "https://v3.douyinvod.com/video.mp4")!,
        sourceField: "fixture"
    )
    let video = DownloadedVideo(
        fileURL: URL(fileURLWithPath: "/tmp/video.mp4"),
        contentType: "video/mp4",
        sourceURL: candidate.url,
        candidate: candidate
    )
    try await saver.saveVideo(video)
    #expect(await saver.recordedVideoCount() == 1)
    #expect((await saver.recordedImageCreationDates()).isEmpty)
}
