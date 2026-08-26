import SwiftUI

struct ResultView: View {
    @ObservedObject var model: ExtractorViewModel

    var body: some View {
        List {
            if let result = model.result {
                Section("内容") {
                    LabeledContent("平台", value: result.platform.displayName)
                    LabeledContent("标题", value: result.title)
                    LabeledContent("作者", value: result.author ?? "当前解析数据未提供")
                    LabeledContent("图片", value: "\(result.images.count)")
                    LabeledContent("视频", value: "\(result.videos.count)")
                    LabeledContent("Live Photo 元数据", value: "\(result.livePhotos.count)")
                }
                if !result.images.isEmpty {
                    Section {
                        NavigationLink("图片预览与保存") { GalleryView(model: model) }
                    }
                }
                if !result.videos.isEmpty {
                    Section {
                        NavigationLink("视频播放与保存") { MediaVideoPlayerView(model: model) }
                    }
                }
                Section {
                    NavigationLink("Debug 信息") { DebugView(result: result) }
                }
            }
        }
        .navigationTitle("解析结果")
    }
}
