import AVKit
import SwiftUI

struct MediaVideoPlayerView: View {
    @ObservedObject var model: ExtractorViewModel

    var body: some View {
        if let result = model.result, result.videos.indices.contains(model.selectedVideoAssetIndex) {
            let video = result.videos[model.selectedVideoAssetIndex]
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Text(result.title.isEmpty ? "视频结果" : result.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(videoInfo(video))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(AppTheme.brandGreen)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.secondaryGreen)
                        .clipShape(Capsule())
                }

                if result.videos.count > 1 {
                    HStack {
                        Text("视频")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("视频", selection: Binding(
                            get: { model.selectedVideoAssetIndex },
                            set: { model.selectVideoAsset($0) }
                        )) {
                            ForEach(Array(result.videos.enumerated()), id: \.element.id) { index, _ in
                                Text("视频 \(index + 1) / \(result.videos.count)").tag(index)
                            }
                        }
                        .labelsHidden()
                        .disabled(model.isSaving)
                        .pickerStyle(.menu)
                        .tint(AppTheme.brandGreen)
                    }
                    .padding(.horizontal, 15)
                    .frame(minHeight: 50)
                    .background(AppTheme.insetBackground)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.insetRadius, style: .continuous))
                }

                if let player = model.player {
                    VideoPlayer(player: player)
                        .frame(minHeight: 260)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                        .onDisappear { player.pause() }
                } else {
                    ZStack {
                        Color.black
                        ProgressView("正在准备视频")
                            .tint(.white)
                            .foregroundStyle(.white)
                    }
                    .frame(minHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                }

                if video.variants.count > 1 {
                    HStack {
                        Text("清晰度")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("清晰度", selection: Binding(
                            get: { model.selectedVideoVariantIndex },
                            set: { model.selectVideoVariant($0) }
                        )) {
                            ForEach(Array(video.variants.enumerated()), id: \.element.id) { index, variant in
                                Text(variantLabel(variant, index: index)).tag(index)
                            }
                        }
                        .labelsHidden()
                        .disabled(model.isSaving)
                        .pickerStyle(.menu)
                        .tint(AppTheme.brandGreen)
                    }
                    .padding(.horizontal, 15)
                    .frame(minHeight: 50)
                    .background(AppTheme.insetBackground)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.insetRadius, style: .continuous))
                }

                if let progress = model.downloadProgress, model.isLoading {
                    VStack(alignment: .leading, spacing: 7) {
                        if let fraction = progress.fractionCompleted {
                            ProgressView(value: fraction)
                                .tint(AppTheme.brandGreen)
                        } else {
                            ProgressView()
                                .tint(AppTheme.brandGreen)
                        }
                        Text("正在下载候选 \(progress.candidateIndex + 1) / \(progress.candidateCount)")
                            .font(.footnote)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }

                HStack(spacing: 12) {
                    Button("复制链接") { model.copySelectedVideoURL() }
                        .buttonStyle(AppButtonStyle(variant: .secondary))
                    Button("保存视频") { model.saveVideo() }
                        .buttonStyle(AppButtonStyle(variant: .primary))
                }
                .disabled(model.isLoading)

                if model.isLoading {
                    Button("取消当前任务") { model.cancelActiveOperation() }
                        .buttonStyle(AppButtonStyle(variant: .destructive))
                }
            }
            .appCard()
            .onAppear { if model.player == nil { model.preparePlayer() } }
        }
    }

    private func variantLabel(_ variant: VideoVariant, index: Int) -> String {
        variant.quality ?? variant.codec ?? "候选 \(index + 1)"
    }

    private func videoInfo(_ video: VideoAsset) -> String {
        if let width = video.width, let height = video.height {
            return "\(width) × \(height)"
        }
        return "视频"
    }
}
