#if DEBUG
import SwiftUI

@MainActor
private func previewXHSResult() -> MediaResult {
    let source = URL(string: "https://www.xiaohongshu.com/explore/preview")!
    let images = (0..<5).map { index in
        let url = URL(string: "https://sns-img-bd.xhscdn.com/notes_pre_post/preview-\(index)")!
        return ImageAsset(
            index: index,
            candidates: [ImageCandidate(
                url: url,
                priority: 0,
                headers: [:],
                sourceField: "identity.notesPrePost.sns-img-bd",
                isOriginal: true,
                watermarkRisk: .cleanPreferred,
                sourceTrust: .originalStrong,
                provenance: .xhsGeneratedSNS,
                platform: .xiaohongshu
            )],
            sourceArray: "note.imageList",
            resourcePath: "notes_pre_post/preview-\(index)",
            resourceIdentityClass: .notesPrePost,
            candidateVersion: "7",
            resolutionState: .resolvedOriginal
        )
    }
    return MediaResult(
        platform: .xiaohongshu,
        sourceURL: source,
        resolvedURL: source,
        contentType: .image,
        title: "五张图片的深浅色结果预览",
        images: images
    )
}

#Preview("Result Image Light") {
    ScrollView {
        ResultView(model: .preview(result: previewXHSResult()))
            .padding()
    }
    .background(AppTheme.pageBackground)
    .preferredColorScheme(.light)
}

#Preview("Result Image Dark") {
    ScrollView {
        ResultView(model: .preview(result: previewXHSResult()))
            .padding()
    }
    .background(AppTheme.pageBackground)
    .preferredColorScheme(.dark)
}

#endif
