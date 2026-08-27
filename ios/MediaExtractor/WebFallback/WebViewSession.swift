import Foundation
import Combine
import WebKit

public struct WebPageSnapshot {
    public var sourceURL: URL
    public var resolvedURL: URL
    public var html: String
    public var initialStateJSON: String?
    public var cookies: [HTTPCookie]
    public var resourceURLs: [URL] = []
}

@MainActor
public final class WebViewSession: NSObject, ObservableObject, WKNavigationDelegate {
    @Published public private(set) var isLoading = false
    @Published public private(set) var statusText = "准备加载"
    @Published public private(set) var currentURL: URL?

    public let webView: WKWebView
    private var sourceURL: URL?
    private var navigationError: Error?

    public override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    public func load(_ url: URL) {
        sourceURL = url
        currentURL = url
        navigationError = nil
        statusText = "正在加载平台页面"
        isLoading = true
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(HTTPClient.mobileSafariUserAgent, forHTTPHeaderField: "User-Agent")
        webView.load(request)
    }

    public func loadAndSnapshot(_ url: URL) async throws -> WebPageSnapshot {
        load(url)
        for _ in 0..<300 {
            try Task.checkCancellation()
            if let navigationError { throw navigationError }
            if !isLoading, webView.url != nil {
                try await Task.sleep(nanoseconds: 1_500_000_000)
                return try await snapshot()
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        webView.stopLoading()
        throw MediaError.timeout
    }

    public func snapshot() async throws -> WebPageSnapshot {
        guard let sourceURL, let resolvedURL = webView.url else {
            throw MediaError.webFallbackRequired("WebView 尚未完成页面加载。")
        }
        let value = try await webView.evaluateJavaScript("document.documentElement.outerHTML")
        guard let html = value as? String, !html.isEmpty else {
            throw MediaError.parse("无法读取当前 WebView 页面 DOM。")
        }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let stateValue = try? await webView.evaluateJavaScript(XHSStateSerializationScript.source)
        let resourceScript = """
        (() => {
          const values = performance.getEntriesByType('resource').map(entry => entry.name);
          document.querySelectorAll('video,video source').forEach(node => {
            if (node.currentSrc) values.push(node.currentSrc);
            if (node.src) values.push(node.src);
          });
          return Array.from(new Set(values)).filter(value => typeof value === 'string');
        })()
        """
        let resourceValue = try? await webView.evaluateJavaScript(resourceScript)
        let resourceURLs = (resourceValue as? [String] ?? []).compactMap(URL.init(string:))
        return WebPageSnapshot(
            sourceURL: sourceURL,
            resolvedURL: resolvedURL,
            html: html,
            initialStateJSON: stateValue as? String,
            cookies: cookies,
            resourceURLs: resourceURLs
        )
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        statusText = "页面加载中"
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentURL = webView.url
        statusText = "页面已加载；如有正常安全验证，请完成后再解析"
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        isLoading = false
        navigationError = error
        statusText = "页面加载失败：\(error.localizedDescription)"
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        isLoading = false
        navigationError = error
        statusText = "页面连接失败：\(error.localizedDescription)"
    }
}

private extension WKHTTPCookieStore {
    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            getAllCookies { continuation.resume(returning: $0) }
        }
    }
}
