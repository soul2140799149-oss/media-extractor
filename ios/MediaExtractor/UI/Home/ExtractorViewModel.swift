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
    @Published private(set) var phaseText = "等待输入"
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var previewImage: UIImage?
    @Published private(set) var previewLoadingIndex: Int?
    @Published private(set) var previewSuccessCount = 0
    @Published private(set) var previewFailureCount = 0
    @Published private(set) var previewErrorMessage: String?
    @Published private(set) var selectedImageIndex = 0
    @Published private(set) var selectedVideoVariantIndex = 0
    @Published private(set) var selectedVideoAssetIndex = 0
    @Published private(set) var player: AVPlayer?
    @Published private(set) var downloadProgress: DownloadProgress?
    @Published private(set) var toastMessage: String?
    @Published var showsWebFallback = false

    let environment: AppEnvironment
    private let urlExtractor = URLExtractor()
    private let router = PlatformRouter()
    private let imageProcessor = ImageProcessor()
    private let imageResolutionCache = ImageResolutionCache()
    private var selectedDownloadedImage: DownloadedImage?
    private var activeOperation: Task<Void, Never>?
    private var elapsedTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var extractionStartedAt: Date?
    private var operationGeneration = UUID()
    private var clipboardIngestor = ClipboardIngestor()
    private var pendingClipboardItem: ClipboardExtractionItem?
    private var successfulPreviewIndices: Set<Int> = []
    private var failedPreviewIndices: Set<Int> = []
    private var automaticWebSession: WebViewSession?
    private var automaticXEmbedResolver: XOfficialEmbedResolver?
    private var usesPreviewFixture = false
    private(set) var fallbackURL: URL?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    deinit {
        activeOperation?.cancel()
        elapsedTask?.cancel()
        toastTask?.cancel()
    }

    var platformStatusText: String {
        result?.platform.displayName ?? detectedPlatform?.displayName ?? "等待链接"
    }

    var elapsedStatusText: String {
        String(format: "%.1f 秒", elapsedSeconds)
    }

    var mediaStatusText: String {
        guard let result else {
            return isLoading ? "正在识别" : "尚未解析"
        }
        let imageCount = result.images.count
        let videoCount = result.videos.count
        if imageCount > 0, videoCount > 0 { return "图片 \(imageCount) · 视频 \(videoCount)" }
        if imageCount > 0 { return "图片 \(imageCount) 张" }
        if videoCount > 0 { return "视频 \(videoCount) 个" }
        return "未发现媒体"
    }

    var previewStatusText: String {
        if let index = previewLoadingIndex, let count = result?.images.count {
            return "正在载入低清预览 \(index + 1) / \(count)"
        }
        if previewSuccessCount + previewFailureCount > 0 {
            return "低清预览已准备：成功 \(previewSuccessCount) 张，失败 \(previewFailureCount) 张"
        }
        return "低清预览将在显示时载入"
    }

    func paste() {
        sourceText = UIPasteboard.general.string ?? ""
        detectPlatform()
    }

    func checkClipboard(autoEnabled: Bool, isEditorFocused: Bool = false) {
        let outcome = clipboardIngestor.inspect(
            SystemPasteboardProvider(),
            autoReadEnabled: autoEnabled,
            isBusy: isLoading,
            currentText: sourceText,
            isEditorFocused: isEditorFocused
        )
        switch outcome {
        case let .autoExtract(item):
            clipboardIngestor.markAutoAttempt(item)
            sourceText = item.sourceText
            detectPlatform()
            showToast("已从剪贴板识别链接并开始提取")
            startExtraction()
        case let .queued(item):
            pendingClipboardItem = item
            showToast("已记录新的剪贴板链接，将在当前任务结束后提取")
        default:
            break
        }
    }

    func applyExplicitPaste(_ text: String) {
        sourceText = text
        detectPlatform()
        startExtraction()
    }

    func clearSource() {
        resetToInitialState()
    }

    func closeCurrentContent() {
        resetToInitialState()
        showToast("已回到初始状态")
    }

    func detectPlatform() {
        guard let url = try? urlExtractor.extractFirstURL(from: sourceText) else {
            detectedPlatform = nil
            fallbackURL = nil
            return
        }
        fallbackURL = url
        detectedPlatform = try? router.identify(url)
    }

    func startExtraction() {
        activeOperation?.cancel()
        let generation = UUID()
        operationGeneration = generation
        activeOperation = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performExtraction(generation: generation)
        }
    }

    func cancelActiveOperation() {
        activeOperation?.cancel()
        activeOperation = nil
        operationGeneration = UUID()
        stopElapsedTimer()
        isLoading = false
        phaseText = "已取消"
        statusMessage = "任务已取消"
        showToast("任务已取消")
        startPendingClipboardIfNeeded()
    }

    private func performExtraction(generation: UUID) async {
        startElapsedTimer()
        isLoading = true
        errorMessage = nil
        result = nil
        resetPreviewState()
        phaseText = "正在识别"
        statusMessage = "正在识别分享链接"
        player?.pause()
        player = nil
        do {
            let url = try urlExtractor.extractFirstURL(from: sourceText)
            fallbackURL = url
            detectedPlatform = try router.identify(url)
            phaseText = "正在解析"
            statusMessage = "正在解析 \(detectedPlatform?.displayName ?? "媒体") 页面"
            let parsed = try await environment.extractor.extract(
                from: sourceText,
                requestID: generation.uuidString
            )
            try Task.checkCancellation()
            guard generation == operationGeneration else { return }
            await imageResolutionCache.removeAll()
            result = parsed
            selectedImageIndex = 0
            selectedVideoVariantIndex = 0
            selectedVideoAssetIndex = 0
            phaseText = "解析完成"
            statusMessage = "解析完成"
            preparePlayer()
        } catch {
            guard generation == operationGeneration else { return }
            if Task.isCancelled {
                phaseText = "已取消"
                statusMessage = "任务已取消"
            } else if detectedPlatform == .twitter,
                      let fallbackURL,
                      requiresAutomaticWebFallback(error) {
                phaseText = "官方网页备用解析"
                statusMessage = "直接解析未取得视频，正在尝试 X 官方嵌入页"
                do {
                    let resolver = XOfficialEmbedResolver()
                    automaticXEmbedResolver = resolver
                    let observation = try await resolver.resolve(tweetURL: fallbackURL)
                    try Task.checkCancellation()
                    guard generation == operationGeneration else { return }
                    var parsed = try environment.xVideoProvider.parseEmbedObservation(observation)
                    parsed.metadata["xAutomaticWebKit"] = "true"
                    await imageResolutionCache.removeAll()
                    result = parsed
                    selectedImageIndex = 0
                    selectedVideoVariantIndex = 0
                    selectedVideoAssetIndex = 0
                    errorMessage = nil
                    phaseText = "解析完成"
                    statusMessage = "自动 WebKit fallback 解析完成"
                    preparePlayer()
                } catch is CancellationError {
                    phaseText = "已取消"
                    statusMessage = "任务已取消"
                } catch {
                    do {
                        phaseText = "最后备用解析"
                        statusMessage = "官方嵌入页未取得视频，正在尝试最后一种公开备用方式"
                        let parsed = try await environment.xVideoProvider.parseSyndicationFallback(
                            sourceURL: fallbackURL,
                            requestID: generation.uuidString
                        )
                        try Task.checkCancellation()
                        guard generation == operationGeneration else { return }
                        result = parsed
                        selectedImageIndex = 0
                        selectedVideoVariantIndex = 0
                        selectedVideoAssetIndex = 0
                        errorMessage = nil
                        phaseText = "解析完成"
                        statusMessage = "备用解析完成"
                        preparePlayer()
                    } catch is CancellationError {
                        phaseText = "已取消"
                        statusMessage = "任务已取消"
                    } catch {
                        guard generation == operationGeneration else { return }
                        errorMessage = "暂时无法解析这条 X 视频，已尝试全部公开方式。"
                        phaseText = "解析失败"
                        statusMessage = "自动备用方式已失败；可手动打开网页作最终恢复"
                    }
                }
                automaticXEmbedResolver = nil
                automaticWebSession = nil
            } else {
                errorMessage = "解析失败：" + userFacingMessage(for: error)
                phaseText = "解析失败"
                statusMessage = "直接解析失败，可使用浏览器回退"
            }
        }
        guard generation == operationGeneration else { return }
        stopElapsedTimer()
        isLoading = false
        activeOperation = nil
        startPendingClipboardIfNeeded()
    }

    func applyWebSnapshot(_ snapshot: WebPageSnapshot) {
        guard let platform = detectedPlatform else { return }
        operationGeneration = UUID()
        Task { await imageResolutionCache.removeAll() }
        do {
            result = try environment.parseWebSnapshot(snapshot, platform: platform)
            selectedImageIndex = 0
            selectedVideoVariantIndex = 0
            selectedVideoAssetIndex = 0
            resetPreviewState()
            errorMessage = nil
            phaseText = "浏览器解析完成"
            statusMessage = "WebKit fallback 解析完成"
            showsWebFallback = false
            preparePlayer()
            showToast("浏览器页面解析完成")
        } catch {
            errorMessage = "浏览器解析失败：" + userFacingMessage(for: error)
            phaseText = "浏览器解析失败"
        }
    }

    func selectImage(_ index: Int) {
        guard let count = result?.images.count, count > 0 else { return }
        selectedImageIndex = min(max(0, index), count - 1)
        previewImage = nil
        previewErrorMessage = nil
        selectedDownloadedImage = nil
    }

    func loadSelectedPreview() async {
        if usesPreviewFixture { return }
        guard let result, result.images.indices.contains(selectedImageIndex) else { return }
        let generation = operationGeneration
        let index = selectedImageIndex
        let asset = result.images[index]
        setImageResolutionState(.resolving, at: index)
        previewLoadingIndex = index
        defer {
            if previewLoadingIndex == index { previewLoadingIndex = nil }
        }
        previewErrorMessage = nil
        phaseText = "正在载入低清预览 \(index + 1) / \(result.images.count)"
        statusMessage = phaseText
        do {
            let resolution: CandidateResolution<DownloadedImage, ImageCandidate>
            if let cached = await imageResolutionCache.value(for: asset) {
                resolution = CandidateResolution(
                    value: cached,
                    candidate: cached.candidate,
                    candidateIndex: asset.candidates.firstIndex(where: { $0.url == cached.candidate.url }) ?? 0
                )
            } else {
                resolution = try await environment.imageDownloader.download(
                    candidates: asset.candidates,
                    platform: result.platform,
                    requestID: result.debug.requestID
                )
                if result.platform != .xiaohongshu
                    || !ImageCandidatePolicy.saveable([resolution.value.candidate], platform: result.platform).isEmpty {
                    await imageResolutionCache.insert(resolution.value, for: asset)
                }
            }
            try Task.checkCancellation()
            guard generation == operationGeneration, index == selectedImageIndex else { return }
            selectedDownloadedImage = resolution.value
            if let cgImage = imageProcessor.downsample(data: resolution.value.data, maximumPixelSize: 1600) {
                previewImage = UIImage(cgImage: cgImage)
            }
            successfulPreviewIndices.insert(index)
            failedPreviewIndices.remove(index)
            let isResolvedOriginal = !ImageCandidatePolicy.saveable(
                [resolution.value.candidate], platform: result.platform
            ).isEmpty
            setImageResolutionState(isResolvedOriginal ? .resolvedOriginal : .previewOnly, at: index)
            updateDebugImageCandidate(
                resolution.candidate,
                asset: asset,
                purpose: "preview",
                failures: resolution.failures,
                attempts: resolution.attempts,
                metadataRefreshed: resolution.metadataRefreshed
            )
        } catch {
            if !Task.isCancelled, generation == operationGeneration, index == selectedImageIndex {
                failedPreviewIndices.insert(index)
                successfulPreviewIndices.remove(index)
                previewErrorMessage = "预览载入失败：" + userFacingMessage(for: error)
                setImageResolutionState(.failed, at: index)
            }
        }
        previewSuccessCount = successfulPreviewIndices.count
        previewFailureCount = failedPreviewIndices.count
        if previewLoadingIndex == index { previewLoadingIndex = nil }
        if !isLoading {
            phaseText = previewErrorMessage == nil ? "解析完成" : "预览载入失败"
            statusMessage = previewStatusText
        }
    }

    func copyCurrentImageURL() {
        guard let result, result.images.indices.contains(selectedImageIndex) else { return }
        let fallback = result.images[selectedImageIndex].candidates.first?.url
        guard let url = selectedDownloadedImage?.sourceURL ?? fallback else {
            showToast("当前图片没有可复制的链接")
            return
        }
        UIPasteboard.general.string = url.absoluteString
        showToast("图片链接已复制")
    }

    func saveCurrentImage() {
        activeOperation?.cancel()
        let generation = UUID()
        operationGeneration = generation
        activeOperation = Task { @MainActor [weak self] in
            guard let self, let result, result.images.indices.contains(selectedImageIndex) else { return }
            isLoading = true
            errorMessage = nil
            phaseText = "正在保存图片"
            statusMessage = "正在保存第 \(selectedImageIndex + 1) 张图片"
            setImageResolutionState(.resolving, at: selectedImageIndex)
            do {
                let downloaded: DownloadedImage
                let asset = result.images[selectedImageIndex]
                if let selectedDownloadedImage,
                   !ImageCandidatePolicy.saveable([selectedDownloadedImage.candidate], platform: result.platform).isEmpty {
                    downloaded = selectedDownloadedImage
                } else if let cached = await imageResolutionCache.value(for: asset),
                          !ImageCandidatePolicy.saveable([cached.candidate], platform: result.platform).isEmpty {
                    downloaded = cached
                } else {
                    let resolution = try await environment.imageDownloader.download(
                        candidates: asset.candidates,
                        platform: result.platform,
                        purpose: .save,
                        requestID: result.debug.requestID
                    )
                    downloaded = resolution.value
                    await imageResolutionCache.insert(downloaded, for: asset)
                }
                try await environment.photoSaver.saveImage(downloaded, index: selectedImageIndex)
                guard generation == operationGeneration else { return }
                updateDebugImageCandidate(downloaded.candidate, asset: asset, purpose: "save", failures: [])
                setImageResolutionState(.resolvedOriginal, at: selectedImageIndex)
                phaseText = "保存完成"
                statusMessage = "图片已由 PhotoKit 确认保存"
                showToast("图片 \(selectedImageIndex + 1) 已保存")
            } catch {
                guard generation == operationGeneration else { return }
                errorMessage = "图片保存失败：" + userFacingMessage(for: error)
                setImageResolutionState(.failed, at: selectedImageIndex)
                phaseText = "保存失败"
                statusMessage = "图片保存失败"
            }
            if generation == operationGeneration {
                isLoading = false
                activeOperation = nil
            }
        }
    }

    func saveAllImages() {
        activeOperation?.cancel()
        let generation = UUID()
        operationGeneration = generation
        activeOperation = Task { @MainActor [weak self] in
            guard let self, let result else { return }
            isLoading = true
            errorMessage = nil
            phaseText = "正在批量保存"
            var failures: [PhotoSaveFailure] = []
            var successes = 0
            for (index, asset) in result.images.enumerated() {
                if Task.isCancelled { break }
                statusMessage = "正在保存第 \(index + 1) / \(result.images.count) 张"
                setImageResolutionState(.resolving, at: index)
                do {
                    let downloaded: DownloadedImage
                    if let cached = await imageResolutionCache.value(for: asset),
                       !ImageCandidatePolicy.saveable([cached.candidate], platform: result.platform).isEmpty {
                        downloaded = cached
                    } else {
                        let resolution = try await environment.imageDownloader.download(
                            candidates: asset.candidates,
                            platform: result.platform,
                            purpose: .save,
                            requestID: result.debug.requestID
                        )
                        downloaded = resolution.value
                        await imageResolutionCache.insert(downloaded, for: asset)
                    }
                    try await environment.photoSaver.saveImage(downloaded, index: index)
                    updateDebugImageCandidate(downloaded.candidate, asset: asset, purpose: "save", failures: [])
                    setImageResolutionState(.resolvedOriginal, at: index)
                    successes += 1
                } catch {
                    setImageResolutionState(.failed, at: index)
                    failures.append(.init(index: index, identifier: asset.id, message: userFacingMessage(for: error)))
                }
            }
            guard generation == operationGeneration else { return }
            let summary = PhotoSaveBatchResult(
                total: result.images.count,
                successCount: successes,
                failureCount: failures.count,
                failureItems: failures
            )
            phaseText = summary.failureCount == 0 ? "保存完成" : "部分保存完成"
            statusMessage = "批量保存完成：成功 \(summary.successCount)，失败 \(summary.failureCount)"
            showToast(statusMessage ?? "批量保存完成")
            isLoading = false
            activeOperation = nil
        }
    }

    func selectVideoVariant(_ index: Int) {
        guard let video = selectedVideoAsset,
              video.variants.indices.contains(index) else { return }
        selectedVideoVariantIndex = index
        preparePlayer()
    }

    func selectVideoAsset(_ index: Int) {
        guard let videos = result?.videos, videos.indices.contains(index) else { return }
        player?.pause()
        selectedVideoAssetIndex = index
        selectedVideoVariantIndex = 0
        preparePlayer()
    }

    func preparePlayer() {
        guard let variants = selectedVideoAsset?.variants, variants.indices.contains(selectedVideoVariantIndex) else {
            player = nil
            return
        }
        let variant = variants[selectedVideoVariantIndex]
        guard variant.watermarkRisk != .watermarkedKnown else {
            player = nil
            errorMessage = MediaError.noCleanVideo.localizedDescription
            return
        }
        let asset = AVURLAsset(
            url: variant.url,
            options: ["AVURLAssetHTTPHeaderFieldsKey": variant.headers]
        )
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    }

    func copySelectedVideoURL() {
        guard let variants = selectedVideoAsset?.variants,
              variants.indices.contains(selectedVideoVariantIndex)
        else { return }
        UIPasteboard.general.string = variants[selectedVideoVariantIndex].url.absoluteString
        showToast("视频链接已复制")
    }

    func saveVideo() {
        activeOperation?.cancel()
        let generation = UUID()
        operationGeneration = generation
        activeOperation = Task { @MainActor [weak self] in
            guard let self, let result, let video = selectedVideoAsset else { return }
            isLoading = true
            errorMessage = nil
            phaseText = "正在下载视频"
            statusMessage = "正在下载视频"
            downloadProgress = nil
            var mediaResolved = false
            do {
                let baseCandidates = video.downloadVariants.isEmpty ? video.variants : video.downloadVariants
                let selectedPreview = video.variants.indices.contains(selectedVideoVariantIndex)
                    ? video.variants[selectedVideoVariantIndex]
                    : nil
                let candidates = VideoCandidatePolicy.preferredForSave(
                    selectedPreview: selectedPreview,
                    candidates: baseCandidates,
                    platform: result.platform
                )
                let extractor = environment.extractor
                let refreshSource = sourceText
                let refreshRequestID = result.debug.requestID
                let refreshVideoIndex = selectedVideoAssetIndex
                let refresh: (@Sendable () async throws -> [VideoVariant])?
                if result.platform == .douyin || result.platform == .xiaohongshu || result.platform == .twitter {
                    refresh = {
                        let refreshed = try await extractor.extract(
                            from: refreshSource,
                            requestID: refreshRequestID
                        )
                        guard refreshed.videos.indices.contains(refreshVideoIndex) else { return [] }
                        let refreshedVideo = refreshed.videos[refreshVideoIndex]
                        if refreshedVideo.downloadVariants.isEmpty {
                            return refreshedVideo.variants
                        }
                        return refreshedVideo.downloadVariants
                    }
                } else {
                    refresh = nil
                }
                let resolution = try await environment.videoDownloader.download(
                    variants: candidates,
                    platform: result.platform,
                    requestID: result.debug.requestID,
                    refreshMetadata: refresh,
                    progress: { [weak self] progress in
                        Task { @MainActor in
                            guard self?.operationGeneration == generation else { return }
                            self?.downloadProgress = progress
                            self?.statusMessage = "正在下载候选 \(progress.candidateIndex + 1) / \(progress.candidateCount)"
                        }
                    }
                )
                mediaResolved = true
                defer { try? FileManager.default.removeItem(at: resolution.value.fileURL) }
                try await environment.photoSaver.saveVideo(resolution.value)
                guard generation == operationGeneration else { return }
                if let resolvedIndex = video.variants.firstIndex(where: { $0.url == resolution.candidate.url }) {
                    selectedVideoVariantIndex = resolvedIndex
                    preparePlayer()
                }
                updateDebugVideoCandidate(
                    resolution.candidate,
                    failures: resolution.failures,
                    attempts: resolution.attempts,
                    metadataRefreshed: resolution.metadataRefreshed
                )
                phaseText = "保存完成"
                statusMessage = "视频已由 PhotoKit 确认保存"
                showToast("视频已保存")
            } catch {
                guard generation == operationGeneration else { return }
                errorMessage = "视频保存失败：" + userFacingMessage(for: error)
                phaseText = "保存失败"
                if mediaResolved {
                    statusMessage = "视频已下载，但 PhotoKit 保存失败"
                } else {
                    statusMessage = "直接候选与一次元数据刷新均失败；未退回水印源"
                    if var current = self.result {
                        current.debug.fallbackReason = "direct_candidates_exhausted_after_single_metadata_refresh"
                        self.result = current
                    }
                }
            }
            if generation == operationGeneration {
                isLoading = false
                activeOperation = nil
            }
        }
    }

    private func resetToInitialState() {
        activeOperation?.cancel()
        elapsedTask?.cancel()
        toastTask?.cancel()
        player?.pause()
        activeOperation = nil
        operationGeneration = UUID()
        elapsedTask = nil
        toastTask = nil
        extractionStartedAt = nil
        sourceText = ""
        detectedPlatform = nil
        result = nil
        isLoading = false
        errorMessage = nil
        statusMessage = nil
        phaseText = "等待输入"
        elapsedSeconds = 0
        selectedImageIndex = 0
        selectedVideoVariantIndex = 0
        selectedVideoAssetIndex = 0
        player = nil
        automaticWebSession?.webView.stopLoading()
        automaticWebSession = nil
        automaticXEmbedResolver?.webView.stopLoading()
        automaticXEmbedResolver = nil
        downloadProgress = nil
        toastMessage = nil
        fallbackURL = nil
        showsWebFallback = false
        pendingClipboardItem = nil
        resetPreviewState()
        Task { await imageResolutionCache.removeAll() }
    }

    private func resetPreviewState() {
        previewImage = nil
        previewLoadingIndex = nil
        previewSuccessCount = 0
        previewFailureCount = 0
        previewErrorMessage = nil
        selectedDownloadedImage = nil
        successfulPreviewIndices.removeAll()
        failedPreviewIndices.removeAll()
    }

    private func startElapsedTimer() {
        elapsedTask?.cancel()
        extractionStartedAt = Date()
        elapsedSeconds = 0
        elapsedTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let startedAt = self.extractionStartedAt else { return }
                self.elapsedSeconds = Date().timeIntervalSince(startedAt)
                do {
                    try await Task.sleep(nanoseconds: 100_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func stopElapsedTimer() {
        if let extractionStartedAt {
            elapsedSeconds = Date().timeIntervalSince(extractionStartedAt)
        }
        elapsedTask?.cancel()
        elapsedTask = nil
        extractionStartedAt = nil
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 2_200_000_000)
            } catch {
                return
            }
            guard self?.toastMessage == message else { return }
            self?.toastMessage = nil
        }
    }

    private func userFacingMessage(for error: Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "操作未完成，请稍后重试。" : message
    }

    private func requiresAutomaticWebFallback(_ error: Error) -> Bool {
        guard let mediaError = error as? MediaError else { return false }
        if case .webFallbackRequired = mediaError { return true }
        return false
    }

    private func updateDebugCandidate(
        _ candidate: String,
        failures: [CandidateFailure],
        attempts: [AttemptTrace] = [],
        metadataRefreshed: Bool = false
    ) {
        guard var current = result else { return }
        current.debug.currentCandidate = candidate
        current.debug.fallbackReason = failures.last?.reason
        current.debug.attempts.append(contentsOf: attempts)
        if metadataRefreshed { current.debug.fallbackReason = "metadata_refreshed_once" }
        result = current
    }

    private func updateDebugImageCandidate(
        _ candidate: ImageCandidate,
        asset: ImageAsset,
        purpose: String,
        failures: [CandidateFailure],
        attempts: [AttemptTrace] = [],
        metadataRefreshed: Bool = false
    ) {
        updateDebugCandidate(
            candidate.sourceField,
            failures: failures,
            attempts: attempts,
            metadataRefreshed: metadataRefreshed
        )
        guard var current = result, current.platform == .xiaohongshu else { return }
        let prefix = "xhsImage\(asset.index)"
        current.metadata["\(prefix)IdentityClass"] = asset.resourceIdentityClass.rawValue
        current.metadata["\(prefix)\(purpose.capitalized)SelectedHost"] = PlatformRouter.normalizedHost(candidate.url)
        current.metadata["\(prefix)\(purpose.capitalized)Source"] = candidate.sourceField
        if purpose == "preview" {
            current.metadata["\(prefix)PreviewIsDisplayFallback"] = String(
                ImageCandidatePolicy.saveable([candidate], platform: .xiaohongshu).isEmpty
            )
        }
        result = current
    }

    private func updateDebugVideoCandidate(
        _ candidate: VideoVariant,
        failures: [CandidateFailure],
        attempts: [AttemptTrace] = [],
        metadataRefreshed: Bool = false
    ) {
        guard var current = result else { return }
        current.debug.currentCandidate = candidate.sourceField
        current.debug.fallbackReason = failures.last?.reason
        current.debug.attempts.append(contentsOf: attempts)
        if current.platform == .douyin {
            current.metadata["douyinSelectedSource"] = candidate.sourceField
            current.metadata["douyinSelectedHost"] = PlatformRouter.normalizedHost(candidate.url)
            current.metadata["douyinWatermarkRisk"] = candidate.watermarkRisk.rawValue
            current.metadata["douyinClassifierReason"] = candidate.classifierReason.joined(separator: ",")
            current.metadata["douyinMetadataRefreshed"] = String(metadataRefreshed)
        }
        if metadataRefreshed { current.debug.fallbackReason = "metadata_refreshed_once" }
        result = current
    }

    private var selectedVideoAsset: VideoAsset? {
        guard let videos = result?.videos, videos.indices.contains(selectedVideoAssetIndex) else { return nil }
        return videos[selectedVideoAssetIndex]
    }

    private func setImageResolutionState(_ state: ImageAssetResolutionState, at index: Int) {
        guard var current = result, current.images.indices.contains(index) else { return }
        current.images[index].resolutionState = state
        result = current
    }

    private func startPendingClipboardIfNeeded() {
        guard !isLoading, let item = pendingClipboardItem else { return }
        pendingClipboardItem = nil
        clipboardIngestor.markAutoAttempt(item)
        sourceText = item.sourceText
        detectPlatform()
        startExtraction()
    }

#if DEBUG
    static func preview(
        result: MediaResult? = nil,
        errorMessage: String? = nil,
        phaseText: String = "解析完成",
        statusMessage: String? = nil
    ) -> ExtractorViewModel {
        let model = ExtractorViewModel(environment: AppEnvironment())
        model.usesPreviewFixture = true
        model.result = result
        model.detectedPlatform = result?.platform ?? .twitter
        model.fallbackURL = URL(string: "https://x.com/example/status/1234567890")
        model.sourceText = model.fallbackURL?.absoluteString ?? ""
        model.errorMessage = errorMessage
        model.phaseText = phaseText
        model.statusMessage = statusMessage
        model.previewImage = UIImage(systemName: "photo.on.rectangle.angled")
        model.previewSuccessCount = result?.images.isEmpty == false ? 1 : 0
        return model
    }
#endif
}

private struct SystemPasteboardProvider: PasteboardProviding {
    var hasStrings: Bool { UIPasteboard.general.hasStrings }
    var changeCount: Int { UIPasteboard.general.changeCount }
    var string: String? { UIPasteboard.general.string }
}
