import Foundation
import SwiftUI
import WebKit

struct CanaryWebView: UIViewRepresentable {
    @ObservedObject var model: CanaryViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        model.webViewStarted()
        webView.load(URLRequest(url: URL(string: "https://www.apple.com.cn/")!))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let model: CanaryViewModel

        init(model: CanaryViewModel) {
            self.model = model
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
            model.webViewLoaded(title: webView.title ?? "")
            webView.evaluateJavaScript("document.title") { [weak self] value, error in
                guard let self else { return }
                if let error {
                    self.model.javaScriptFailed(error.localizedDescription)
                } else {
                    self.model.javaScriptFinished(value: String(describing: value ?? ""))
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation?,
            withError error: Error
        ) {
            model.webViewFailed(error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation?,
            withError error: Error
        ) {
            model.webViewFailed(error.localizedDescription)
        }
    }
}
