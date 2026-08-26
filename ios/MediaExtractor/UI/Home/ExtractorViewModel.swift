import AVFoundation
import AVKit
import Combine
import Foundation
import UIKit

@MainActor
final class ExtractorViewModel: ObservableObject {
    @Published var sourceText = ""
    @Published private(set) var detectedPlatform: Platform?
    @Published private(set) var result: MediaResult?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var previewImage: UIImage?
    @Published private(set) var selectedImageIndex = 0
    @Published private(set) var selectedVideoVariantIndex = 0
    @Published private(set) var player: AVPlayer?
    @Published private(set) var downloadProgress: DownloadProgress?
    @Published var showsWebFallback = false

    let environment: AppEnvironment
    private let urlExtractor = URLExtractor()
    private let router = PlatformRouter()
    private let imageProcessor = ImageProcessor()
    private var selectedDownloadedImage: DownloadedImage?
    private var activeOperation: Task<Void, Never>?
    private(set) var fallbackURL: URL?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    deinit {
        activeOperation?.cancel()
    }

    func paste() {
        sourceText = UIPasteboard.general.string ?? ""
        detectPlatform()
    }

    func detectPlatform() {
        guard let url = try? urlExtractor.extractFirstURL(from: sourceText) else {
            detectedPlatform = nil
            return
        }
        fallbackURL = url
        detectedPlatform = try? router.identify(url)
    }

    func startExtraction() {
        activeOperation?.cancel()
        activeOperation = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performExtraction()
        }
    }

    func cancelActiveOperation() {
        activeOperation?.cancel()
        activeOperation = nil
        isLoading = false
        statusMessage = "任务已取消"
    }

    private func performExtraction() async {
        isLoading = true
        errorMessage = nil
        statusMessage = "正在识别和解析链接"
        previewImage = nil
        selectedDownloadedImage = nil
        player = nil
        do {
            let url = try urlExtractor.extractFirstURL(from: sourceText)
            fallbackURL = url
            detectedPlatform = try router.identify(url)
            let parsed = try await environment.extractor.extract(from: sourceText)
            try Task.checkCancellation()
            result = parsed
            selectedImageIndex = 0
            selectedVideoVariantIndex = 0
            statusMessage = "解析完成"
            preparePlayer()
        } catch {
            if Task.isCancelled { statusMessage = "任务已取消" }
            else {
                errorMessage = error.localizedDescription
                statusMessage = "直接解析失败，可在需要时使用浏览器回退"
            }
        }
        isLoading = false
        activeOperation = nil
    }

    func applyWebSnapshot(_ snapshot: WebPageSnapshot) {
        guard let platform = detectedPlatform else { return }
        do {
            result = try environment.parseWebSnapshot(snapshot, platform: platform)
            selectedImageIndex = 0
            selectedVideoVariantIndex = 0
            errorMessage = nil
            statusMessage = "WebView fallback 解析完成"
            showsWebFallback = false
            preparePlayer()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectImage(_ index: Int) {
        guard let count = result?.images.count, count > 0 else { return }
        selectedImageIndex = min(max(0, index), count - 1)
        previewImage = nil
        selectedDownloadedImage = nil
    }

    func loadSelectedPreview() async {
        guard let result, result.images.indices.contains(selectedImageIndex) else { return }
        let asset = result.images[selectedImageIndex]
        do {
            let resolution = try await environment.imageDownloader.download(
                candidates: asset.candidates,
                platform: result.platform
            )
            try Task.checkCancellation()
            selectedDownloadedImage = resolution.value
            if let cgImage = imageProcessor.downsample(data: resolution.value.data, maximumPixelSize: 1600) {
                previewImage = UIImage(cgImage: cgImage)
            }
            updateDebugCandidate(
                resolution.candidate.sourceField,
                failures: resolution.failures
            )
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    func saveCurrentImage() {
        activeOperation?.cancel()
        activeOperation = Task { [weak self] in
            guard let self, let result, result.images.indices.contains(selectedImageIndex) else { return }
            isLoading = true
            statusMessage = "正在保存当前图片"
            do {
                let downloaded: DownloadedImage
                if let selectedDownloadedImage {
                    downloaded = selectedDownloadedImage
                } else {
                    downloaded = try await environment.imageDownloader.download(
                        candidates: result.images[selectedImageIndex].candidates,
                        platform: result.platform
                    ).value
                }
                try await environment.photoSaver.saveImage(downloaded, index: selectedImageIndex)
                statusMessage = "图片已由 PhotoKit 确认保存"
            } catch {
                errorMessage = error.localizedDescription
                statusMessage = "图片保存失败"
            }
            isLoading = false
            activeOperation = nil
        }
    }

    func saveAllImages() {
        activeOperation?.cancel()
        activeOperation = Task { [weak self] in
            guard let self, let result else { return }
            isLoading = true
            var failures: [PhotoSaveFailure] = []
            var successes = 0
            for (index, asset) in result.images.enumerated() {
                if Task.isCancelled { break }
                statusMessage = "正在保存第 \(index + 1) / \(result.images.count) 张"
                do {
                    let downloaded = try await environment.imageDownloader.download(
                        candidates: asset.candidates,
                        platform: result.platform
                    ).value
                    try await environment.photoSaver.saveImage(downloaded, index: index)
                    successes += 1
                } catch {
                    failures.append(.init(index: index, identifier: asset.id, message: error.localizedDescription))
                }
            }
            let summary = PhotoSaveBatchResult(
                total: result.images.count,
                successCount: successes,
                failureCount: failures.count,
                failureItems: failures
            )
            statusMessage = "批量保存完成：成功 \(summary.successCount)，失败 \(summary.failureCount)"
            isLoading = false
            activeOperation = nil
        }
    }

    func selectVideoVariant(_ index: Int) {
        guard let variants = result?.videos.first?.variants, variants.indices.contains(index) else { return }
        selectedVideoVariantIndex = index
        preparePlayer()
    }

    func preparePlayer() {
        guard let variants = result?.videos.first?.variants, variants.indices.contains(selectedVideoVariantIndex) else {
            player = nil
            return
        }
        let variant = variants[selectedVideoVariantIndex]
        let asset = AVURLAsset(
            url: variant.url,
            options: ["AVURLAssetHTTPHeaderFieldsKey": variant.headers]
        )
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    }

    func saveVideo() {
        activeOperation?.cancel()
        activeOperation = Task { [weak self] in
            guard let self, let result, let video = result.videos.first else { return }
            isLoading = true
            statusMessage = "正在下载视频"
            downloadProgress = nil
            do {
                let candidates = video.downloadVariants.isEmpty ? video.variants : video.downloadVariants
                let resolution = try await environment.videoDownloader.download(
                    variants: candidates,
                    platform: result.platform,
                    progress: { [weak self] progress in
                        Task { @MainActor in self?.downloadProgress = progress }
                    }
                )
                defer { try? FileManager.default.removeItem(at: resolution.value.fileURL) }
                try await environment.photoSaver.saveVideo(resolution.value)
                updateDebugCandidate(resolution.candidate.sourceField, failures: resolution.failures)
                statusMessage = "视频已由 PhotoKit 确认保存"
            } catch {
                errorMessage = error.localizedDescription
                statusMessage = "视频保存失败"
            }
            isLoading = false
            activeOperation = nil
        }
    }

    private func updateDebugCandidate(_ candidate: String, failures: [CandidateFailure]) {
        guard var current = result else { return }
        current.debug.currentCandidate = candidate
        current.debug.fallbackReason = failures.last?.reason
        result = current
    }
}
