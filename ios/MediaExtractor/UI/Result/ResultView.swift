import SwiftUI

struct ResultView: View {
    @ObservedObject var model: ExtractorViewModel
    @State private var selectedTab: ResultTab = .media

    var body: some View {
        if let result = model.result {
            VStack(spacing: 16) {
                tabBar(for: result)

                switch selectedTab {
                case .media:
                    mediaContent(for: result)
                case .details:
                    detailsContent(for: result)
                }
            }
        }
    }

    private func tabBar(for result: MediaResult) -> some View {
        HStack(spacing: 0) {
            ResultTabButton(
                title: result.images.isEmpty && !result.videos.isEmpty ? "视频" : "图片",
                selected: selectedTab == .media
            ) {
                selectedTab = .media
            }
            ResultTabButton(title: "标题", selected: selectedTab == .details) {
                selectedTab = .details
            }
        }
        .padding(.horizontal, 8)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.black.opacity(0.04), radius: 10, x: 0, y: 3)
    }

    @ViewBuilder
    private func mediaContent(for result: MediaResult) -> some View {
        if !result.images.isEmpty {
            GalleryView(model: model)
        }
        if !result.videos.isEmpty {
            MediaVideoPlayerView(model: model)
        }
        if result.images.isEmpty, result.videos.isEmpty {
            Text("当前结果没有可显示的图片或视频。")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
                .frame(maxWidth: .infinity)
                .appCard()
        }
    }

    private func detailsContent(for result: MediaResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DetailBlock(label: "标题", value: result.title.isEmpty ? "当前解析数据未提供" : result.title)
            if let author = result.author, !author.isEmpty {
                DetailBlock(label: "作者", value: author)
            }
            HStack(spacing: 12) {
                DetailBlock(label: "平台", value: result.platform.displayName)
                DetailBlock(label: "媒体", value: mediaCountText(result))
            }
            DetailBlock(label: "原始 URL", value: displayURL(result.sourceURL), usesMonospacedFont: true)
            DetailBlock(label: "解析后 URL", value: displayURL(result.resolvedURL), usesMonospacedFont: true)
        }
        .appCard()
    }

    private func mediaCountText(_ result: MediaResult) -> String {
        if !result.images.isEmpty, !result.videos.isEmpty {
            return "\(result.images.count) 图 · \(result.videos.count) 视频"
        }
        if !result.images.isEmpty { return "\(result.images.count) 张图片" }
        if !result.videos.isEmpty { return "\(result.videos.count) 个视频" }
        return "无"
    }

    private func displayURL(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        return components?.url?.absoluteString ?? "invalid-url"
    }
}

private enum ResultTab {
    case media
    case details
}

private struct ResultTabButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Text(title)
                    .font(.headline.weight(selected ? .bold : .semibold))
                    .foregroundStyle(selected ? AppTheme.brandGreen : AppTheme.secondaryText)
                Capsule()
                    .fill(selected ? AppTheme.brandGreen : Color.clear)
                    .frame(height: 4)
            }
            .padding(.top, 14)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

private struct DetailBlock: View {
    let label: String
    let value: String
    var usesMonospacedFont = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(usesMonospacedFont ? .caption.monospaced() : .body.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.insetBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.insetRadius, style: .continuous))
    }
}
