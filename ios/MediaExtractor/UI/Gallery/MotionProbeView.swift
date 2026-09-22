#if DEBUG
import SwiftUI
import AVKit
import Combine

@MainActor
private final class MotionProbeModel: ObservableObject {
    @Published var status = "MOTION READY"
    @Published var detail = ""
    @Published var player: AVPlayer?
    private var file: MotionProbeResult?
    private var observation: AnyCancellable?
    private var closed = false
    private let environment: AppEnvironment
    private let result: MediaResult
    private let image: ImageAsset

    init(environment: AppEnvironment, result: MediaResult, image: ImageAsset) {
        self.environment = environment; self.result = result; self.image = image
    }

    func run() async {
        status = "MOTION DOWNLOADING"
        do {
            let original = result, selected = image, extractor = environment.extractor
            let downloaded = try await MotionProbe(client: environment.httpClient).download(
                candidates: image.motion?.candidates ?? [], platform: result.platform,
                refresh: {
                    let refreshed = try await extractor.extract(from: original.sourceURL.absoluteString)
                    return MotionRefreshMatching.candidates(for: selected, original: original, refreshed: refreshed)
                }
            )
            if Task.isCancelled || closed { downloaded.cleanup(); return }
            file = downloaded
            let info = downloaded.inspection
            detail = "sourceIndex=\(image.sourceIndex ?? image.index) · HTTP \(downloaded.httpStatus) · \(downloaded.byteCount) bytes\nvideoTracks=\(info.videoTrackCount) · audioTracks=\(info.audioTrackCount) · duration=\(String(format: "%.3f", info.duration))s\nmetadataRefreshed=\(downloaded.refreshed) · \(downloaded.candidate.sourceField)"
            status = "MOTION AVASSET OK — 等待播放"
            record(status)
            let item = AVPlayerItem(url: downloaded.fileURL)
            let player = AVPlayer(playerItem: item)
            self.player = player
            observation = item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self] state in
                if state == .failed { self?.status = "MOTION AVASSET FAILED"; self?.record("MOTION AVASSET FAILED") }
            }
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
            // Track/duration alone isn't playback proof: wait for the device player clock to advance.
            for _ in 0..<100 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if item.status == .failed { throw MediaError.mediaValidation("MOTION AVASSET FAILED") }
                if player.currentTime().seconds > min(0.1, info.duration / 2) {
                    status = "MOTION PLAYABLE"
                    record(status)
                    return
                }
            }
            status = "MOTION PLAYBACK UNCONFIRMED"
            record(status)
        } catch {
            if Task.isCancelled { return }
            status = MotionProbe.status(for: error)
            record(status)
        }
    }

    func confirmVisualAndAudio() { record("USER_CONFIRMED_PICTURE_AND_AUDIO"); status = "MOTION PLAYABLE — 已人工确认画面/声音" }

    private func record(_ value: String) {
        environment.diagnosticBuffer.record(.init(event: "motion_phase2", note:
            "platform=\(result.platform.rawValue),sourceIndex=\(image.sourceIndex ?? image.index),status=\(value),\(detail)"))
    }

    func cleanup() {
        closed = true
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
        observation?.cancel(); observation = nil
        file?.cleanup(); file = nil
    }
}

struct MotionProbeView: View {
    @StateObject private var model: MotionProbeModel
    @Environment(\.dismiss) private var dismiss
    init(environment: AppEnvironment, result: MediaResult, image: ImageAsset) {
        _model = StateObject(wrappedValue: MotionProbeModel(environment: environment, result: result, image: image))
    }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(model.status).font(.headline)
                Text(model.detail).font(.caption.monospaced()).textSelection(.enabled)
                if let player = model.player { VideoPlayer(player: player).frame(minHeight: 280) }
                Text("仅验证动轨，不合成 LIVE、不写入 Photos。请确认播放的是当前图片对应的动态内容；有声素材应能听见声音。")
                    .font(.footnote)
                Button("已确认画面对应，声音符合原素材") { model.confirmVisualAndAudio() }
                    .disabled(!model.status.hasPrefix("MOTION PLAYABLE"))
                Spacer()
            }
            .padding()
            .navigationTitle("测试动轨 · Debug")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
        }
        .task { await model.run() }
        .onDisappear { model.cleanup() }
    }
}
#endif
