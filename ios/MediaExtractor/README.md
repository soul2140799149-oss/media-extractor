# MediaExtractor iOS

原生 iPhone 实现。运行链为 `iPhone → 平台公开页面/CDN → iPhone`，不依赖 Flask、Python、局域网端口、Tailscale、自建服务器或第三方代解析 API。

当前正式范围：抖音、小红书、URL/redirect/network、candidate fallback、普通图片与视频下载、PhotoKit、SwiftUI，以及直接解析失败后的 WKWebView fallback。Share Extension 与复杂历史数据库不在本阶段。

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

实况照片按当前验收要求启用：抖音、小红书的图片有可确认对应关系的可播放动轨时，保存为图片 + MOV 配对的 LIVE；允许没有音轨。原有音轨存在时尽量保留，不额外请求原声资源，也不以笔记配乐替代原声。静态图片继续保存为静态图。

动轨下载、校验或配对失败时回退保存静态图并明确提示，不把回退计为实况成功。抖音后台补充动轨尚未结束时，保存操作等待这次已在运行的有限检测，不重新启动整轮提取。生成的 MOV 必须有可播放的视频轨和正时长；图片和 MOV 写入同一配对标识，PhotoKit 在同一次事务中提交两个资源。

DEVIATION：旧版以双平台原声真机验证作为开放合成的前置条件。用户已改为双平台可动 LIVE、音频可选，因此启用现有原生合成链，并新增无音轨合成、损坏镜像回退和 Apple Photos 识别测试。此调整已由用户明确授权；CI 验证不能代替 LiveContainer 中保存后在系统相册长按的最终真机验收。
