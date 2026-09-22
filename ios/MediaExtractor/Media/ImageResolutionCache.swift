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

    public init(capacity: Int = 3) { self.capacity = max(1, capacity) }

    public func value(for asset: ImageAsset) -> DownloadedImage? {
        guard let entry = entries[asset.id], entry.version == asset.candidateVersion,
              entry.candidateURLs == asset.candidates.map(\.url) else {
            entries.removeValue(forKey: asset.id)
            order.removeAll { $0 == asset.id }
            return nil
        }
        return entry.image
    }

    public func insert(_ image: DownloadedImage, for asset: ImageAsset) {
        entries[asset.id] = Entry(version: asset.candidateVersion, candidateURLs: asset.candidates.map(\.url), image: image)
        order.removeAll { $0 == asset.id }
        order.append(asset.id)
        while order.count > capacity { entries.removeValue(forKey: order.removeFirst()) }
    }

    public func removeAll() {
        entries.removeAll()
        order.removeAll()
    }
}
