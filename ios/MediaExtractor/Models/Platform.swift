import Foundation

public enum Platform: String, Codable, CaseIterable, Hashable, Sendable {
    case douyin
    case xiaohongshu
    case twitter

    public var displayName: String {
        switch self {
        case .douyin: "抖音"
        case .xiaohongshu: "小红书"
        case .twitter: "X / Twitter"
        }
    }
}
