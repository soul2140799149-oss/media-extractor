import Foundation
import WebKit

@MainActor
public final class XOfficialEmbedResolver: NSObject, WKNavigationDelegate {
    public let webView: WKWebView
    private var navigationError: Error?
    private var navigationFinished = false
    private var finishDate: Date?

    public override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.observerScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        self.webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 640),
            configuration: configuration
        )
        super.init()
        webView.navigationDelegate = self
        webView.customUserAgent = HTTPClient.mobileSafariUserAgent
        webView.isHidden = false
    }

    public func resolve(tweetURL: URL) async throws -> XEmbedObservation {
        guard let tweetID = XVideoProvider.postID(from: tweetURL),
              let embedURL = Self.embedURL(tweetID: tweetID)
        else { throw MediaError.invalidURL("无法创建 X 官方 Embed URL。") }
        navigationError = nil
        navigationFinished = false
        finishDate = nil
        webView.load(URLRequest(url: embedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))

        let deadline = Date().addingTimeInterval(5)
        let checkpoints: [TimeInterval] = [0.5, 1, 2]
        var completedCheckpoints: Set<Int> = []
        var lastObservation: XEmbedObservation?
        while Date() < deadline {
            try Task.checkCancellation()
            if let navigationError { throw navigationError }
            if navigationFinished, let finishDate {
                let elapsed = Date().timeIntervalSince(finishDate)
                for (index, checkpoint) in checkpoints.enumerated()
                    where elapsed >= checkpoint && !completedCheckpoints.contains(index) {
                    completedCheckpoints.insert(index)
                    if let observation = try await observation(sourceURL: tweetURL) {
                        lastObservation = observation
                        if !observation.resourceURLs.isEmpty { return observation }
                    }
                }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        webView.stopLoading()
        if let final = try await observation(sourceURL: tweetURL) {
            lastObservation = final
        }
        guard let lastObservation, !lastObservation.resourceURLs.isEmpty else {
            throw MediaError.missingMedia
        }
        return lastObservation
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationFinished = true
        finishDate = Date()
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        navigationError = error
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        navigationError = error
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let host = PlatformRouter.normalizedHost(url)
        let allowed = ["platform.twitter.com", "abs.twimg.com", "video.twimg.com"].contains(host)
        decisionHandler(allowed ? .allow : .cancel)
    }

    private func observation(sourceURL: URL) async throws -> XEmbedObservation? {
        guard let resolvedURL = webView.url else { return nil }
        let raw = try await webView.evaluateJavaScript("window.__mediaExtractorXCollect ? window.__mediaExtractorXCollect() : null")
        guard let value = raw as? [String: Any] else { return nil }
        let strings = value["urls"] as? [String] ?? []
        let urls = XEmbedObservation.officialMediaURLs(from: strings)
        let htmlValue = try? await webView.evaluateJavaScript("document.documentElement.outerHTML.slice(0, 2000000)")
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.xAllCookies()
        return XEmbedObservation(
            sourceURL: sourceURL,
            resolvedURL: resolvedURL,
            html: htmlValue as? String ?? "",
            resourceURLs: urls,
            cookies: cookies,
            navigationFinished: navigationFinished,
            videoElementCount: Self.int(value["videoCount"]),
            jsonPayloadCount: Self.int(value["jsonCount"]),
            resourceMP4Count: urls.filter { $0.pathExtension.lowercased() == "mp4" }.count,
            resourceHLSCount: urls.filter { $0.pathExtension.lowercased() == "m3u8" }.count,
            domURLCount: Self.int(value["domCount"]),
            blobVideoFound: value["blobFound"] as? Bool ?? false
        )
    }

    private static func embedURL(tweetID: String) -> URL? {
        var components = URLComponents(string: "https://platform.twitter.com/embed/Tweet.html")
        components?.queryItems = [
            URLQueryItem(name: "id", value: tweetID),
            URLQueryItem(name: "dnt", value: "true"),
            URLQueryItem(name: "theme", value: "dark"),
        ]
        return components?.url
    }

    private static func int(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let value = value as? Int { return value }
        return 0
    }

    private static let observerScript = #"""
    (() => {
      if (window.__mediaExtractorXState) return;
      const state = window.__mediaExtractorXState = {
        urls: new Set(), jsonCount: 0, domCount: 0, blobFound: false
      };
      const keep = value => {
        if (typeof value !== 'string') return;
        if (value.startsWith('blob:')) { state.blobFound = true; return; }
        try {
          const url = new URL(value, location.href);
          if (url.hostname === 'video.twimg.com' && /\.(?:mp4|m3u8)(?:$|\?)/i.test(url.href)) {
            state.urls.add(url.href);
          }
        } catch (_) {}
      };
      const walk = root => {
        const queue = [{ value: root, depth: 0 }];
        const seen = new Set();
        let nodes = 0;
        while (queue.length && nodes++ < 5000) {
          const item = queue.shift();
          const value = item.value;
          if (typeof value === 'string') { keep(value); continue; }
          if (!value || typeof value !== 'object' || item.depth >= 8 || seen.has(value)) continue;
          seen.add(value);
          if (Array.isArray(value)) {
            for (const child of value.slice(0, 500)) queue.push({ value: child, depth: item.depth + 1 });
          } else {
            for (const key of Object.keys(value).slice(0, 500)) queue.push({ value: value[key], depth: item.depth + 1 });
          }
        }
      };
      const inspectText = text => {
        if (typeof text !== 'string' || text.length > 2097152) return;
        try { state.jsonCount++; walk(JSON.parse(text)); } catch (_) {}
      };
      const nativeFetch = window.fetch;
      if (nativeFetch) window.fetch = async function(...args) {
        const response = await nativeFetch.apply(this, args);
        try { response.clone().text().then(inspectText).catch(() => {}); } catch (_) {}
        return response;
      };
      const nativeOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(...args) {
        this.addEventListener('load', () => {
          try { if (!this.responseType || this.responseType === 'text') inspectText(this.responseText); } catch (_) {}
        }, { once: true });
        return nativeOpen.apply(this, args);
      };
      const inspectVideos = () => {
        let count = 0;
        document.querySelectorAll('video,video source').forEach(node => {
          count++;
          keep(node.currentSrc); keep(node.src);
          if (node.tagName === 'VIDEO' && !node.currentSrc) {
            try { node.muted = true; node.preload = 'auto'; node.load(); node.play().catch(() => {}); } catch (_) {}
          }
        });
        state.domCount = count;
      };
      const inspectPerformance = () => performance.getEntriesByType('resource').forEach(entry => keep(entry.name));
      try { new PerformanceObserver(list => list.getEntries().forEach(entry => keep(entry.name))).observe({ entryTypes: ['resource'] }); } catch (_) {}
      const startMutationObserver = () => {
        inspectVideos();
        if (document.documentElement) new MutationObserver(inspectVideos).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
      };
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', startMutationObserver, { once: true });
      else startMutationObserver();
      window.__mediaExtractorXCollect = () => {
        inspectPerformance(); inspectVideos();
        return { urls: Array.from(state.urls), jsonCount: state.jsonCount, domCount: state.domCount,
          videoCount: document.querySelectorAll('video').length, blobFound: state.blobFound };
      };
    })();
    """#
}

private extension WKHTTPCookieStore {
    func xAllCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            getAllCookies { continuation.resume(returning: $0) }
        }
    }
}
