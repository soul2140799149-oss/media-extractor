import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: ExtractorViewModel
    @Binding var showsDebugInfo: Bool
    @Binding var autoClipboardRead: Bool
    let appVersion: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("应用") {
                    LabeledContent("版本", value: "v\(appVersion)")
                    LabeledContent("构建号", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
                    LabeledContent("支持平台", value: "抖音、小红书")
                    LabeledContent("运行方式", value: "iPhone 本机")
                }

                Section {
                    Toggle("自动读取并提取剪贴板链接", isOn: $autoClipboardRead)
                        .tint(AppTheme.brandGreen)
                } footer: {
                    Text("检测到受支持的分享链接后会自动开始提取；当前任务忙碌时只保留最后一个链接。iOS 可能在首次读取其它 App 的剪贴板时请求授权。")
                }

                Section {
                    Toggle("显示调试信息", isOn: $showsDebugInfo)
                        .tint(AppTheme.brandGreen)

                    if showsDebugInfo {
                        if let result = model.result {
                            NavigationLink("开发者 / 调试信息") {
                                DebugView(result: result)
                            }
                        } else {
                            Text("完成一次解析后可查看本次请求的脱敏调试信息。")
                                .font(.footnote)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }

                    Button("复制冷启动诊断日志", systemImage: "doc.on.doc") {
                        model.copyColdLaunchDiagnostics()
                    }

                    Button("清空冷启动诊断日志", systemImage: "trash", role: .destructive) {
                        model.clearColdLaunchDiagnostics()
                    }
                } header: {
                    Text("开发者")
                } footer: {
                    Text("诊断日志最多保留 100 条，只包含时间、Host、Hash、HTTP 状态和错误类型，不包含完整分享文案、URL 查询、Cookie 或 Token。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.pageBackground)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(AppTheme.brandGreen)
                }
            }
        }
    }
}
