import Foundation

public actor ImageResolutionCache {
    private struct Entry: Sendable {
        var version: String
        var candidateURLs: [URL]
        var image: DownloadedImage
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private let capacity: Int
    private let maximumBytes: Int
    private var usedBytes = 0

    public init(capacity: Int = 3, maximumBytes: Int = 24 * 1024 * 1024) {
        self.capacity = max(1, capacity)
        self.maximumBytes = max(0, maximumBytes)
    }

    public func value(for asset: ImageAsset) -> DownloadedImage? {
        guard let entry = entries[asset.id], entry.version == asset.candidateVersion,
              entry.candidateURLs == asset.candidates.map(\.url) else {
            remove(asset.id)
            return nil
        }
        order.removeAll { $0 == asset.id }
        order.append(asset.id)
        return entry.image
    }

    public func insert(_ image: DownloadedImage, for asset: ImageAsset) {
        remove(asset.id)
        guard image.data.count <= maximumBytes else { return }
        while let oldest = order.first,
              order.count >= capacity || image.data.count > maximumBytes - usedBytes {
            remove(oldest)
        }
        entries[asset.id] = Entry(version: asset.candidateVersion, candidateURLs: asset.candidates.map(\.url), image: image)
        usedBytes += image.data.count
        order.append(asset.id)
    }

    private func remove(_ key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        usedBytes -= entry.image.data.count
        order.removeAll { $0 == key }
    }

    public func removeAll() {
        entries.removeAll()
        order.removeAll()
        usedBytes = 0
    }
}
