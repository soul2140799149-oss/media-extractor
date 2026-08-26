import Foundation
import Testing
@testable import MediaExtractorKit

@Test(arguments: [
    ("https://v.douyin.com/abc/", Platform.douyin),
    ("https://www.douyin.com/video/1", Platform.douyin),
    ("https://xhslink.cn/o/abc", Platform.xiaohongshu),
    ("https://www.rednote.com/explore/abc", Platform.xiaohongshu),
    ("https://x.com/example/status/123", Platform.twitter),
])
func identifiesStrictPlatformHosts(value: (String, Platform)) throws {
    #expect(try PlatformRouter().identify(URL(string: value.0)!) == value.1)
}

@Test(arguments: [
    "https://douyin.com.attacker.example/a",
    "https://evilxiaohongshu.com/explore/1",
    "https://xiaohongshu.com.evil.example/explore/1",
])
func rejectsLookalikeHosts(value: String) {
    #expect(throws: MediaError.self) {
        try PlatformRouter().identify(URL(string: value)!)
    }
}

@Test func validatesTwitterStatusPath() throws {
    let policy = URLSafetyPolicy()
    _ = try policy.validate(URL(string: "https://x.com/example/status/123456")!, purpose: .page, platform: .twitter)
    #expect(throws: MediaError.self) {
        try policy.validate(URL(string: "https://x.com/example")!, purpose: .page, platform: .twitter)
    }
}
