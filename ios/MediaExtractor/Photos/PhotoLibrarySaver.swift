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

    public func saveImage(_ image: DownloadedImage, index: Int, creationDate: Date) async throws {
        try await requireAuthorization()
        let direct = try normalizer.normalize(image, index: index)
        defer { normalizer.cleanup(direct) }
        do {
            try await savePhotoFile(direct.fileURL, creationDate: creationDate)
        } catch {
            guard direct.actualUTI.lowercased() == "public.heic"
                    || direct.actualUTI.lowercased() == "public.heif" else { throw error }
            let fallback = try normalizer.normalize(image, index: index, forceJPEG: true)
            defer { normalizer.cleanup(fallback) }
            try await savePhotoFile(fallback.fileURL, creationDate: creationDate)
        }
    }

    private func savePhotoFile(_ fileURL: URL, creationDate: Date) async throws {
        try await performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = creationDate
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

    func requireAuthorization() async throws {
        try Task.checkCancellation()
        let state = await requestAddOnlyAuthorization()
        try Task.checkCancellation()
        guard state == .authorized || state == .limited else {
            throw MediaError.permissionDenied
        }
    }

    public func saveLivePhoto(_ plan: LivePhotoSaveRequest) async throws {
        try await requireAuthorization()
        try Task.checkCancellation()
        guard plan.resources.count == 2,
              plan.resources.filter({ $0.kind == .photo }).count == 1,
              plan.resources.filter({ $0.kind == .pairedVideo }).count == 1,
              plan.resources.allSatisfy({ FileManager.default.fileExists(atPath: $0.fileURL.path) }) else {
            throw LivePhotoError.pairedPhotoValidationFailed
        }
        try await performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = plan.creationDate
            for resource in plan.resources {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                options.originalFilename = resource.fileURL.lastPathComponent
                request.addResource(
                    with: resource.kind == .photo ? .photo : .pairedVideo,
                    fileURL: resource.fileURL, options: options
                )
            }
        }
    }

    private func performChanges(_ changes: @escaping @Sendable () -> Void) async throws {
        try Task.checkCancellation()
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
