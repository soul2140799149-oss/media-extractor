import SwiftUI
import WebKit

struct WebFallbackView: View {
    let url: URL
    let onSnapshot: @MainActor (WebPageSnapshot) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = WebViewSession()
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text(session.statusText)
                    .font(.caption)
                    .padding(.horizontal)
                WebViewContainer(webView: session.webView)
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.caption)
                }
                Button("使用当前页面解析") {
                    Task { @MainActor in
                        do {
                            onSnapshot(try await session.snapshot())
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(AppButtonStyle(variant: .primary))
                .accessibilityLabel("使用当前网页解析")
                .disabled(session.isLoading)
                .padding(.bottom)
            }
            .navigationTitle("浏览器回退")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onAppear { session.load(url) }
        }
    }
}

private struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
