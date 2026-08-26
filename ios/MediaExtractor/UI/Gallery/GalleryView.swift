import SwiftUI

struct GalleryView: View {
    @ObservedObject var model: ExtractorViewModel

    var body: some View {
        VStack(spacing: 16) {
            Group {
                if let image = model.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView("加载当前图片")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let count = model.result?.images.count {
                Text("\(model.selectedImageIndex + 1) / \(count)")
                HStack {
                    Button("上一张") { model.selectImage(model.selectedImageIndex - 1) }
                        .disabled(model.selectedImageIndex == 0)
                    Button("下一张") { model.selectImage(model.selectedImageIndex + 1) }
                        .disabled(model.selectedImageIndex + 1 >= count)
                }
                HStack {
                    Button("保存当前") { model.saveCurrentImage() }
                    Button("保存全部") { model.saveAllImages() }
                }
            }
        }
        .padding()
        .navigationTitle("图片")
        .task(id: model.selectedImageIndex) { await model.loadSelectedPreview() }
    }
}
