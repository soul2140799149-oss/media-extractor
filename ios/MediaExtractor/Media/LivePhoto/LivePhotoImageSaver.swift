import Foundation
import ImageIO

public actor LivePhotoImageSaver {
    private let downloader: VideoDownloader
    private let assembler: any LivePhotoAssembling
    private let library: any PhotoLibrarySaving
    private let diagnostics: ColdLaunchDiagnosticBuffer?

    public init(downloader: VideoDownloader, assembler: any LivePhotoAssembling = LivePhotoAssembler(),
                library: any PhotoLibrarySaving, diagnostics: ColdLaunchDiagnosticBuffer? = nil) {
        self.downloader = downloader
        self.assembler = assembler
        self.library = library
        self.diagnostics = diagnostics
        LivePhotoWorkspace.cleanupStale()
    }

    public func save(image: DownloadedImage, asset: ImageAsset, platform: Platform,
                     creationDate: Date, requestID: String?, allowLivePhoto: Bool = true) async throws -> LivePhotoSaveOutcome {
        guard allowLivePhoto, LivePhotoRollout.allowsAssembly else {
            try Task.checkCancellation()
            try await library.saveImage(image, index: asset.index, creationDate: creationDate)
            record("staticSave_liveDisabled", asset: asset, platform: platform)
            return .stillSaved
        }
        let candidates = asset.motion?.candidates ?? []
        record("stillDownloadSuccess", asset: asset, platform: platform)
        return try await LivePhotoSaveFallback.save(hasMotion: !candidates.isEmpty) {
            let directory = try LivePhotoWorkspace.create()
            defer { LivePhotoWorkspace.cleanup(directory) }
            let still = directory.appendingPathComponent("source-image")
            try image.data.write(to: still, options: .atomic)
            do {
                let safe = VideoCandidatePolicy.saveable(candidates, platform: platform).filter {
                    $0.url.pathExtension.lowercased() != "m3u8"
                }
                // Validate and assemble inside candidate resolution so an unplayable first
                // mirror can fall through. PhotoKit is called only once, after a valid pair.
                let resolution = try await MediaCandidateResolver().resolve(safe) { candidate, _ in
                    let downloaded = try await self.downloader.download(
                        variants: [candidate], platform: platform, requestID: requestID,
                        maximumBytes: 200 * 1024 * 1024
                    ).value.fileURL
                    defer { try? FileManager.default.removeItem(at: downloaded) }
                    return try await self.assembler.assemble(stillImageURL: still, motionVideoURL: downloaded)
                }
                let pair = resolution.value
                defer { LivePhotoWorkspace.cleanup(pair.temporaryDirectory) }
                self.record("motionDownloadSuccess", asset: asset, platform: platform)
                self.record("imageMetadataSuccess", asset: asset, platform: platform,
                            note: Self.imageWriteSummary(source: still, output: pair.photoURL))
                self.record("videoMetadataSuccess", asset: asset, platform: platform, note: "compressed_passthrough_audio_optional")
                try Task.checkCancellation()
                try await self.library.saveLivePhoto(.init(pair: pair, creationDate: creationDate))
                self.record("photoKitLiveSaveSuccess", asset: asset, platform: platform)
            } catch {
                self.record("liveSaveFailed", asset: asset, platform: platform, note: String(describing: type(of: error)))
                throw error
            }
        } still: {
            try Task.checkCancellation()
            try await self.library.saveImage(image, index: asset.index, creationDate: creationDate)
            self.record(candidates.isEmpty ? "staticSaveSuccess" : "fallbackStillSaveSuccess", asset: asset, platform: platform)
        }
    }

    private func record(_ event: String, asset: ImageAsset, platform: Platform, note: String = "") {
        diagnostics?.record(.init(event: "live_" + event,
            note: "platform=\(platform.rawValue),sourceIndex=\(asset.sourceIndex ?? asset.index),hasMotion=\(asset.motion != nil),motionCandidateCount=\(asset.motion?.candidates.count ?? 0),\(note)"))
    }

    private static func imageWriteSummary(source: URL, output: URL) -> String {
        func type(_ url: URL) -> String {
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil) else { return "unknown" }
            return CGImageSourceGetType(image) as String? ?? "unknown"
        }
        let inputType = type(source), outputType = type(output)
        return "sourceUTI=\(inputType),outputUTI=\(outputType),formatConverted=\(inputType != outputType),ImageIO_quality=1.0"
    }
}
