import SwiftUI

struct GalleryView: View {
    @ObservedObject var model: ExtractorViewModel

    var body: some View {
        if let result = model.result, !result.images.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Text(result.title.isEmpty ? "图片结果" : result.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(model.isSelectedImageLivePhoto
                         ? "LIVE · \(model.selectedImageIndex + 1) / \(result.images.count)"
                         : "\(model.selectedImageIndex + 1) / \(result.images.count)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.brandGreen)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.secondaryGreen)
                        .clipShape(Capsule())
                }

                preview

                if result.images.count > 1 {
                    imageNavigation(count: result.images.count)
                }

                previewStatus

                HStack(spacing: 10) {
                    Button("复制链接") { model.copyCurrentImageURL() }
                        .buttonStyle(AppActionButtonStyle(kind: .secondary))
                    Button(model.isSelectedImageLivePhoto ? "保存实况 \(model.selectedImageIndex + 1)" : "保存图 \(model.selectedImageIndex + 1)") { model.saveCurrentImage() }
                        .buttonStyle(AppActionButtonStyle(kind: .primary))
                    Button("保存全部") { model.saveAllImages() }
                        .buttonStyle(AppActionButtonStyle(kind: .secondary))
                }
                .disabled(model.isLoading)
            }
            .appCard()
            .task(id: model.selectedImageIndex) {
                await model.loadSelectedPreview()
            }
        }
    }

    private var preview: some View {
        ZStack {
            Color.black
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
                .foregroundStyle(.white.opacity(0.86))
            } else {
                VStack(spacing: 11) {
                    ProgressView()
                        .tint(.white)
                    Text("正在载入低清预览")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(0.78, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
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
            .buttonStyle(AppActionButtonStyle(kind: .neutral))
            .disabled(model.selectedImageIndex == 0 || model.isLoading)

            Button {
                model.selectImage(model.selectedImageIndex + 1)
            } label: {
                Label("下一张", systemImage: "chevron.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AppActionButtonStyle(kind: .neutral))
            .disabled(model.selectedImageIndex + 1 >= count || model.isLoading)
        }
    }

    private var previewStatus: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: model.previewErrorMessage == nil ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(model.previewErrorMessage == nil ? AppTheme.brandGreen : .red)
            Text(model.previewErrorMessage ?? model.previewStatusText)
                .font(.footnote)
                .foregroundStyle(AppTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
