import SwiftUI

struct HomeView: View {
    @StateObject private var model: ExtractorViewModel

    init(environment: AppEnvironment) {
        _model = StateObject(wrappedValue: ExtractorViewModel(environment: environment))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("分享文案或 URL") {
                    TextEditor(text: $model.sourceText)
                        .frame(minHeight: 130)
                        .onChange(of: model.sourceText) { _, _ in model.detectPlatform() }
                    HStack {
                        Button("粘贴") { model.paste() }
                        Spacer()
                        Text(model.detectedPlatform?.displayName ?? "未识别平台")
                            .foregroundStyle(.secondary)
                    }
                    Button("开始提取") { model.startExtraction() }
                        .disabled(model.isLoading || model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if model.isLoading {
                        HStack {
                            ProgressView()
                            Text(model.statusMessage ?? "处理中")
                            Spacer()
                            Button("取消") { model.cancelActiveOperation() }
                        }
                    }
                }

                if let error = model.errorMessage {
                    Section("错误") {
                        Text(error).foregroundStyle(.red)
                        if model.fallbackURL != nil, model.detectedPlatform != nil {
                            Button("使用浏览器回退") { model.showsWebFallback = true }
                        }
                    }
                }

                if let status = model.statusMessage, !model.isLoading {
                    Section("状态") { Text(status) }
                }

                if model.result != nil {
                    Section {
                        NavigationLink("查看解析结果") {
                            ResultView(model: model)
                        }
                    }
                }
            }
            .navigationTitle("MediaExtractor")
            .sheet(isPresented: $model.showsWebFallback) {
                if let url = model.fallbackURL {
                    WebFallbackView(url: url) { snapshot in
                        model.applyWebSnapshot(snapshot)
                    }
                }
            }
        }
    }
}
