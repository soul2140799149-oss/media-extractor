import SwiftUI

struct GalleryView: View {
    @ObservedObject var model: ExtractorViewModel
#if DEBUG
    @State private var motionTestImage: ImageAsset?
    @State private var diagnosticExportURL: URL?
    @State private var diagnosticRevision = 0
#endif

    var body: some View {
        if let result = model.result, !result.images.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Text(result.title.isEmpty ? "图片结果" : result.title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(model.selectedImageIndex + 1) / \(result.images.count)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.brandGreen)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.secondaryGreen)
                        .clipShape(Capsule())
                }

                preview

                if model.isDetectingMotion {
                    Text("图片已就绪，正在单独检测实况…")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
                if let reason = result.metadata["motion_stopReason"] {
                    Text(reason == "ACCESS_RESTRICTED" ? "实况检测：网页要求验证，未取得动轨。" : "实况检测：网页未提供作品数据，已停止等待。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }

                #if DEBUG
                if result.images.indices.contains(model.selectedImageIndex) {
                    let image = result.images[model.selectedImageIndex]
                    let probe = LiveDebugStore.shared.probeStatus(workID: LiveDebugStore.workID(result), index: image.sourceIndex ?? image.index)
                    Text("\(result.platform == .douyin ? "DY" : "XHS") image[\(image.sourceIndex ?? image.index)] · " + (image.motionURL != nil ? "LIVE / MOTION FOUND" : (image.isLiveCandidate ? "LIVE? / MOTION MISSING" : (result.platform == .douyin ? "LIVE 未确认 / MOTION MISSING" : "STATIC"))) + "\n" + probe)
                        .font(.caption.monospaced()).id(diagnosticRevision)
                }
                Button(result.platform == .douyin ? "导出抖音诊断" : "导出小红书诊断") {
                    diagnosticExportURL = try? LiveDebugStore.shared.export(result)
                }
                if let diagnosticExportURL { ShareLink("分享诊断文件", item: diagnosticExportURL) }
                if result.platform == .douyin, result.images.contains(where: { $0.motionURL == nil }) {
                    Button("重新检测实况（不重新提取图片）") { model.retryMotionDetection() }
                        .disabled(model.isDetectingMotion || model.isLoading)
                }
                #endif

                if result.images.indices.contains(model.selectedImageIndex),
                   result.images[model.selectedImageIndex].motionURL != nil {
                    Label("实况动轨已找到 · 保存为 LIVE", systemImage: "livephoto")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brandGreen)
                    #if DEBUG
                    Button("测试动轨") { motionTestImage = result.images[model.selectedImageIndex] }
                        .buttonStyle(AppButtonStyle(variant: .secondary))
                        .disabled(model.isLoading)
                    #endif
                }

                if result.images.count > 1 {
                    imageNavigation(count: result.images.count)
                }

                previewStatus

                HStack(spacing: 10) {
                    Button("复制链接") { model.copyCurrentImageURL() }
                        .buttonStyle(AppButtonStyle(variant: .secondary))
                        .accessibilityLabel("复制当前图片链接")
                    Button(currentHasMotion ? "保存实况 \(model.selectedImageIndex + 1)" : "保存图 \(model.selectedImageIndex + 1)") { model.saveCurrentImage() }
                        .buttonStyle(AppButtonStyle(variant: .primary))
                        .accessibilityLabel("保存当前图片")
                    Button("保存全部") { model.saveAllImages() }
                        .buttonStyle(AppButtonStyle(variant: .accentSecondary))
                        .accessibilityLabel("保存全部")
                }
                .disabled(model.isLoading)
            }
            .appCard()
            #if DEBUG
            .sheet(item: $motionTestImage) { image in
                MotionProbeView(environment: model.environment, result: result, image: image)
            }
            .onReceive(NotificationCenter.default.publisher(for: .liveDebugChanged).receive(on: DispatchQueue.main)) { _ in diagnosticRevision += 1 }
            #endif
            .task(id: model.selectedImageIndex) {
                await model.loadSelectedPreview()
            }
        }
    }

    private var currentHasMotion: Bool {
        guard let images = model.result?.images, images.indices.contains(model.selectedImageIndex) else { return false }
        return images[model.selectedImageIndex].motionURL != nil
    }

    private var preview: some View {
        ZStack {
            AppTheme.insetBackground
            if let image = model.previewImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.previewErrorMessage != nil {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 34))
                    Text("暂时无法显示预览")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color(uiColor: .systemOrange))
            } else {
                VStack(spacing: 11) {
                    ProgressView()
                        .tint(AppTheme.brandGreen)
                    Text("正在载入低清预览")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(0.78, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(AppTheme.separator.opacity(0.35), lineWidth: 0.5)
        }
        .accessibilityLabel("当前图片预览")
    }

    private func imageNavigation(count: Int) -> some View {
        HStack(spacing: 12) {
            Button {
                model.selectImage(model.selectedImageIndex - 1)
            } label: {
                Label("上一张", systemImage: "chevron.left")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AppButtonStyle(variant: .secondary))
            .disabled(model.selectedImageIndex == 0 || model.isLoading)
            .accessibilityLabel("上一张")

            Button {
                model.selectImage(model.selectedImageIndex + 1)
            } label: {
                Label("下一张", systemImage: "chevron.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AppButtonStyle(variant: .secondary))
            .disabled(model.selectedImageIndex + 1 >= count || model.isLoading)
            .accessibilityLabel("下一张")
        }
    }

    private var previewStatus: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: model.previewErrorMessage == nil ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(model.previewErrorMessage == nil ? AppTheme.brandGreen : Color(uiColor: .systemOrange))
            Text(model.previewErrorMessage ?? model.previewStatusText)
                .font(.footnote)
                .foregroundStyle(AppTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
