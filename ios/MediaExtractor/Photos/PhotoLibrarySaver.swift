import Foundation
@preconcurrency import Photos

public actor PhotoLibrarySaver: PhotoLibrarySaving {
    private let normalizer: PhotoSaveNormalizer

    public init(normalizer: PhotoSaveNormalizer = .init()) {
        self.normalizer = normalizer
    }

    public func authorizationState() async -> PhotoAuthorizationState {
        Self.mapAuthorization(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    public func requestAddOnlyAuthorization() async -> PhotoAuthorizationState {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard current == .notDetermined else { return Self.mapAuthorization(current) }
        let status = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
        return Self.mapAuthorization(status)
    }

    public func saveImage(_ image: DownloadedImage, index: Int) async throws {
        try await requireAuthorization()
        let direct = try normalizer.normalize(image, index: index)
        defer { normalizer.cleanup(direct) }
        do {
            try await savePhotoFile(direct.fileURL)
        } catch {
            guard direct.actualUTI.lowercased() == "public.heic"
                    || direct.actualUTI.lowercased() == "public.heif" else { throw error }
            let fallback = try normalizer.normalize(image, index: index, forceJPEG: true)
            defer { normalizer.cleanup(fallback) }
            try await savePhotoFile(fallback.fileURL)
        }
    }

    private func savePhotoFile(_ fileURL: URL) async throws {
        try await performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = fileURL.lastPathComponent
            request.addResource(with: .photo, fileURL: fileURL, options: options)
        }
    }

    public func saveVideo(_ video: DownloadedVideo) async throws {
        try await requireAuthorization()
        guard FileManager.default.fileExists(atPath: video.fileURL.path) else {
            throw MediaError.videoSaveFailed("待保存的视频临时文件不存在。")
        }
        try await performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = video.fileURL.lastPathComponent
            request.addResource(with: .video, fileURL: video.fileURL, options: options)
        }
    }

    public func saveLivePhoto(_ resources: PairedLivePhotoResources) async throws -> String? {
        try await requireAuthorization()
        guard FileManager.default.fileExists(atPath: resources.pairedPhotoURL.path),
              FileManager.default.fileExists(atPath: resources.pairedVideoURL.path)
        else { throw MediaError.livePhotoPairMissing }
        let identifier = PhotoIdentifierBox()
        try await performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.originalFilename = "MediaExtractor-Live.jpg"
            let videoOptions = PHAssetResourceCreationOptions()
            videoOptions.originalFilename = "MediaExtractor-Live.mov"
            request.addResource(with: .photo, fileURL: resources.pairedPhotoURL, options: photoOptions)
            request.addResource(with: .pairedVideo, fileURL: resources.pairedVideoURL, options: videoOptions)
            identifier.value = request.placeholderForCreatedAsset?.localIdentifier
        }
        guard let value = identifier.value, !value.isEmpty else {
            throw MediaError.photoSaveFailed("PhotoKit 已完成写入，但没有返回 Live Photo 资产标识。")
        }
        return value
    }

    private func requireAuthorization() async throws {
        let state = await requestAddOnlyAuthorization()
        guard state == .authorized || state == .limited else {
            throw MediaError.permissionDenied
        }
    }

    private func performChanges(_ changes: @escaping @Sendable () -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges(changes) { success, error in
                if success {
                    continuation.resume()
                } else {
                    if let error = error as NSError? {
                        continuation.resume(throwing: MediaError.photoSaveFailed(
                            "PhotoKit \(error.domain)(\(error.code))：\(error.localizedDescription)"
                        ))
                    } else {
                        continuation.resume(throwing: MediaError.photoSaveFailed("PhotoKit 未确认保存成功。"))
                    }
                }
            }
        }
    }

    private static func mapAuthorization(_ status: PHAuthorizationStatus) -> PhotoAuthorizationState {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        case .limited: .limited
        @unknown default: .denied
        }
    }

}

private final class PhotoIdentifierBox: @unchecked Sendable {
    var value: String?
}
