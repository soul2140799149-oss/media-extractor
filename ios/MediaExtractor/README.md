# MediaExtractor · LiveContainer 版构建说明

**v1.2.0 · 构建 37**。这是支持抖音、小红书的 SwiftUI 原生应用，面向 iOS 17 或更新版本的 LiveContainer（JIT-less）。iPhone 直接访问平台公开页面和媒体地址，并在本机完成解析、预览与 PhotoKit 保存。

下载 IPA、导入 LiveContainer 和日常操作见[仓库首页](../../README.md#下载与安装)。

## 图片、视频与实况保存

普通图片保存和实况检测分开：图文结果默认按普通图片处理，点「检测实况」才查找可配对的动轨。检测找到至少一条可用动轨后结束，也可以手动停止。保存时逐张判断动轨和原图是否匹配；没有对应动轨的图片仍按静态图保存。切换作品会退出实况模式。

实况配对使用 PhotoKit 的图片和 MOV 资源。重新封装 MOV 时保留源动轨时长和原有音轨；没有音轨仍可生成可动实况。动轨下载、校验或配对失败时，改存静态图并提示，不计为实况保存成功。

网络响应分块接收，按实际字节数限制大小。图库最多缓存 3 张已解码的小图，保存原图使用独立缓存（最多 3 张、合计 24 MiB）。批量保存时只提前取下一张，按原顺序逐张写入 PhotoKit；重试失败项时沿用原批次的创建时间。

实况检测和图片、视频保存会申请 iOS 的后台执行时间。批量保存被系统暂停时保留当前任务的处理位置，回到前台继续剩余图片，不会重存已完成的图片。

## 开发与构建

在 macOS 上，从仓库根目录运行 Swift package 测试：

```sh
swift test --package-path ios/MediaExtractor --no-parallel
```

抖音、小红书的回归样本位于 `Tests/Fixtures`。Swift 测试直接读取随测试打包的固定样本与预期结果，不再运行旧版 Python 解析器。

用 XcodeGen 生成工程：

```sh
cd ios/MediaExtractor
xcodegen generate
```

GitHub Actions 的 [iOS MediaExtractor](https://github.com/soul2140799149-oss/media-extractor/actions/workflows/ios-media-extractor.yml) 工作流运行 Swift 测试、构建 iPhoneOS 应用，并上传 `MediaExtractor-unsigned.ipa`。日常使用下载 `MediaExtractor-unsigned`；`MediaExtractor-MotionDebug-unsigned` 用于开发诊断。

动轨测试比对源 MOV 和成品 MOV 的时长、解码帧数和末帧时间；LiveContainer 里的后台续跑及系统相册播放需要在 iPhone 上验证。
