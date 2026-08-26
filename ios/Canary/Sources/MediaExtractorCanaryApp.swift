import CanarySupport
import SwiftUI

@main
struct MediaExtractorCanaryApp: App {
    @StateObject private var model = CanaryViewModel()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List {
                    Section {
                        Text("只验证 LiveContainer JIT-less 所需的原生联网、WebKit、下载和 Photos 能力。它不是正式媒体提取器。")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        Button {
                            model.runAutomaticChecks()
                        } label: {
                            HStack {
                                if model.isRunning {
                                    ProgressView()
                                }
                                Text(model.isRunning ? "正在测试" : "运行自动测试")
                            }
                        }
                        .disabled(model.isRunning)
                    }

                    Section("结果") {
                        ForEach(model.checklist.checks) { check in
                            CanaryCheckRow(check: check)
                        }
                    }

                    Section("WebKit 实测页面") {
                        CanaryWebView(model: model)
                            .frame(minHeight: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    Section("注意") {
                        Text("Photos 测试会申请 add-only 权限，并在系统照片中留下 1 张 Canary 图片和 1 个约 1 秒的 Canary 视频。拒绝权限应显示失败，不应崩溃。")
                            .font(.footnote)
                    }
                }
                .navigationTitle("Capability Canary")
            }
        }
    }
}

private struct CanaryCheckRow: View {
    let check: CanaryCheck

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(check.id.title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(detailColor)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch check.status {
        case .pending:
            Image(systemName: "circle").foregroundStyle(.secondary)
        case .running:
            ProgressView()
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .needsDevice:
            Image(systemName: "iphone.gen3.radiowaves.left.and.right").foregroundStyle(.orange)
        }
    }

    private var detail: String {
        switch check.status {
        case .pending: "待测试"
        case .running: "测试中"
        case let .passed(message), let .failed(message), let .needsDevice(message): message
        }
    }

    private var detailColor: Color {
        switch check.status {
        case .failed: .red
        case .needsDevice: .orange
        default: .secondary
        }
    }
}
