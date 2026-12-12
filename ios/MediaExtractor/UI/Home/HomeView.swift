import SwiftUI

struct HomeView: View {
    @StateObject private var model: ExtractorViewModel
    @State private var showsSettings = false
    @AppStorage("showDebugInfo") private var showsDebugInfo = false
    @AppStorage("autoClipboardRead") private var autoClipboardRead = true
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var inputIsFocused: Bool

    init(environment: AppEnvironment) {
        _model = StateObject(wrappedValue: ExtractorViewModel(environment: environment))
    }

    init(previewModel: ExtractorViewModel) {
        _model = StateObject(wrappedValue: previewModel)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 18) {
                    header
                    inputCard
                    statusCard

                    if let error = model.errorMessage {
                        errorCard(error)
                    }

                    if model.result != nil {
                        ResultView(model: model)
                    }
                }
                .padding(.horizontal, 21)
                .padding(.top, 18)
                .padding(.bottom, 42)
                .safeAreaPadding(.bottom, 12)
            }
            .background(AppTheme.pageBackground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .bottom) {
                if let message = model.toastMessage {
                    ToastView(message: message)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
                        .allowsHitTesting(false)
                }
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView(
                    model: model,
                    showsDebugInfo: $showsDebugInfo,
                    autoClipboardRead: $autoClipboardRead,
                    appVersion: appVersion
                )
            }
            .sheet(isPresented: $model.showsWebFallback) {
                if let url = model.fallbackURL {
                    WebFallbackView(url: url) { snapshot in
                        model.applyWebSnapshot(snapshot)
                    }
                }
            }
        }
        .onAppear {
            model.updateSceneActivity(
                isActive: scenePhase == .active,
                phaseName: scenePhase.diagnosticName,
                autoEnabled: autoClipboardRead,
                isEditorFocused: inputIsFocused
            )
            model.noteLifecycleEvent("view_appear")
        }
        .onChange(of: scenePhase) { _, phase in
            model.updateSceneActivity(
                isActive: phase == .active,
                phaseName: phase.diagnosticName,
                autoEnabled: autoClipboardRead,
                isEditorFocused: inputIsFocused
            )
            model.noteLifecycleEvent("scene_\(phase.diagnosticName)")
        }
        .onChange(of: autoClipboardRead) { _, enabled in
            model.clipboardChanged(autoEnabled: enabled, isEditorFocused: inputIsFocused)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            guard autoClipboardRead else { return }
            model.clipboardChanged(autoEnabled: autoClipboardRead, isEditorFocused: inputIsFocused)
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                brandTitle
                Spacer(minLength: 8)
                headerActions
            }

            VStack(alignment: .leading, spacing: 14) {
                brandTitle
                headerActions
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var brandTitle: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("媒体提取器 Pro")
                .font(.system(size: 31, weight: .bold, design: .rounded))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
            Text("v\(appVersion)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.brandGreen)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(AppTheme.secondaryGreen)
                .clipShape(Capsule())
        }
    }

    private var headerActions: some View {
        HStack(spacing: 9) {
            HeaderActionButton(title: "设置", systemImage: "gearshape") {
                showsSettings = true
            }
            HeaderActionButton(title: "关闭", systemImage: "xmark") {
                inputIsFocused = false
                model.closeCurrentContent()
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("分享链接或完整分享文案")
                .font(.title3.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)

            ZStack(alignment: .topLeading) {
                if model.sourceText.isEmpty {
                    Text("粘贴抖音或小红书分享内容")
                        .font(.body)
                        .foregroundStyle(AppTheme.secondaryText)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 17)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $model.sourceText)
                    .font(.body)
                    .focused($inputIsFocused)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(minHeight: 148)
                    .background(Color.clear)
                    .onChange(of: model.sourceText) { _, _ in model.sourceInputChanged() }
            }
            .background(AppTheme.insetBackground)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

            HStack {
                Label("支持整段分享文案", systemImage: "text.quote")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
                SystemPasteButton { text in
                    model.applyExplicitPaste(text)
                    inputIsFocused = false
                }
                .disabled(model.isSaving)
            }

            HStack(spacing: 12) {
                Button("清空链接") {
                    inputIsFocused = false
                    model.clearSource()
                }
                .buttonStyle(AppButtonStyle(variant: .secondary))
                .disabled(model.sourceText.isEmpty && model.result == nil && !model.isLoading)

                Button(
                    model.isWaitingForInternalRetry
                        ? "立即手动提取"
                        : (model.isSaving ? "正在保存…" : (model.isLoading ? "正在提取…" : "开始提取"))
                ) {
                    inputIsFocused = false
                    model.startExtraction()
                }
                .buttonStyle(AppButtonStyle(variant: .primary))
                .disabled(
                    (model.isLoading && !model.canInterruptExtraction)
                    || model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            if model.isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(AppTheme.brandGreen)
                    Text(model.statusMessage ?? "正在处理")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("取消") { model.cancelActiveOperation() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .systemRed))
                }
                .padding(.top, 2)
            }
        }
        .appCard()
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("当前状态")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
                if let status = model.statusMessage, !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(2)
                }
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 12
            ) {
                StatusTile(label: "平台", value: model.platformStatusText)
                StatusTile(label: "阶段", value: model.phaseText)
                StatusTile(label: "耗时", value: model.elapsedStatusText)
                StatusTile(label: "媒体", value: model.mediaStatusText)
            }
        }
        .appCard()
    }

    private func errorCard(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Color(uiColor: .systemRed))
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
            }
            if model.result == nil, model.fallbackURL != nil, model.detectedPlatform != nil {
                Button("打开网页继续尝试") { model.showsWebFallback = true }
                    .buttonStyle(AppButtonStyle(variant: .secondary))
                    .accessibilityLabel("打开网页")
            }
        }
        .appCard()
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
}

private extension ScenePhase {
    var diagnosticName: String {
        switch self {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
}

private struct HeaderActionButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .padding(.horizontal, 13)
                .frame(minHeight: 42)
                .background(AppTheme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 3)
        }
        .buttonStyle(.plain)
    }
}
