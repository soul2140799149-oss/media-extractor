import Foundation
import WebKit

public struct DouyinMotionWebFallback: DouyinMotionFallback {
    public init() {}
    public func fetch(workID: String, result: MediaResult) async throws -> DouyinMotionSnapshot {
        let loader = await DouyinMotionPageLoader()
        return try await loader.load(workID: workID, result: result)
    }
}

@MainActor
private final class DouyinMotionPageLoader: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<DouyinMotionSnapshot, Error>?
    private var deadline: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    private var best: DouyinMotionSnapshot?

    func load(workID: String, result: MediaResult) async throws -> DouyinMotionSnapshot {
        let imageCount = result.images.count
        guard !workID.isEmpty, workID.allSatisfy({ $0.isASCII && $0.isNumber }), imageCount > 0 else { throw MediaError.invalidURL("Invalid note ID") }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let config = WKWebViewConfiguration()
                // Use the app's normal WebKit session, including user-completed verification.
                config.websiteDataStore = .default()
                config.defaultWebpagePreferences.allowsContentJavaScript = true
                config.defaultWebpagePreferences.preferredContentMode = .desktop
                let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
                web.navigationDelegate = self
                self.webView = web
                let url = URL(string: "https://www.douyin.com/note/\(workID)")!
                // An initial JS shell is not a result; keep polling for the note payload
                // without blocking the initial gallery or reloading verification pages.
                web.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 6))
                deadline = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
                    guard let self else { return }
                    if var best {
                        if best.diagnostics?["pageKind"] == "JS_GATE" {
                            best.diagnostics?["stopReason"] = "JS_GATE_NO_WORK_DATA"
                        }
                        finish(.success(best))
                    } else { finish(.failure(MediaError.timeout)) }
                }
                polling = Task { [weak self] in
                    guard let self else { return }
                    var activated = 0
                    var bestCount = -1
                    while !Task.isCancelled && self.continuation != nil {
                        do {
                            try await Task.sleep(nanoseconds: 200_000_000)
                            let raw = try await web.evaluateJavaScript(DouyinMotionPageScript.source(workID: workID))
                            guard let text = raw as? String, let data = text.data(using: .utf8), data.count <= 4_000_000,
                                  var snapshot = try? JSONDecoder().decode(DouyinMotionSnapshot.self, from: data), snapshot.workID == workID else { continue }
                            if snapshot.source == "dom", let previous = best, previous.source == "dom" {
                                for i in snapshot.slides.indices {
                                    let slide = snapshot.slides[i]
                                    if slide.videoJSON.contains("\"urlList\":[]"),
                                       let old = previous.slides.first(where: { $0.sourceIndex == slide.sourceIndex && $0.imageURLs == slide.imageURLs }) {
                                        snapshot.slides[i] = old
                                    }
                                }
                            }
                            let cookies = await web.configuration.websiteDataStore.httpCookieStore.allMotionCookies()
                            var headers: [String: [String: String]] = [:]
                            for slide in snapshot.slides {
                                guard let video = ProviderParsing.jsonObject(slide.videoJSON) as? [String: Any] else { continue }
                                for candidate in ImageMotionExtractor.douyin(["video": video], referer: url)?.candidates ?? [] {
                                    headers[candidate.url.absoluteString] = WebCookieBridge().requestHeaders(cookies: cookies, for: candidate.url)
                                }
                            }
                            snapshot.cookieHeaders = headers
                            snapshot.diagnostics?["lookupMode"] = "nonblocking_desktop"
                            let matched = DouyinMotionEnrichment.merge(snapshot, into: result)
                            let count = DouyinMotionEnrichment.usableMotionCount(matched)
                            if count >= bestCount {
                                best = snapshot
                                bestCount = count
                            }
                            LiveDebugStore.shared.record(workID: workID, name: "dy_web_status", value: snapshot.diagnostics ?? [:])
                            if let raw = snapshot.detailJSON, let object = ProviderParsing.jsonObject(raw) {
                                LiveDebugStore.shared.record(workID: workID, name: "dy_rsc_detail", value: object)
                            }
                            if count == imageCount { finish(.success(snapshot)); return }
                            if let reason = DouyinMotionEnrichment.terminalReason(for: snapshot) {
                                snapshot.diagnostics?["stopReason"] = reason
                                LiveDebugStore.shared.record(workID: workID, name: "dy_web_status", value: snapshot.diagnostics ?? [:])
                                var final = best ?? snapshot
                                final.diagnostics?["stopReason"] = reason
                                finish(.success(final)); return
                            }
                            if snapshot.source == "dom", !snapshot.slides.isEmpty, activated < imageCount {
                                let script = "(() => { const s = document.querySelectorAll('.dySwiperSlide')[\(activated)]; if (!s) return; const w = s.closest('.swiper,.swiper-container'); if (w && w.swiper) w.swiper.slideTo(\(activated)); else s.scrollIntoView({block:'nearest',inline:'center'}); })()"
                                _ = try? await web.evaluateJavaScript(script)
                                activated += 1
                            }
                        } catch {
                            if Task.isCancelled { return }
                            // Page scripts may be unavailable during navigation; the absolute deadline still applies.
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<DouyinMotionSnapshot, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel(); polling?.cancel()
        webView?.stopLoading(); webView?.navigationDelegate = nil; webView = nil
        continuation.resume(with: result)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              url.scheme == "https", PlatformRouter.hostMatches(PlatformRouter.normalizedHost(url), roots: ["douyin.com", "iesdouyin.com"]) else {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
}

private extension WKHTTPCookieStore {
    func allMotionCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in getAllCookies { continuation.resume(returning: $0) } }
    }
}
