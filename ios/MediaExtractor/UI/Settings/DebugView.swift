import SwiftUI

struct DebugView: View {
    let result: MediaResult

    var body: some View {
        List {
            LabeledContent("sourceURL", value: safeURL(result.sourceURL))
            LabeledContent("resolvedURL", value: safeURL(result.resolvedURL))
            LabeledContent("provider", value: result.debug.provider)
            LabeledContent("parser path", value: result.debug.parserPath)
            LabeledContent("candidate 数量", value: "\(result.debug.candidateCount)")
            LabeledContent("当前 candidate", value: result.debug.currentCandidate ?? "无")
            LabeledContent("fallback 原因", value: result.debug.fallbackReason ?? "无")
            LabeledContent("HTTP status", value: result.debug.httpStatus.map { String($0) } ?? "无")
            LabeledContent("错误摘要", value: result.debug.errorSummary ?? "无")
            let diagnostics = result.metadata.filter { key, _ in
                key.hasPrefix("xhs") || key.hasPrefix("douyin") || key.hasPrefix("x")
            }.sorted { $0.key < $1.key }
            if !diagnostics.isEmpty {
                Section("Safe diagnostics") {
                    ForEach(diagnostics, id: \.key) { key, value in
                        LabeledContent(key, value: value.isEmpty ? "无" : value)
                    }
                }
            }
            Section("Redirect chain") {
                if result.debug.redirectChain.isEmpty { Text("无") }
                ForEach(Array(result.debug.redirectChain.enumerated()), id: \.offset) { _, hop in
                    VStack(alignment: .leading) {
                        Text("HTTP \(hop.statusCode)")
                        Text(safeURL(hop.sourceURL)).font(.caption)
                        Text("→ " + safeURL(hop.targetURL)).font(.caption)
                    }
                }
            }
        }
        .navigationTitle("Debug")
    }

    private func safeURL(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        return components?.url?.absoluteString ?? "invalid-url"
    }
}
