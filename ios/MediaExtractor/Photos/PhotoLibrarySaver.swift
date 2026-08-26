import Foundation
@preconcurrency import Photos

public actor PhotoLibrarySaver: PhotoLibrarySaving {
    public init() {}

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
        try await performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = Self.imageFilename(image, index: index)
            request.addResource(with: .photo, data: image.data, options: options)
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
                    continuation.resume(throwing: error ?? MediaError.photoSaveFailed("PhotoKit 未确认保存成功。"))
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

    private static func imageFilename(_ image: DownloadedImage, index: Int) -> String {
        let extensionName: String
        switch image.contentType?.lowercased() {
        case "image/jpeg": extensionName = "jpg"
        case "image/png": extensionName = "png"
        case "image/webp": extensionName = "webp"
        case "image/heic": extensionName = "heic"
        case "image/heif": extensionName = "heif"
        case "image/avif": extensionName = "avif"
        default:
            let observed = image.sourceURL.pathExtension.lowercased()
            extensionName = observed.isEmpty ? "image" : observed
        }
        return "MediaExtractor-\(index + 1).\(extensionName)"
    }
}
