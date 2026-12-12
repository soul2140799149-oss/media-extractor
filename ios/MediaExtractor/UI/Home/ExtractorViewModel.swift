import AVFoundation
import AVKit
import Combine
import Foundation
import UIKit

@MainActor
private final class ImageWorkBackgroundLease {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private let name: String
    private let onExpiration: @MainActor @Sendable () -> Void
    var isActive: Bool { identifier != .invalid }

    init(name: String, onExpiration: @escaping @MainActor @Sendable () -> Void) {
        self.name = name
        self.onExpiration = onExpiration
        renewIfNeeded()
    }

    func renewIfNeeded() {
        guard !isActive else { return }
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            guard let self, self.isActive else { return }
            self.end()
            self.onExpiration()
        }
    }

    func end() {
        guard isActive else { return }
        let ending = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(ending)
    }
}

@MainActor
final class ExtractorViewModel: ObservableObject {
    @Published var sourceText = ""
    @Published private(set) var detectedPlatform: Platform?
    @Published private(set) var result: MediaResult?
    @Published private(set) var isLoading = false
    @Published private(set) var isWaitingForInternalRetry = false
    @Published private(set) var automaticExtractionState: AutomaticExtractionState = .idle
    @Published private(set) var isDetectingMotion = false
    @Published private(set) var isLiveMotionEnabled = false
    @Published private(set) var motionDetectionMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var phaseText = "等待输入"
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var previewImage: UIImage?
    @Published private(set) var previewLoadingIndex: Int?
    @Published private(set) var previewSuccessCount = 0
    @Published private(set) var previewFailureCount = 0
    @Published private(set) var previewErrorMessage: String?
    @Published private(set) var previewRequestID = UUID()
    @Published private(set) var failedImageIndices: [Int] = []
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
    private let imageResolutionCache = ImageResolutionCache()
    private struct PreviewEntry {
        let id: String
        let version: String
        let urls: [URL]
        let resolution: CandidateResolution<GalleryThumbnail, ImageCandidate>
    }
    private var previews: [PreviewEntry] = []
    private var failedBatchDate: Date?
    private var activeOperation: Task<Void, Never>?
    private var clipboardReadinessTask: Task<Void, Never>?
    private var elapsedTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var extractionStartedAt: Date?
    private var operationGate = TaskGenerationGate()
    private var clipboardIngestor = ClipboardIngestor()
    private var pendingClipboardItem: ClipboardExtractionItem?
    private var extractionContext: ExtractionRetryContext?
    private var suspendedExtraction: ExtractionRetryContext?
    private var extractionTail: Task<Void, Never>?
    private var motionLookupTask: Task<Void, Never>?
    private var motionLookupTail: Task<Void, Never>?
    private var motionBackgroundLease: ImageWorkBackgroundLease?
    private var imageSaveBackgroundLease: ImageWorkBackgroundLease?
    private var imageSaveForegroundWaiter: (generation: UUID, continuation: CheckedContinuation<Void, Never>)?
    private var motionLookupGate = TaskGenerationGate()
    private var motionLookupInput: String?
    private var displayedResultInput: String?
    private var latestClipboardObservationID: ClipboardObservationID?
    private var attemptSequence: ExtractionAttemptSequence
    private var sceneIsActive = false
    private var scenePhaseName = "unknown"
    private var appActiveSince: Date?
    private var completedInitialClipboardStabilityCheck = false
    private var clipboardUnavailableRetryUsed = false
    private let lifecycleTrace = ExtractionLifecycleTrace()
    private var successfulPreviewIndices: Set<Int> = []
    private var failedPreviewIndices: Set<Int> = []
    private var usesPreviewFixture = false
    private(set) var fallbackURL: URL?
    private(set) var supportedURLCandidate: URL?

