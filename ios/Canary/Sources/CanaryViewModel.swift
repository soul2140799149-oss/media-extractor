import CanarySupport
import Combine
import Foundation
import Photos
import WebKit

@MainActor
final class CanaryViewModel: ObservableObject {
    @Published private(set) var checklist = CanaryChecklist()
    @Published private(set) var isRunning = false

    init() {
        update(.appLaunch, .passed("SwiftUI App 已进入主界面"))
    }

    func runAutomaticChecks() {
        guard !isRunning else { return }
        isRunning = true
        Task {
            await run(.httpsRequest, operation: Self.testHTTPS)
            await run(.redirect, operation: Self.testRedirect)
            await run(.downloadTask, operation: Self.testDownload)
            await run(.temporaryFile, operation: Self.testTemporaryFile)
            await run(.cookieStore, operation: Self.testCookieStore)
            await run(.photoAuthorization, operation: Self.testPhotoAuthorization)
            await run(.savePhoto, operation: Self.testPhotoSave)
            await run(.saveVideo, operation: Self.testVideoSave)
            isRunning = false
        }
    }

    func webViewStarted() {
        update(.webView, .running)
        update(.javaScript, .running)
    }

    func webViewLoaded(title: String) {
        update(.webView, .passed("页面已加载：\(title.isEmpty ? "无标题" : title)"))
    }

    func javaScriptFinished(value: String) {
        update(.javaScript, .passed("document.title = \(value)"))
    }

    func webViewFailed(_ message: String) {
        update(.webView, .failed(message))
        update(.javaScript, .failed("页面未成功加载，未执行 JavaScript"))
    }

    func javaScriptFailed(_ message: String) {
        update(.javaScript, .failed(message))
    }

    private func run(
        _ id: CanaryCheckID,
        operation: () async throws -> String
    ) async {
        update(id, .running)
        do {
            update(id, .passed(try await operation()))
        } catch {
            update(id, .failed(Self.describe(error)))
        }
    }

    private func update(_ id: CanaryCheckID, _ status: CanaryCheckStatus) {
        var copy = checklist
        copy.set(status, for: id)
        checklist = copy
    }

    private static func testHTTPS() async throws -> String {
        var request = URLRequest(url: CanaryEndpoints.page)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = try httpStatus(response)
        guard !data.isEmpty else { throw CanaryError.validation("HTTPS 响应为空") }
        return "HTTP \(status)，\(data.count) bytes"
    }

    private static func testRedirect() async throws -> String {
        let delegate = RedirectTrackingDelegate()
        let session = URLSession(
            configuration: .ephemeral,
            delegate: delegate,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: CanaryEndpoints.redirect)
        request.timeoutInterval = 15
        let (_, response) = try await session.data(for: request)
        _ = try httpStatus(response)
        guard delegate.count > 0 else {
            throw CanaryError.validation("测试端点未产生 redirect；请检查最终 URL")
        }
        return "完成 \(delegate.count) 次跳转，到达 \(response.url?.host ?? "未知 host")"
    }

