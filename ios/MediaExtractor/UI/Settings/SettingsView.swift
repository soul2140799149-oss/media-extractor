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
                    LabeledContent("支持平台", value: "抖音、小红书")
                    LabeledContent("运行方式", value: "iPhone 本机")
                }

                Section {
                    Toggle("打开 App 时读取剪贴板", isOn: $autoClipboardRead)
                        .tint(AppTheme.brandGreen)
                } footer: {
                    Text("检测到抖音或小红书分享内容时自动填入输入框。iOS 可能在首次读取其它 App 的剪贴板时请求授权。")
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
                } header: {
                    Text("开发者")
                } footer: {
                    Text("默认关闭。不会显示完整 Cookie、Token、内部 Header 或原始 JSON。")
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