    init(environment: AppEnvironment) {
        self.environment = environment
        self.attemptSequence = ExtractionAttemptSequence(
            processLaunchID: environment.diagnosticBuffer.processLaunchID
        )
        lifecycleTrace.record(event: "view_model_init")
        environment.diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
            event: "view_model_init",
            networkSessionIdentity: environment.httpClient.networkSessionIdentity
        ))
    }

    deinit {
        activeOperation?.cancel()
        extractionTail?.cancel()
        motionLookupTask?.cancel()
        clipboardReadinessTask?.cancel()
        elapsedTask?.cancel()
        toastTask?.cancel()
    }

    var platformStatusText: String {
        result?.platform.displayName ?? detectedPlatform?.displayName ?? "等待链接"
    }
    var canInterruptExtraction: Bool { extractionContext != nil }
    var isSaving: Bool { isLoading && extractionContext == nil }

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

    func noteLifecycleEvent(_ event: String) {
        lifecycleTrace.record(
            event: event,
            running: activeOperation != nil || isLoading,
            pending: pendingClipboardItem != nil
        )
        environment.diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
            event: event,
            scenePhase: scenePhaseName,
            appActiveMilliseconds: activeElapsedMilliseconds
        ))
    }

    func updateSceneActivity(
        isActive: Bool,
        phaseName: String,
        autoEnabled: Bool,
        isEditorFocused: Bool = false
    ) {
        sceneIsActive = isActive
        scenePhaseName = phaseName
        if isActive {
            imageSaveBackgroundLease?.renewIfNeeded()
            resumeImageSaveWaiter()
            if appActiveSince == nil { appActiveSince = Date() }
            scheduleClipboardInspection(autoEnabled: autoEnabled, isEditorFocused: isEditorFocused)
        } else {
            appActiveSince = nil
            if motionLookupTask != nil, motionBackgroundLease?.isActive != true {
                pauseMotionLookupUntilForeground()
            }
            clipboardReadinessTask?.cancel()
            clipboardReadinessTask = nil
            if let context = extractionContext {
                suspendedExtraction = context
                activeOperation?.cancel()
                activeOperation = nil
                operationGate.invalidate()
                automaticExtractionState = .paused(context.nextAttempt)
                isLoading = false
                isWaitingForInternalRetry = false
                stopElapsedTimer()
            }
        }
    }

    private func scheduleClipboardInspection(autoEnabled: Bool, isEditorFocused: Bool) {
        guard sceneIsActive else { return }
        guard autoEnabled else {
            clipboardReadinessTask?.cancel()
            clipboardReadinessTask = nil
            pendingClipboardItem = nil
            resumePendingInternalRetryIfNeeded()
            startMotionLookupIfNeeded()
            return
        }
        guard clipboardReadinessTask == nil else { return }
        if clipboardIngestor.lastSeenPasteboardChangeCount == UIPasteboard.general.changeCount {
            resumePendingInternalRetryIfNeeded()
            startPendingClipboardIfNeeded()
            startMotionLookupIfNeeded()
            return
        }
        clipboardReadinessTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await Task.yield()
            guard !Task.isCancelled, sceneIsActive else { return }
            let initial = SystemPasteboardProvider.snapshot()
            var selection = ClipboardStabilitySelection(
                snapshot: initial,
                isStable: initial.hasReadableText,
                usedLatestObservation: false
            )
            if !completedInitialClipboardStabilityCheck {
                do {
                    try await Task.sleep(nanoseconds: 120_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, sceneIsActive else { return }
                selection = ClipboardStabilityPolicy.select(
                    initial: initial,
                    confirmation: SystemPasteboardProvider.snapshot()
                )
                completedInitialClipboardStabilityCheck = true
                environment.diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
                    event: "clipboard_stability_confirmed",
                    clipboardObservationID: "\(selection.snapshot.changeCount)",
                    scenePhase: scenePhaseName,
                    appActiveMilliseconds: activeElapsedMilliseconds,
                    rawInputLength: selection.snapshot.string?.count,
                    rawInputHash: selection.snapshot.string.map(ColdLaunchDiagnosticBuffer.hash),
                    note: selection.isStable ? "stable" : (selection.usedLatestObservation ? "usedLatest" : "initialReadable")
                ))
            }
            clipboardReadinessTask = nil
            inspectClipboard(
                selection.snapshot,
                autoEnabled: autoEnabled,
                isEditorFocused: isEditorFocused
            )
            resumePendingInternalRetryIfNeeded()
            startPendingClipboardIfNeeded()
            startMotionLookupIfNeeded()
        }
    }

    private func inspectClipboard(
        _ pasteboard: ClipboardSnapshot,
        autoEnabled: Bool,
        isEditorFocused: Bool
    ) {
        lifecycleTrace.record(
            event: "clipboard_observation_start",
            observation: pasteboard.changeCount,
            running: activeOperation != nil || isLoading,
            pending: pendingClipboardItem != nil
        )
        let outcome = clipboardIngestor.inspect(
            pasteboard,
            autoReadEnabled: autoEnabled,
            isBusy: activeOperation != nil || isLoading,
            currentText: sourceText,
            isEditorFocused: isEditorFocused
        )
        if outcome != .readUnavailable, outcome != .unchanged {
            lifecycleTrace.record(
                event: "clipboard_read_complete",
                observation: pasteboard.changeCount,
                running: activeOperation != nil || isLoading,
                pending: pendingClipboardItem != nil
            )
        }
        switch outcome {
        case let .autoExtract(item):
            pendingClipboardItem = nil
            latestClipboardObservationID = item.observationID
            clipboardIngestor.markAutoAttempt(item)
            sourceText = item.sourceText
            detectPlatform()
            lifecycleTrace.record(
                event: "supported_url_candidate_found",
                trigger: "clipboard_auto",
                observation: item.observationID.changeCount,
                host: supportedURLCandidate.map(PlatformRouter.normalizedHost),
                running: false,
                pending: false
            )
            lifecycleTrace.record(
                event: "auto_request_scheduled",
                trigger: "clipboard_auto",
                observation: item.observationID.changeCount,
                host: supportedURLCandidate.map(PlatformRouter.normalizedHost),
                running: false,
                pending: false
            )
            showToast("已从剪贴板识别链接并开始提取")
            startExtraction(rawInput: item.sourceText, trigger: .clipboardAuto(item))
        case let .queued(item):
            latestClipboardObservationID = item.observationID
            if extractionContext != nil {
                sourceText = item.sourceText
                pendingClipboardItem = nil
                clipboardIngestor.markAutoAttempt(item)
                startExtraction(rawInput: item.sourceText, trigger: .clipboardAuto(item))
                return
            }
            pendingClipboardItem = item
            lifecycleTrace.record(
                event: "auto_request_pending",
                trigger: "clipboard_auto",
                observation: item.observationID.changeCount,
                host: URL(string: item.supportedURLKey).map(PlatformRouter.normalizedHost),
                running: true,
                pending: true
            )
            showToast("已记录新的剪贴板链接，将在当前任务结束后提取")
        case let .unsupported(observationID):
            latestClipboardObservationID = observationID
            pendingClipboardItem = nil
            if extractionContext != nil {
                activeOperation?.cancel()
                activeOperation = nil
                operationGate.invalidate()
                extractionContext = nil
                suspendedExtraction = nil
                isLoading = false
                isWaitingForInternalRetry = false
                automaticExtractionState = .cancelled
                stopElapsedTimer()
            }
            lifecycleTrace.record(
                event: "clipboard_unsupported",
                observation: observationID.changeCount,
                running: activeOperation != nil || isLoading,
                pending: false
            )
        case .readUnavailable:
            lifecycleTrace.record(event: "clipboard_read_unavailable", observation: pasteboard.changeCount)
            scheduleClipboardUnavailableRecheck(
                autoEnabled: autoEnabled,
                isEditorFocused: isEditorFocused,
                observation: pasteboard.changeCount
            )
        case .unchanged:
            lifecycleTrace.record(event: "clipboard_observation_unchanged", observation: pasteboard.changeCount)
        case .ignored:
            lifecycleTrace.record(event: "clipboard_observation_ignored", observation: pasteboard.changeCount)
        }
    }

    private func scheduleClipboardUnavailableRecheck(
        autoEnabled: Bool,
        isEditorFocused: Bool,
        observation: Int
    ) {
        guard autoEnabled, sceneIsActive, !clipboardUnavailableRetryUsed else { return }
        clipboardUnavailableRetryUsed = true
        environment.diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
            event: "clipboard_readiness_recheck_scheduled",
            clipboardObservationID: "\(observation)",
            scenePhase: scenePhaseName,
            appActiveMilliseconds: activeElapsedMilliseconds,
            note: "backoff_150ms"
        ))
        clipboardReadinessTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            guard let self, self.sceneIsActive else { return }
            self.clipboardReadinessTask = nil
            self.inspectClipboard(
                SystemPasteboardProvider.snapshot(),
                autoEnabled: autoEnabled,
                isEditorFocused: isEditorFocused
            )
            self.resumePendingInternalRetryIfNeeded()
            self.startPendingClipboardIfNeeded()
        }
    }

    func applyExplicitPaste(_ text: String) {
        guard !isSaving else { return }
        lifecycleTrace.record(event: "explicit_paste_received", trigger: "manual")
        sourceText = text
        detectPlatform()
        startExtraction(rawInput: sourceText, trigger: .manual)
    }

    func clearSource() {
        resetToInitialState()
    }

    func closeCurrentContent() {
        resetToInitialState()
        showToast("已回到初始状态")
    }

    func detectPlatform() {
        guard let url = urlExtractor.extractFirstSupportedURL(from: sourceText) else {
            supportedURLCandidate = nil
            detectedPlatform = nil
            fallbackURL = nil
            return
        }
        supportedURLCandidate = url
        fallbackURL = url
        detectedPlatform = try? router.identify(url)
    }

    func startExtraction() {
        startExtraction(rawInput: sourceText, trigger: .manual)
    }

    private func startExtraction(rawInput: String, trigger: ExtractionTrigger, startingAt: Int = 1) {
        guard !isSaving else { return }
        cancelMotionLookup()
        displayedResultInput = nil
        if trigger.isManual {
            pendingClipboardItem = nil
            clipboardReadinessTask?.cancel()
            clipboardReadinessTask = nil
            suspendedExtraction = nil
            isWaitingForInternalRetry = false
        }
        if !trigger.isManual, !sceneIsActive {
            if let item = trigger.clipboardItem { pendingClipboardItem = item }
            environment.diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
                event: "auto_waiting_for_active_scene",
                clipboardObservationID: ColdLaunchDiagnosticBuffer.observationDescription(trigger.clipboardItem?.observationID),
                scenePhase: scenePhaseName
            ))
            return
        }
        let previous = extractionTail
        previous?.cancel()
        activeOperation?.cancel()
        suspendedExtraction = nil
        extractionContext = ExtractionRetryContext(rawInput: rawInput, trigger: trigger, nextAttempt: startingAt)
        let generation = operationGate.begin()
        let attempt = beginAttempt(trigger: trigger, generation: generation)
        let candidate = urlExtractor.extractFirstSupportedURL(from: rawInput)
        lifecycleTrace.record(
            event: "actual_extraction_start",
            trigger: attempt.source.rawValue,
            taskID: generation,
            observation: attempt.clipboardObservationID?.changeCount,
            host: candidate.map(PlatformRouter.normalizedHost),
            running: true,
            pending: pendingClipboardItem != nil
        )
        recordAttemptEvent(
            event: "actual_extraction_start",
            attempt: attempt,
            rawInput: rawInput,
            candidate: candidate,
            note: showsWebFallback ? "webFallbackVisible" : "webFallbackInactive"
        )
        activeOperation = Task { @MainActor [weak self] in
            guard let self else { return }
            await previous?.value
            guard !Task.isCancelled, operationGate.accepts(generation) else { return }
            do {
                try await ContinuousExtractionRetry.run(startingAt: startingAt) { number in
                    guard self.sceneIsActive, self.sourceText == rawInput, self.operationGate.accepts(generation) else { return false }
                    self.extractionContext?.nextAttempt = number
                    self.automaticExtractionState = .extracting(number)
                    self.isWaitingForInternalRetry = false
                    let identity = number == startingAt ? attempt : self.beginAttempt(
                        trigger: trigger.clipboardItem.map { .internalAutoRetry($0) } ?? .manual, generation: generation)
                    return await self.performExtraction(rawInput: rawInput, trigger: trigger, attempt: identity)
                } waiting: { number in
                    self.extractionContext?.nextAttempt = number + 1
                    self.automaticExtractionState = .waitingRetry(number + 1)
                    self.isWaitingForInternalRetry = true
                    self.isLoading = true
                    self.errorMessage = nil
                    self.phaseText = "正在自动重试"
                    self.statusMessage = "暂未获取到内容，正在自动重试（第 \(number + 1) 次）…"
                }
            } catch { /* cancellation is handled by the owning lifecycle/input operation */ }
            guard operationGate.accepts(generation) else { return }
            extractionContext = nil
            isWaitingForInternalRetry = false
            isLoading = false
            activeOperation = nil
            startPendingClipboardIfNeeded()
            startMotionLookupIfNeeded()
        }
        extractionTail = activeOperation
    }

    func cancelActiveOperation() {
        cancelMotionLookup()
        let cancelledGeneration = operationGate.current
        activeOperation?.cancel()
        releaseSaveBackground()
        activeOperation = nil
        operationGate.invalidate()
        extractionContext = nil
        suspendedExtraction = nil
        automaticExtractionState = .cancelled
        isWaitingForInternalRetry = false
        stopElapsedTimer()
        isLoading = false
        phaseText = "已取消"
        statusMessage = "任务已取消"
        lifecycleTrace.record(event: "cancel", taskID: cancelledGeneration, running: false, pending: pendingClipboardItem != nil)
        showToast("任务已取消")
        startPendingClipboardIfNeeded()
    }

    private func performExtraction(
        rawInput: String,
        trigger: ExtractionTrigger,
        attempt: ExtractionAttemptIdentity
    ) async -> Bool {
        let generation = attempt.taskGenerationID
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
            guard let url = urlExtractor.extractFirstSupportedURL(from: rawInput) else {
                throw MediaError.unsupportedURL
            }
            supportedURLCandidate = url
            fallbackURL = url
            detectedPlatform = try router.identify(url)
            phaseText = "正在解析"
            statusMessage = "正在解析 \(detectedPlatform?.displayName ?? "媒体") 页面"
            lifecycleTrace.record(
                event: "provider_start",
                trigger: attempt.source.rawValue,
                taskID: generation,
                observation: trigger.clipboardItem?.observationID.changeCount,
                host: PlatformRouter.normalizedHost(url),
                running: true,
                pending: pendingClipboardItem != nil
            )
            recordAttemptEvent(
                event: "provider_started",
                attempt: attempt,
                rawInput: rawInput,
                candidate: url
            )
            let parsed = try await environment.extractor.extract(
                from: rawInput,
                requestID: generation.uuidString
            )
            try Task.checkCancellation()
            guard operationGate.accepts(generation) else { return false }
            guard !parsed.images.isEmpty || !parsed.videos.isEmpty else { throw MediaError.missingMedia }
            await imageResolutionCache.removeAll()
            guard operationGate.accepts(generation), !Task.isCancelled else { return false }
            result = parsed
            displayedResultInput = rawInput
            environment.recordMotionCandidates(parsed)
            selectedImageIndex = 0
            selectedVideoVariantIndex = 0
            selectedVideoAssetIndex = 0
            phaseText = "解析完成"
            statusMessage = "解析完成"
            if let item = trigger.clipboardItem { clipboardIngestor.markAutoAttemptCompleted(item) }
            lifecycleTrace.record(
                event: "success",
                trigger: attempt.source.rawValue,
                taskID: generation,
                observation: trigger.clipboardItem?.observationID.changeCount,
                host: PlatformRouter.normalizedHost(parsed.resolvedURL),
                running: false,
                pending: pendingClipboardItem != nil
            )
            recordAttemptEvent(
                event: "attempt_success",
                attempt: attempt,
                rawInput: rawInput,
                candidate: parsed.resolvedURL,
                resultMediaCount: parsed.images.count + parsed.videos.count
            )
            preparePlayer()
            automaticExtractionState = .success
        } catch {
            guard operationGate.accepts(generation) else { return false }
            let failureStage = ColdLaunchFailureStage.classify(error)
            recordAttemptEvent(
                event: "attempt_failure",
                attempt: attempt,
                rawInput: rawInput,
                candidate: supportedURLCandidate,
                failureStage: failureStage,
                failureErrorType: TraceSanitizer.safeReason(error)
            )
            if !Task.isCancelled, ContinuousExtractionRetry.isRetryable(error) {
                errorMessage = nil
                return true
            }
            automaticExtractionState = Task.isCancelled ? .cancelled : .terminal
            if !ExtractionTaskOutcomePolicy.shouldPresentFailure(
                isCurrent: true,
                isCancelled: Task.isCancelled || failureStage == .cancellation
            ) {
                phaseText = "已取消"
                statusMessage = "任务已取消"
                lifecycleTrace.record(
                    event: "cancel",
                    trigger: attempt.source.rawValue,
                    taskID: generation,
                    observation: trigger.clipboardItem?.observationID.changeCount,
                    running: false,
                    pending: pendingClipboardItem != nil
                )
            } else {
                errorMessage = "解析失败：" + userFacingMessage(for: error)
                phaseText = "解析失败"
                statusMessage = "直接解析失败，可使用浏览器回退"
                if let item = trigger.clipboardItem { clipboardIngestor.markAutoAttemptCompleted(item) }
                lifecycleTrace.record(
                    event: "failure",
                    trigger: attempt.source.rawValue,
                    taskID: generation,
                    observation: trigger.clipboardItem?.observationID.changeCount,
                    host: supportedURLCandidate.map(PlatformRouter.normalizedHost),
                    reason: TraceSanitizer.safeReason(error),
                    running: false,
                    pending: pendingClipboardItem != nil
                )
            }
        }
        guard operationGate.accepts(generation) else { return false }
        stopElapsedTimer()
        isWaitingForInternalRetry = false
        isLoading = false
        return false
    }

    private func cancelMotionLookup(keepSelection: Bool = false) {
        motionLookupTask?.cancel()
        motionLookupTask = nil
        motionLookupGate.invalidate()
        motionBackgroundLease?.end()
        motionBackgroundLease = nil
        isDetectingMotion = false
        if !keepSelection {
            isLiveMotionEnabled = false
            motionDetectionMessage = nil
            motionLookupInput = nil
        }
    }

    private func pauseMotionLookupUntilForeground() {
        cancelMotionLookup(keepSelection: true)
        motionDetectionMessage = "iOS 已暂停后台检测，回到前台后会继续。"
    }

    func toggleLiveMotionDetection() {
        if isLiveMotionEnabled {
            cancelMotionLookup()
            return
        }
        guard !isLoading, displayedResultInput == sourceText, let result, !result.images.isEmpty else { return }
        isLiveMotionEnabled = true
        motionLookupInput = sourceText
        if MotionRefreshMatching.hasSaveableMotion(result) {
            motionDetectionMessage = nil
        } else {
            startMotionLookupIfNeeded()
        }
    }

    private func startMotionLookupIfNeeded() {
        guard isLiveMotionEnabled, sceneIsActive, displayedResultInput == sourceText, motionLookupInput == sourceText,
              extractionContext == nil, motionLookupTask == nil, let original = result, !original.images.isEmpty,
              !MotionRefreshMatching.hasSaveableMotion(original) else { return }
        let generation = motionLookupGate.begin()
        let input = sourceText
        let previous = motionLookupTail
        isDetectingMotion = true
        motionDetectionMessage = "正在检测实况…"
        let background = ImageWorkBackgroundLease(name: "Detect Live Photo Motion") { [weak self] in
            guard let self, motionLookupGate.accepts(generation), !sceneIsActive else { return }
            pauseMotionLookupUntilForeground()
        }
        motionBackgroundLease = background
        let task = Task { @MainActor [weak self] in
            defer { background.end() }
            guard let self else { return }
            defer {
                if motionLookupGate.accepts(generation) {
                    isDetectingMotion = false
                    motionLookupTask = nil
                    motionBackgroundLease = nil
                }
            }
            // A stop/start or background round must not overlap an older WebKit attempt.
            await previous?.value
            @MainActor func belongsToCurrentGallery() -> Bool {
                !Task.isCancelled && motionLookupGate.accepts(generation) && (sceneIsActive || background.isActive)
                    && isLiveMotionEnabled && sourceText == input
                    && result?.debug.requestID == original.debug.requestID
                    && result?.images.map(\.id) == original.images.map(\.id)
            }
            do {
                try await ContinuousExtractionRetry.run { number in
                    guard belongsToCurrentGallery() else { return false }
                    self.motionDetectionMessage = "正在检测实况（第 \(number) 次）…"
                    do {
                        let matched: MediaResult
                        if original.platform == .douyin {
                            let snapshot = try await self.environment.douyinProvider.motionSnapshot(for: original, userRequested: true)
                            guard belongsToCurrentGallery(), let current = self.result else { return false }
                            if let snapshot {
                                matched = DouyinMotionEnrichment.merge(snapshot, into: current)
                            } else {
                                let refreshed = try await self.environment.extractor.extract(from: input)
                                guard belongsToCurrentGallery(), let latest = self.result else { return false }
                                matched = MotionRefreshMatching.merge(refreshed, into: latest)
                            }
                        } else {
                            let refreshed = try await self.environment.extractor.extract(from: input)
                            guard belongsToCurrentGallery(), let current = self.result else { return false }
                            matched = MotionRefreshMatching.merge(refreshed, into: current)
                        }
                        self.result = matched
                        if MotionRefreshMatching.hasSaveableMotion(matched) {
                            self.motionDetectionMessage = nil
                            self.environment.recordMotionCandidates(matched)
                            return false
                        }
                        let reason = matched.metadata["motion_stopReason"]
                        self.motionDetectionMessage = reason == "ACCESS_RESTRICTED"
                            ? "网页要求验证，尚未取得动轨；会继续重试。" : "尚未取得可配对动轨，继续检测…"
                    } catch {
                        guard belongsToCurrentGallery() else { return false }
                        self.motionDetectionMessage = "本次没有取得动轨，继续检测…"
                        LiveDebugStore.shared.record(workID: LiveDebugStore.workID(original), name: "live_lookup_error",
                            value: ["error": TraceSanitizer.safeReason(error)])
                    }
                    return true
                } waiting: { _ in
                } sleep: { _ in
                    try await Task.sleep(for: .seconds(1))
                }
            } catch { /* cancellation belongs to this gallery and task generation */ }
        }
        motionLookupTask = task
        motionLookupTail = task
    }

    private func resumePendingInternalRetryIfNeeded() {
        guard let pending = suspendedExtraction, sceneIsActive, sourceText == pending.rawInput else { return }
        suspendedExtraction = nil
        startExtraction(rawInput: pending.rawInput, trigger: pending.trigger, startingAt: pending.nextAttempt)
    }

    func sourceInputChanged() {
        if motionLookupInput != sourceText { cancelMotionLookup() }
        if let context = extractionContext, context.rawInput != sourceText {
            activeOperation?.cancel()
            activeOperation = nil
            operationGate.invalidate()
            extractionContext = nil
            suspendedExtraction = nil
            isWaitingForInternalRetry = false
            isLoading = false
            automaticExtractionState = .cancelled
            stopElapsedTimer()
        }
        detectPlatform()
    }

    func clipboardChanged(autoEnabled: Bool, isEditorFocused: Bool) {
        scheduleClipboardInspection(autoEnabled: autoEnabled, isEditorFocused: isEditorFocused)
    }

    private func beginAttempt(
        trigger: ExtractionTrigger,
        generation: UUID
    ) -> ExtractionAttemptIdentity {
        switch trigger {
        case .manual:
            return attemptSequence.beginManual(generation: generation)
        case let .clipboardAuto(item):
            return attemptSequence.beginClipboardAuto(generation: generation, item: item)
        case let .internalAutoRetry(item):
            return attemptSequence.beginInternalRetry(generation: generation, item: item)
        }
    }

    private func recordAttemptEvent(
        event: String,
        attempt: ExtractionAttemptIdentity,
        rawInput: String,
        candidate: URL?,
        failureStage: ColdLaunchFailureStage? = nil,
        failureErrorType: String? = nil,
        resultMediaCount: Int? = nil,
        note: String? = nil
    ) {
        environment.diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
            event: event,
            attemptSource: attempt.source,
            attemptNumber: attempt.attemptNumber,
            taskGenerationID: attempt.taskGenerationID.uuidString,
            clipboardObservationID: ColdLaunchDiagnosticBuffer.observationDescription(attempt.clipboardObservationID),
            scenePhase: scenePhaseName,
            appActiveMilliseconds: activeElapsedMilliseconds,
            rawInputLength: rawInput.count,
            rawInputHash: ColdLaunchDiagnosticBuffer.hash(rawInput),
            supportedHost: candidate.map(PlatformRouter.normalizedHost),
            supportedURLHash: candidate.map { ColdLaunchDiagnosticBuffer.hash($0.absoluteString) },
            networkSessionIdentity: environment.httpClient.networkSessionIdentity,
            failureStage: failureStage,
            failureErrorType: failureErrorType,
            resultMediaCount: resultMediaCount,
            note: note
        ))
    }

    private var activeElapsedMilliseconds: Int? {
        appActiveSince.map { max(0, Int(Date().timeIntervalSince($0) * 1_000)) }
    }

    func copyColdLaunchDiagnostics() {
        UIPasteboard.general.string = environment.diagnosticBuffer.exportText()
        showToast("脱敏诊断日志已复制")
    }

    func clearColdLaunchDiagnostics() {
        environment.diagnosticBuffer.clear()
        environment.diagnosticBuffer.record(ColdLaunchDiagnosticEvent(
            event: "diagnostic_buffer_cleared",
            scenePhase: scenePhaseName,
            appActiveMilliseconds: activeElapsedMilliseconds
        ))
        showToast("诊断日志已清空")
    }

    func applyWebSnapshot(_ snapshot: WebPageSnapshot) {
        guard !isSaving, let platform = detectedPlatform else { return }
        cancelMotionLookup()
        activeOperation?.cancel()
        activeOperation = nil
        extractionContext = nil
        suspendedExtraction = nil
        isLoading = false
        isWaitingForInternalRetry = false
        stopElapsedTimer()
        operationGate.invalidate()
        Task {
            await imageResolutionCache.removeAll()
        }
        do {
            result = try environment.parseWebSnapshot(snapshot, platform: platform)
            displayedResultInput = sourceText
            if let result { environment.recordMotionCandidates(result) }
            selectedImageIndex = 0
            selectedVideoVariantIndex = 0
            selectedVideoAssetIndex = 0
            resetPreviewState()
            errorMessage = nil
            phaseText = "浏览器解析完成"
            statusMessage = "WebKit fallback 解析完成"
            showsWebFallback = false
            automaticExtractionState = .success
            preparePlayer()
            showToast("浏览器页面解析完成")
        } catch {
            errorMessage = "浏览器解析失败：" + userFacingMessage(for: error)
            phaseText = "浏览器解析失败"
            automaticExtractionState = .terminal
        }
    }

    func selectImage(_ index: Int) {
        guard let count = result?.images.count, count > 0 else { return }
        let next = min(max(0, index), count - 1)
        guard next != selectedImageIndex else { return }
        selectedImageIndex = next
        retryPreview()
    }

    func retryPreview() {
        previewImage = nil
        previewErrorMessage = nil
        previewLoadingIndex = nil
        previewRequestID = UUID()
    }

    func loadSelectedPreview() async {
        guard !usesPreviewFixture, !Task.isCancelled, previewImage == nil,
              let result, result.images.indices.contains(selectedImageIndex) else { return }
        let id = previewRequestID
        let operation = operationGate.current
        let index = selectedImageIndex
        let asset = result.images[index]
        let urls = asset.candidates.map(\.url)
        previewLoadingIndex = index
        defer {
            if id == previewRequestID { previewLoadingIndex = nil }
        }
        previewErrorMessage = nil
        do {
            let resolution: CandidateResolution<GalleryThumbnail, ImageCandidate>
            if let hit = previews.firstIndex(where: {
                $0.id == asset.id && $0.version == asset.candidateVersion && $0.urls == urls
            }) {
                let cached = previews.remove(at: hit)
                previews.append(cached)
                resolution = cached.resolution
            } else {
                resolution = try await environment.imageDownloader.thumbnail(
                    candidates: asset.candidates, platform: result.platform, requestID: result.debug.requestID
                )
                try Task.checkCancellation()
                guard id == previewRequestID else { return }
                previews.append(PreviewEntry(id: asset.id, version: asset.candidateVersion, urls: urls, resolution: resolution))
                if previews.count > ImagePreviewPolicy.maximumCachedImages { previews.removeFirst() }
            }
            previewImage = UIImage(cgImage: resolution.value.image)
            successfulPreviewIndices.insert(index)
            failedPreviewIndices.remove(index)
            if !isSaving, operationGate.accepts(operation), asset.resolutionState != .resolvedOriginal {
                setImageResolutionState(.previewOnly, at: index)
                updateDebugImageCandidate(
                    resolution.candidate, asset: asset, purpose: "preview",
                    failures: resolution.failures, attempts: resolution.attempts,
                    metadataRefreshed: resolution.metadataRefreshed
                )
            }
        } catch {
            guard !Task.isCancelled, id == previewRequestID else { return }
            failedPreviewIndices.insert(index)
            successfulPreviewIndices.remove(index)
            previewErrorMessage = "预览载入失败：" + userFacingMessage(for: error)
        }
        previewSuccessCount = successfulPreviewIndices.count
        previewFailureCount = failedPreviewIndices.count
    }

    func copyCurrentImageURL() {
        guard let result, result.images.indices.contains(selectedImageIndex) else { return }
        let fallback = result.images[selectedImageIndex].candidates.first?.url
        guard let url = fallback ?? previews.last(where: { $0.id == result.images[selectedImageIndex].id })?.resolution.value.sourceURL else {
            showToast("当前图片没有可复制的链接")
            return
        }
        UIPasteboard.general.string = url.absoluteString
        showToast("图片链接已复制")
    }

    func saveCurrentImage() {
        saveImages(at: [selectedImageIndex], isBatch: false)
    }

    func saveAllImages() {
        guard let result else { return }
        saveImages(at: Array(result.images.indices), isBatch: true)
    }

    func retryFailedImages() {
        saveImages(at: failedImageIndices, isBatch: true, retry: true)
    }

    private func saveImages(at indices: [Int], isBatch: Bool, retry: Bool = false) {
        guard !isLoading, !isDetectingMotion, let gallery = result, !indices.isEmpty,
              indices.allSatisfy({ gallery.images.indices.contains($0) }) else { return }
        let allowLivePhoto = isLiveMotionEnabled
        let generation = operationGate.begin()
        let background = beginImageSaveBackground(generation: generation)
        let useBatchDate = retry || (!isBatch && failedImageIndices.contains(indices[0]))
        let creationDate = useBatchDate ? (failedBatchDate ?? Date()) : Date()
        isLoading = true
        errorMessage = nil
        phaseText = isBatch ? (retry ? "正在重试失败的图片" : "正在批量保存") : "正在保存图片"
        statusMessage = phaseText
        activeOperation = Task { @MainActor [weak self] in
            defer { background.end() }
            guard let self, operationGate.accepts(generation), !Task.isCancelled else { return }
            defer { finishSave(generation: generation) }
            let downloader = environment.imageDownloader
            let cache = imageResolutionCache
            var successes = 0
            var staticFallbacks = 0
            var liveSuccesses = 0
            do {
                try await environment.photoSaver.requireAuthorization()
                try await waitForImageSaveRuntime(background, generation: generation)
                if isBatch && !retry {
                    failedImageIndices = []
                    failedBatchDate = creationDate
                }

                // A two-item window overlaps network and PhotoKit without enqueueing
                // the whole gallery. Only this ordered loop can write to Photos.
                typealias Download = Result<DownloadedImage, Error>
                try await withThrowingTaskGroup(of: (Int, Download).self) { group in
                    var next = 0
                    var ready: [Int: Download] = [:]
                    for (position, index) in indices.enumerated() {
                        try await self.waitForImageSaveRuntime(background, generation: generation)
                        self.statusMessage = isBatch
                            ? "正在保存 \(position + 1) / \(indices.count)（第 \(index + 1) 张）"
                            : "正在保存第 \(index + 1) 张图片"
                        let asset = gallery.images[index]
                        self.setImageResolutionState(.resolving, at: index)
                        while next < min(position + 2, indices.count) {
                            let key = indices[next]
                            let item = gallery.images[key]
                            group.addTask {
                                do {
                                    let image = try await downloader.original(
                                        for: item, platform: gallery.platform, requestID: gallery.debug.requestID, cache: cache
                                    )
                                    return (key, .success(image))
                                } catch {
                                    return (key, .failure(error))
                                }
                            }
                            next += 1
                        }
                        while ready[index] == nil {
                            guard let (key, downloaded) = try await group.next() else { throw MediaError.missingMedia }
                            ready[key] = downloaded
                        }
                        try await self.waitForImageSaveRuntime(background, generation: generation)
                        do {
                            guard let download = ready.removeValue(forKey: index) else { throw MediaError.missingMedia }
                            let image = try download.get()
                            let outcome = try await self.environment.liveImageSaver.save(
                                image: image, asset: asset, platform: gallery.platform,
                                creationDate: creationDate, requestID: gallery.debug.requestID, allowLivePhoto: allowLivePhoto
                            )
                            guard self.operationGate.accepts(generation) else { throw CancellationError() }
                            if self.failedImageIndices.contains(index) { self.failedImageIndices.removeAll { $0 == index } }
                            self.updateDebugImageCandidate(image.candidate, asset: asset, purpose: "save", failures: [])
                            self.setImageResolutionState(.resolvedOriginal, at: index)
                            successes += 1
                            if outcome == .liveSaved { liveSuccesses += 1 }
                            if outcome == .liveSaveFailedButStillSaved ||
                                (allowLivePhoto && outcome == .stillSaved && asset.isLiveCandidate) {
                                staticFallbacks += 1
                            }
                        } catch {
                            try Task.checkCancellation()
                            guard self.operationGate.accepts(generation) else { throw CancellationError() }
                            self.setImageResolutionState(.failed, at: index)
                            guard isBatch, (error as? MediaError) != .permissionDenied else { throw error }
                            if !self.failedImageIndices.contains(index) { self.failedImageIndices.append(index) }
                            if successes == 0 { self.errorMessage = self.userFacingMessage(for: error) }
                        }
                    }
                }
                guard operationGate.accepts(generation) else { return }
                let failures = indices.count - successes
                if successes > 0 { errorMessage = nil }
                phaseText = failures == 0 ? "保存完成" : (successes == 0 ? "保存失败" : "部分保存完成")
                if isBatch {
                    statusMessage = "实况 \(liveSuccesses)，静态图 \(successes - liveSuccesses)，失败 \(failures)"
                    if staticFallbacks > 0 { statusMessage = (statusMessage ?? "") + "；\(staticFallbacks) 张已改存静态图" }
                } else {
                    statusMessage = liveSuccesses > 0 ? "实况照片已保存，可在相册长按播放"
                        : (staticFallbacks > 0 ? "动态部分不可用，已保存静态图" : "图片已保存")
                }
                showToast(statusMessage ?? phaseText)
            } catch {
                guard operationGate.accepts(generation), !Task.isCancelled else { return }
                errorMessage = "图片保存失败：" + userFacingMessage(for: error)
                phaseText = "保存失败"
                statusMessage = errorMessage
            }
        }
    }

    private func releaseSaveBackground() {
        imageSaveBackgroundLease?.end()
        imageSaveBackgroundLease = nil
        resumeImageSaveWaiter()
    }

    private func finishSave(generation: UUID) {
        guard operationGate.accepts(generation) else { return }
        releaseSaveBackground()
        downloadProgress = nil
        isLoading = false
        activeOperation = nil
        startPendingClipboardIfNeeded()
    }

    private func beginImageSaveBackground(generation: UUID) -> ImageWorkBackgroundLease {
        imageSaveBackgroundLease?.end()
        let lease = ImageWorkBackgroundLease(name: "Save Media to Photos") { [weak self] in
            guard let self, operationGate.accepts(generation), !sceneIsActive else { return }
            // Do not cancel an in-flight Photos transaction or repeat a committed image.
            // Keep this exact save loop and its cursor for when the process resumes.
            statusMessage = "iOS 暂停后台执行后，回到前台会继续保存。"
        }
        imageSaveBackgroundLease = lease
        return lease
    }

    private func waitForImageSaveRuntime(_ background: ImageWorkBackgroundLease, generation: UUID) async throws {
        try Task.checkCancellation()
        guard operationGate.accepts(generation) else { throw CancellationError() }
        if !sceneIsActive, !background.isActive {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled || !operationGate.accepts(generation) || sceneIsActive {
                        continuation.resume()
                    } else {
                        imageSaveForegroundWaiter = (generation, continuation)
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.resumeImageSaveWaiter(generation: generation) }
            }
        }
        try Task.checkCancellation()
        guard operationGate.accepts(generation) else { throw CancellationError() }
    }

    private func resumeImageSaveWaiter(generation: UUID? = nil) {
        guard let waiter = imageSaveForegroundWaiter, generation == nil || generation == waiter.generation else { return }
        imageSaveForegroundWaiter = nil
        waiter.continuation.resume()
    }

    func selectVideoVariant(_ index: Int) {
        guard !isSaving, index != selectedVideoVariantIndex, let video = selectedVideoAsset,
              video.variants.indices.contains(index) else { return }
        selectedVideoVariantIndex = index
        preparePlayer()
    }

    func selectVideoAsset(_ index: Int) {
        guard !isSaving, index != selectedVideoAssetIndex, let videos = result?.videos, videos.indices.contains(index) else { return }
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
        guard !isLoading, !isDetectingMotion, let result, let video = selectedVideoAsset else { return }
        let refreshSource = displayedResultInput ?? result.sourceURL.absoluteString
        let refreshVideoIndex = selectedVideoAssetIndex
        let generation = operationGate.begin()
        let background = beginImageSaveBackground(generation: generation)
        isLoading = true
        activeOperation = Task { @MainActor [weak self] in
            defer { background.end() }
            guard let self, operationGate.accepts(generation), !Task.isCancelled else { return }
            defer { finishSave(generation: generation) }
            errorMessage = nil
            phaseText = "正在下载视频"
            statusMessage = "正在下载视频"
            downloadProgress = nil
            var mediaResolved = false
            do {
                try await environment.photoSaver.requireAuthorization()
                try await waitForImageSaveRuntime(background, generation: generation)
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
                let refreshRequestID = result.debug.requestID
                let refresh: @Sendable () async throws -> [VideoVariant] = {
                    let refreshed = try await extractor.extract(
                        from: refreshSource,
                        requestID: refreshRequestID
                    )
                    guard refreshed.platform == result.platform,
                          refreshed.metadata["contentID"] == result.metadata["contentID"],
                          refreshed.videos.indices.contains(refreshVideoIndex) else { return [] }
                    let refreshedVideo = refreshed.videos[refreshVideoIndex]
                    if refreshedVideo.downloadVariants.isEmpty {
                        return refreshedVideo.variants
                    }
                    return refreshedVideo.downloadVariants
                }
                let resolution = try await environment.videoDownloader.download(
                    variants: candidates,
                    platform: result.platform,
                    requestID: result.debug.requestID,
                    refreshMetadata: refresh,
                    progress: { [weak self] progress in
                        Task { @MainActor in
                            guard let self, self.operationGate.accepts(generation), self.isSaving, self.phaseText == "正在下载视频" else { return }
                            if self.downloadProgress?.candidateIndex != progress.candidateIndex {
                                self.statusMessage = "正在下载候选 \(progress.candidateIndex + 1) / \(progress.candidateCount)"
                            }
                            self.downloadProgress = progress
                        }
                    }
                )
                mediaResolved = true
                defer { try? FileManager.default.removeItem(at: resolution.value.fileURL) }
                try await waitForImageSaveRuntime(background, generation: generation)
                phaseText = "正在写入相册"
                statusMessage = phaseText
                downloadProgress = nil
                try await environment.photoSaver.saveVideo(resolution.value)
                guard operationGate.accepts(generation) else { return }
                if let resolvedIndex = video.variants.firstIndex(where: { $0.url == resolution.candidate.url }),
                   resolvedIndex != selectedVideoVariantIndex {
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
                guard operationGate.accepts(generation) else { return }
                errorMessage = "视频保存失败：" + userFacingMessage(for: error)
                phaseText = "保存失败"
                if (error as? MediaError) == .permissionDenied {
                    statusMessage = "请允许添加照片后再保存"
                } else if mediaResolved {
                    statusMessage = "视频已下载，但 PhotoKit 保存失败"
                } else {
                    statusMessage = "直接候选与一次元数据刷新均失败；未退回水印源"
                    if var current = self.result {
                        current.debug.fallbackReason = "direct_candidates_exhausted_after_single_metadata_refresh"
                        self.result = current
                    }
                }
            }
        }
    }

    private func resetToInitialState() {
        cancelMotionLookup()
        clipboardReadinessTask?.cancel()
        clipboardReadinessTask = nil
        displayedResultInput = nil
        activeOperation?.cancel()
        releaseSaveBackground()
        elapsedTask?.cancel()
        toastTask?.cancel()
        player?.pause()
        activeOperation = nil
        operationGate.invalidate()
        elapsedTask = nil
        toastTask = nil
        extractionStartedAt = nil
        sourceText = ""
        supportedURLCandidate = nil
        detectedPlatform = nil
        result = nil
        isLoading = false
        isWaitingForInternalRetry = false
        errorMessage = nil
        statusMessage = nil
        phaseText = "等待输入"
        elapsedSeconds = 0
        selectedImageIndex = 0
        selectedVideoVariantIndex = 0
        selectedVideoAssetIndex = 0
        player = nil
        downloadProgress = nil
        toastMessage = nil
        fallbackURL = nil
        showsWebFallback = false
        pendingClipboardItem = nil
        extractionContext = nil
        suspendedExtraction = nil
        automaticExtractionState = .idle
        resetPreviewState()
        Task { await imageResolutionCache.removeAll() }
    }

    private func resetPreviewState() {
        previewRequestID = UUID()
        previews.removeAll()
        failedImageIndices = []
        failedBatchDate = nil
        previewImage = nil
        previewLoadingIndex = nil
        previewSuccessCount = 0
        previewFailureCount = 0
        previewErrorMessage = nil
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
        guard sceneIsActive, clipboardReadinessTask == nil, !isLoading, activeOperation == nil,
              let item = pendingClipboardItem else { return }
        pendingClipboardItem = nil
        clipboardIngestor.markAutoAttempt(item)
        sourceText = item.sourceText
        detectPlatform()
        startExtraction(rawInput: item.sourceText, trigger: .clipboardAuto(item))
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
        model.detectedPlatform = result?.platform ?? .douyin
        model.fallbackURL = URL(string: "https://v.douyin.com/preview/")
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

private struct ExtractionRetryContext {
    var rawInput: String
    var trigger: ExtractionTrigger
    var nextAttempt: Int
}

private enum ExtractionTrigger {
    case manual
    case clipboardAuto(ClipboardExtractionItem)
    case internalAutoRetry(ClipboardExtractionItem)

    var isManual: Bool {
        guard case .manual = self else { return false }
        return true
    }

    var clipboardItem: ClipboardExtractionItem? {
        switch self {
        case .manual: nil
        case let .clipboardAuto(item), let .internalAutoRetry(item): item
        }
    }
}

private struct SystemPasteboardProvider: PasteboardProviding {
    var hasStrings: Bool { UIPasteboard.general.hasStrings }
    var changeCount: Int { UIPasteboard.general.changeCount }
    var string: String? { UIPasteboard.general.string }

    static func snapshot() -> ClipboardSnapshot {
        let pasteboard = UIPasteboard.general
        let hasStrings = pasteboard.hasStrings
        return ClipboardSnapshot(
            hasStrings: hasStrings,
            changeCount: pasteboard.changeCount,
            string: hasStrings ? pasteboard.string : nil
        )
    }
}