    private static func testDownload() async throws -> String {
        let (temporaryURL, response) = try await URLSession.shared.download(from: CanaryEndpoints.download)
        _ = try httpStatus(response)
        let directory = try CanaryMediaFactory.temporaryDirectory()
        let destination = directory.appendingPathComponent("download-canary.bin")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        defer { try? FileManager.default.removeItem(at: destination) }
        let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw CanaryError.validation("下载文件为空") }
        return "文件型下载成功，\(size) bytes"
    }

    private static func testTemporaryFile() async throws -> String {
        let directory = try CanaryMediaFactory.temporaryDirectory()
        let url = directory.appendingPathComponent("write-canary.txt")
        let expected = Data("MediaExtractor Canary".utf8)
        try expected.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        guard try Data(contentsOf: url) == expected else {
            throw CanaryError.validation("临时文件读回内容不一致")
        }
        return "写入并读回 \(expected.count) bytes"
    }

    private static func testCookieStore() async throws -> String {
        let token = UUID().uuidString
        guard let cookie = HTTPCookie(properties: [
            .domain: "www.apple.com.cn",
            .path: "/",
            .name: "MediaExtractorCanary",
            .value: token,
            .secure: "TRUE",
            .expires: Date().addingTimeInterval(300),
        ]) else {
            throw CanaryError.validation("无法创建测试 Cookie")
        }
        let store = WKWebsiteDataStore.default().httpCookieStore
        await store.set(cookie)
        let cookies = await store.allCookies()
        guard cookies.contains(where: { $0.name == cookie.name && $0.value == token }) else {
            throw CanaryError.validation("写入后未能读回测试 Cookie")
        }
        await store.delete(cookie)
        return "Cookie 写入、读取和删除成功"
    }

    private static func testPhotoAuthorization() async throws -> String {
        let status = await PHPhotoLibrary.requestAddOnlyAuthorizationIfNeeded()
        guard status == .authorized || status == .limited else {
            throw CanaryError.validation("add-only 权限状态：\(status.rawValue)")
        }
        return "add-only 权限已允许（\(status.rawValue)）"
    }

    private static func testPhotoSave() async throws -> String {
        try requirePhotoAuthorization()
        let url = try CanaryMediaFactory.makeTestImage()
        defer { try? FileManager.default.removeItem(at: url) }
        try await PHPhotoLibrary.shared().saveCanaryAsset(at: url, resourceType: .photo)
        return "测试图片已写入 Photos"
    }

    private static func testVideoSave() async throws -> String {
        try requirePhotoAuthorization()
        let url = try await CanaryMediaFactory.makeTestVideo()
        defer { try? FileManager.default.removeItem(at: url) }
        try await PHPhotoLibrary.shared().saveCanaryAsset(at: url, resourceType: .video)
        return "测试视频已写入 Photos"
    }

    private static func requirePhotoAuthorization() throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw CanaryError.validation("Photos add-only 尚未授权（\(status.rawValue)）")
        }
    }

    private static func httpStatus(_ response: URLResponse) throws -> Int {
        guard let response = response as? HTTPURLResponse else {
            throw CanaryError.validation("响应不是 HTTPURLResponse")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw CanaryError.validation("HTTP \(response.statusCode)")
        }
        return response.statusCode
    }

    private static func describe(_ error: Error) -> String {
        let text = (error as NSError).localizedDescription
        return text.count > 240 ? String(text.prefix(240)) + "…" : text
    }
}

private enum CanaryEndpoints {
    static let page = URL(string: "https://www.apple.com.cn/")!
    static let redirect = URL(string: "https://apple.com.cn/")!
    static let download = URL(string: "https://www.apple.com.cn/favicon.ico")!
}

private final class RedirectTrackingDelegate: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var redirectCount = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return redirectCount
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirectCount += 1
        lock.unlock()
        completionHandler(request)
    }
}

extension WKHTTPCookieStore {
    fileprivate func set(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            setCookie(cookie) { continuation.resume() }
        }
    }

    fileprivate func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            getAllCookies { continuation.resume(returning: $0) }
        }
    }

    fileprivate func delete(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            delete(cookie) { continuation.resume() }
        }
    }
}

extension PHPhotoLibrary {
    fileprivate static func requestAddOnlyAuthorizationIfNeeded() async -> PHAuthorizationStatus {
        let current = authorizationStatus(for: .addOnly)
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            requestAuthorization(for: .addOnly) { continuation.resume(returning: $0) }
        }
    }

    fileprivate func saveCanaryAsset(
        at fileURL: URL,
        resourceType: PHAssetResourceType
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = fileURL.lastPathComponent
                request.addResource(with: resourceType, fileURL: fileURL, options: options)
            } completionHandler: { success, error in
                if success {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(throwing: error ?? CanaryError.validation("Photos 未返回具体错误"))
                }
            }
        }
    }
}

enum CanaryError: LocalizedError {
    case validation(String)

    var errorDescription: String? {
        switch self {
        case let .validation(message): message
        }
    }
}
