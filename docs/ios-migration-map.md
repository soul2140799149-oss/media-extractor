# iOS 原生迁移映射（历史记录）

> 本页记录迁移时的方案，不是当前功能说明。旧 Windows / Flask 源码已从主分支移除；抖音、小红书的回归样本已迁入 Swift 测试资源。当前实况功能与构建方式见 [LiveContainer 版说明](../ios/MediaExtractor/README.md)。

## 当前范围

- Windows Flask/Python 版本及其历史解析代码继续保留，作为独立桌面版本和行为参考。
- `ios/MediaExtractor` 正式产品只支持抖音与小红书，全部解析、下载和保存均在 iPhone 本机完成。
- iPhone 正式运行链不依赖 Windows、Mac、局域网服务、自建服务器、第三方解析 API、Python runtime、Playwright 或 Chromium。
- 当前 iOS 生产代码没有实况照片模型、配对资源生成或实况照片保存逻辑；图片与视频均作为普通媒体处理。

## Douyin

`URLExtractor` → `PlatformRouter` → `URLSafetyPolicy`/逐跳 redirect → `DouyinProvider` → 页面结构化状态 → gallery/video candidates → 下载与 PhotoKit 保存。

- 迁移行为以当前 Python fixtures、现有 Swift 测试和真实候选顺序为准。
- 保留分享短链、作品页、图文与视频、候选镜像、无水印证据、候选串行 fallback 和 WKWebView 页面回退。
- 图片条目中的动态字段不建立配对媒体；不会把它们保存为实况照片。

## Xiaohongshu

`URLExtractor` → `PlatformRouter` → xhslink/redirectPath 展开 → `xsec_token` 上下文传递 → `XiaohongshuProvider` → 精确 note → image/video candidates → 下载与 PhotoKit 保存。

- 支持 `xhslink.com`、`xhslink.cn`、`xiaohongshu.com` 和 `rednote.com` 的严格 hostname/suffix 匹配。
- 保留精确 note、完整 `imageList`、原图字段矩阵、resource identity、scene priority、视频候选与网页回退。
- 图片条目中的 motion/stream 字段只作为普通媒体候选语义处理，不建立实况照片配对或保存链。

## Python → Swift 映射

| Python 功能 | Swift 模块 | 保持的行为 |
|---|---|---|
| URL 提取与平台识别 | `URLExtractor`、`PlatformRouter` | 中文分享文案、多 URL、严格 host 匹配，只接受抖音与小红书 |
| URL/redirect 校验 | `URLSafetyPolicy`、`RedirectResolver` | HTTP(S)、端口/userinfo 限制、页面/CDN allowlist、逐跳复核、保留小红书安全上下文 |
| HTTP | `HTTPClient` | URLSession、header/cookie、超时、大小上限、取消、重试与网络 trace |
| 统一媒体模型 | `MediaResult`、`ImageAsset`、`VideoAsset` | gallery index、每资产多候选、候选 header、视频 variants |
| 候选解析 | `MediaCandidateResolver` | priority、尺寸、码率、大小、first-seen，按同一资产串行 fallback |
| 抖音解析 | `DouyinProvider` | 已验证状态源、作品 ID、gallery、candidate 顺序、无水印证据 |
| 小红书解析 | `XiaohongshuProvider` | 精确 note、完整图片数组、原图矩阵、安全上下文、视频候选 |
| 图片下载 | `ImageDownloader`、`ImageValidator` | Content-Type/ImageIO 校验、大小限制、预览下采样、单图失败隔离 |
| 视频下载 | `VideoDownloader` | URLSession 下载、落盘校验、MP4/HLS 检查、候选串行 fallback |
| 保存 | `PhotoLibrarySaver` | 普通图片和普通视频写入照片图库 |

## 构建与验收

- Swift package tests 必须通过。
- XcodeGen 必须成功生成工程。
- iPhoneOS Release unsigned build 必须通过。
- GitHub Actions 只使用 `.github/workflows/ios-media-extractor.yml`，并产出 `MediaExtractor-unsigned.ipa` / `MediaExtractor-unsigned` artifact。
- 抖音和小红书真实链接、WKWebView、剪贴板、CDN fallback 与 PhotoKit 保存仍需在 LiveContainer JIT-less 真机环境验收。

## DEVIATION

- Windows Python 历史平台实现及其 fixtures 没有删除，因为正式指令同时要求保留旧 Windows 版本与回归基线；它们不被 Swift package、iOS 工程或 iOS workflow 运行时引用。

## NEEDS_DEVICE_TEST

- 抖音图文与视频、小红书图文与视频各至少一条真实公开链接。
- URLSession redirect/download、WKWebView JavaScript/cookie、CDN header 与 403 candidate fallback。
- Photos add-only 权限、普通图片保存、普通视频保存。
- 自动剪贴板权限提示、显式粘贴入口、前后台切换与去重。
