import Foundation

public actor ImageResolutionCache {
    private struct Entry: Sendable {
        var version: String
        var image: DownloadedImage
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public func value(for asset: ImageAsset) -> DownloadedImage? {
        guard let entry = entries[asset.id], entry.version == asset.candidateVersion else {
            entries.removeValue(forKey: asset.id)
            return nil
        }
        return entry.image
    }

    public func insert(_ image: DownloadedImage, for asset: ImageAsset) {
        entries[asset.id] = Entry(version: asset.candidateVersion, image: image)
    }

    public func removeAll() {
        entries.removeAll()
    }
}
