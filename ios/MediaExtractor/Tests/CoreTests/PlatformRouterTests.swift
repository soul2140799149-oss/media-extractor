import Foundation
import Testing
@testable import MediaExtractorKit

@Test("PLATFORM-01 Douyin URL routes to Douyin")
func platform01RoutesDouyin() throws {
    #expect(try PlatformRouter().identify(URL(string: "https://v.douyin.com/abc/")!) == .douyin)
    #expect(try PlatformRouter().identify(URL(string: "https://www.douyin.com/video/1")!) == .douyin)
}

@Test("PLATFORM-02 Xiaohongshu URL routes to Xiaohongshu")
func platform02RoutesXiaohongshu() throws {
    #expect(try PlatformRouter().identify(URL(string: "https://xhslink.cn/o/abc")!) == .xiaohongshu)
    #expect(try PlatformRouter().identify(URL(string: "https://www.rednote.com/explore/abc")!) == .xiaohongshu)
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

@Test("PLATFORM-03 x.com URL is unsupported")
func platform03RejectsRemovedShortHost() {
    #expect(throws: MediaError.self) {
        try PlatformRouter().identify(URL(string: "https://x.com/example/status/123456")!)
    }
}

@Test("PLATFORM-04 twitter.com URL is unsupported")
func platform04RejectsRemovedLegacyHost() {
    #expect(throws: MediaError.self) {
        try PlatformRouter().identify(URL(string: "https://twitter.com/example/status/123456")!)
    }
}
