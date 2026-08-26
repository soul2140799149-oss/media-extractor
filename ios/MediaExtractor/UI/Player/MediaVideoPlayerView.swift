import AVKit
import SwiftUI

struct MediaVideoPlayerView: View {
    @ObservedObject var model: ExtractorViewModel

    var body: some View {
        VStack(spacing: 16) {
            if let player = model.player {
                VideoPlayer(player: player)
                    .frame(minHeight: 260)
                    .onDisappear { player.pause() }
            }
            if let variants = model.result?.videos.first?.variants, !variants.isEmpty {
                Picker("清晰度", selection: Binding(
                    get: { model.selectedVideoVariantIndex },
                    set: { model.selectVideoVariant($0) }
                )) {
                    ForEach(Array(variants.enumerated()), id: \.element.id) { index, variant in
                        Text(variant.quality ?? variant.codec ?? "候选 \(index + 1)").tag(index)
                    }
                }
                .pickerStyle(.menu)
            }
            if let progress = model.downloadProgress {
                if let fraction = progress.fractionCompleted {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                }
                Text("候选 \(progress.candidateIndex + 1) / \(progress.candidateCount)")
            }
            Button("保存视频") { model.saveVideo() }
            if model.isLoading {
                Button("取消") { model.cancelActiveOperation() }
            }
        }
        .padding()
        .navigationTitle("视频")
        .onAppear { model.preparePlayer() }
    }
}
