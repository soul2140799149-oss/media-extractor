# MediaExtractor iOS

原生 iPhone 实现。运行链为 `iPhone → 平台公开页面/CDN → iPhone`，不依赖 Flask、Python、局域网端口、Tailscale、自建服务器或第三方代解析 API。

当前正式范围：抖音、小红书、X/Twitter、URL/redirect/network、candidate fallback、普通图片与视频下载、PhotoKit、SwiftUI，以及直接解析失败后的自动 WKWebView fallback。Share Extension 与复杂历史数据库不在本阶段。

Swift package tests：

```sh
swift test --package-path ios/MediaExtractor
```

Xcode 项目由 XcodeGen 生成：

```sh
cd ios/MediaExtractor
xcodegen generate
```

正式 unsigned IPA 只由 `.github/workflows/ios-media-extractor.yml` 构建。真实平台解析、AVPlayer、下载、PhotoKit 和 LiveContainer 行为必须在 iPhone 上另行验收。
