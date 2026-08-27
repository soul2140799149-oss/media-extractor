# iOS 原生迁移简短映射

## 当前基线

- Windows 当前分支：`main`；正式迁移继续保留原 Flask/Python 运行链。
- Python 基线：292 tests collected，当前全量通过。
- 当前 Windows 版继续保留；本文件只描述需要迁移到 `ios/` 的业务行为。

## 已阅读的核心实现

- 输入与安全：`utils/url_utils.py`
- 网络与重定向：`services/http_client.py`
- 公共模型与候选：`parsers/base.py`、`utils/media_assets.py`
- 平台解析：`parsers/douyin.py`、`parsers/xiaohongshu.py`、`parsers/twitter.py`
- X provider：`services/twitter_chain.py`、`services/twitter_syndication.py`、`services/twitter_fxembed.py`、`services/twitter_browser.py`
- 媒体验证与 fallback：`services/media_store.py`、`services/image_converter.py`、`app.py` 中图片/视频候选循环
- 相关测试与 fixture：URL、HTTP、gallery、video、candidate fallback、Twitter provider/parser 测试及 `tests/fixtures/`

## 当前真实解析链

### Douyin

`extract_first_url` -> `validate_url`/逐跳 redirect -> `DouyinParser.parse` -> 页面结构化状态 -> gallery/video candidates。

- 状态源顺序包含 `RENDER_DATA`、`SIGI_STATE`、`__INITIAL_STATE__`、`__UNIVERSAL_DATA_FOR_REHYDRATION__`、`window._ROUTER_DATA`。
- `/share/slides/<id>` 为空壳时回退到官方 `https://www.iesdouyin.com/share/note/<id>/`。
- gallery 支持 `images`、`image_list`、`imageList` 以及 `image_post_info` 对应数组；选择有效资产最多的数组，仅在等长且资源身份对齐时合并镜像。
- 图片 candidate 优先级：`watermark_free_download_url_list`、`origin_image`、普通 `url_list/urlList/url`、download 字段、`display_image`、`owner_watermark_image`。全部镜像保留；strict 模式永不选择 owner watermark。
- Live Photo 仅在 `live_photo_type == 1`、`clip_type == 5`、图项明确 `video` 或 `videoUrl` 时建立静态/动态一一配对；动态资源不计作普通作品视频。
- 视频收集全部 bitrate/root play/download/preview 字段与镜像。`bit_rate[].play_addr` 和 root `play_addr*` 只要没有显式 watermark marker 就属于 clean-preferred，不要求 URL 出现 `watermark=0`；direct CDN 先于 `/aweme/v1/play/`，`download_addr` 即使没有 marker 也不进入 strict 成功集合。
- `requests` 连接重置时，Windows 当前用 `curl-cffi` Safari iOS impersonation；iOS 不移植它，改为 WKWebView fallback。

### Xiaohongshu

`extract_first_url` -> xhslink/redirectPath 展开 -> `xsec_token` 受控传递 -> `XiaohongshuParser.parse` -> initial state -> 精确 note -> image/video candidates。

- 支持 `xhslink.com`、`xhslink.cn`、`xiaohongshu.com`、`rednote.com`，使用严格 hostname/suffix 判断。
- note ID 支持 `/explore/`、`/note/`、`/discovery/item/`、profile note 路径和 `noteId` query。
- 状态源为 `__INITIAL_STATE__`、`__NEXT_DATA__`、`window.__INITIAL_STATE__`；仅替换字符串外的 JS `undefined`。
- `noteDetailMap` 存在时必须匹配目标 note ID；不允许退到另一篇笔记，也不使用 OG 图片冒充 `imageList`。
- 每个 `imageList` 项保持一个 `ImageAsset` 和原始 index。候选读取 `fileId/file_id`、`infoList[].imageScene/url`、`urlDefault`、`urlPre`、`url/urlList`、width/height。
- `imageScene` 的 ORI/ORIGINAL/RAW 属于可信原始候选；从 `notes_pre_post`、`note_pre_post_uhdr`、`notes_uhdr`、`spectrum` 起保留完整多级 resource path，并生成 bd/hw/qc/ci 矩阵。DFT、`urlDefault`、`urlPre`、webpic/display 只作诊断候选，strict 模式不在原始矩阵失败后静默回退。
- 图片 selection version 为 4；旧 display URL 选择缓存失效。URL 去重保持 first-seen/priority 顺序，不合并不同 gallery index。
- Live Photo 只有图项明确 `livePhoto/dynamic` 标记且存在 motion stream 时才建立 paired candidates；不再把未标记但偶然含 `stream` 的普通图片误判为 Live Photo。
- 根 `video` 存在时视频优先于 `imageList`；`consumer.originVideoKey` 始终第一，随后 `media.stream.origin`，再按 h264/h265/hevc/av1/mp4 读取每个 master 与全部 backup URL。视频 selection version 为 3。

### X / Twitter

当前启用顺序严格为：

1. `TwitterSyndicationProvider`：`https://cdn.syndication.twimg.com/tweet-result`，计算 token，解析主帖/引用帖/转推、photo、video、animated GIF 和 MP4 variants。
2. `FxTwitterProvider`：`https://api.fxtwitter.com/2/status/<id>`，最多两次，解析 MP4/WebM/HLS variants。
3. `TwitterPlaywrightProvider`：单浏览器并发槽，捕获 GraphQL、`video.twimg.com` 网络请求和 DOM video/source。

`TwitterParser` 当前只产出视频：最多 8 个视频条目；完整 MP4 优先于 HLS，按分辨率/码率排序；普通视频过滤 video-only，animated GIF 保留无音轨 MP4；带 `tag` 的原 URL 始终先试，仅当原 URL 401/403 时尝试去掉 `tag` 的镜像。

## Python -> Swift 映射

| Python 功能 / symbol | Swift 目标模块 | 必须保持的行为 |
|---|---|---|
| `extract_first_url` | `URLExtractor` | 中文分享文案、emoji、换行、多 URL 时优先受支持平台、清理中英文尾部标点 |
| `identify_platform`、`twitter_status_parts` | `PlatformRouter` | 只按 hostname 匹配；X 只接受公开 status 路径 |
| `validate_url`、`validate_redirect` | `URLSafetyPolicy`、`RedirectResolver` | 只允许 HTTP(S)/80/443，无 userinfo、私网/保留地址，页面/CDN allowlist，每一跳重新校验，保留 XHS `xsec_token` |
| `HTTPClient` | `HTTPClient` actor | 长期 URLSession、UA/Accept/Referer、超时、5 MB 页面上限、最多 5 跳、取消、分平台 cookie/header |
| `ParseResult`、`ImageAsset`、`VideoAsset`、`MediaCandidate` | `MediaResult` 统一模型 | gallery index、每资产多个候选、每 candidate headers、视频 variants、paired Live Photo candidates |
| `rank_media_candidates`、`deduplicate_candidate_mirrors` | `MediaCandidateResolver` | priority -> 尺寸 -> 码率 -> 大小 -> first-seen；同一资产严格串行 fallback |
| `DouyinParser` | `DouyinProvider` | 上述状态源、work ID、完整 gallery、数组对齐、candidate 顺序、视频格式/watermark evidence、Live Photo 数据 |
| `XiaohongshuParser` | `XiaohongshuProvider` | 精确 note、完整 `imageList`、字段矩阵、scene priority、token fallback、视频/paired stream |
| `TwitterSyndicationProvider` | `XSyndicationProvider` | 直接 HTTP/JSON、引用帖/转推、图片、视频、animated GIF、variants |
| `FxTwitterProvider` | 开发期 oracle，不进入正式运行链 | 只用于 fixture/字段对照；第三方解析服务器不能成为 iPhone 依赖 |
| `TwitterPlaywrightProvider` | `XWebViewProvider` | 用 WKWebView 加载公开页面、正常 JS/DOM/cookie；不移植 Chromium/Playwright |
| `response_to_image_*`、图片 proxy candidate 循环 | `ImageDownloader`、`ImageValidator` | Content-Type + ImageIO 校验、大小限制、原 bytes 优先、预览 downsample、单图失败不连坐 |
| 视频 proxy probe/candidate 循环 | `VideoDownloader`、`DownloadManager` | URLSessionDownloadTask、64 KiB 级探测、MP4/HLS 校验、Range/AVPlayer、候选串行 fallback、大文件不进内存 |
| `MediaStore` token/proxy/ZIP | 不迁移 | App 内直接持有模型和本地文件；删除跨设备 token、Flask proxy、ZIP 中转运行链 |

## DEVIATION

1. **作者字段**
   - 原计划：Douyin/Xiaohongshu 首发显示作者。
   - 实际：两个 Python parser 当前都没有给 `ParseResult.author` 赋值；只有 X parser 填充作者。
   - 方案：Swift 迁移时先保持现有已验证媒体行为；作者作为明确的新能力，增加真实字段 fixture 后实现，不能宣称 Python parity 已覆盖。

2. **X 图片帖子**
   - 原计划：iOS 支持 X 图片和视频。
   - 实际：Syndication provider 已解析 `images`，但 `TwitterParser` 转换时丢弃该字段，并对纯图片帖子返回 `TWITTER_NO_VIDEO`。
   - 方案：iOS `XSyndicationProvider` 保留图片模型；在正式 X provider 阶段新增图片/混合帖 fixture。这是新功能，不应伪装成现有 Python 等价行为。

3. **第三方 FxTwitter**
   - 原计划：正式运行不得依赖第三方代解析服务器。
   - 实际：Windows 默认链第二项是 FxTwitter。
   - 方案：iOS 正式链不包含 FxTwitter；使用 Syndication/公开页面 direct provider -> WKWebView fallback。FxTwitter 只保留为开发时对照。

4. **视频两阶段 Range probe**
   - PDF 原方案：先 `GET bytes=0-1` 检查可达性，再 `GET bytes=0-31` 验证 `ftyp`，最后下载。
   - 实际发现：当前 `HTTPClient.send` 对响应体采用硬上限；部分 CDN 忽略 Range 并以 200 返回完整视频时，32-byte 上限会把有效候选误判为 `responseTooLarge`。
   - 替代方案：继续由 `URLSessionDownloadTask` 执行真实 GET，并在落盘后读取前 64 KiB 验证 `ftyp`/HLS/WebM/TS，接受 200/206 与 `application/octet-stream`，拒绝 HTML/JSON；候选仍按镜像串行尝试。该方案多消耗失败候选的下载流量，但不会因服务器忽略 Range 而误杀有效视频。
   - 人工确认：不需要；这是保持正确性和当前下载边界的实现替代，真机仍需验证 CDN 行为。

5. **指定原生 Douyin 参考仓库已归档**
   - 文档原方案：逐项核对 `Francis-Xavier-code/tiktok-douyin-dl` 的 `apple/`、`apps/` 和架构文档。
   - 实际发现：该地址已重定向到 `yxxbc/tiktok-douyin-dl`，仓库于 2026-08-22 归档，当前公开分支只剩 README/策略文件，不再包含上述源码目录。
   - 替代方案：仅把其 README 当作原生 iOS 可行性历史证据；Douyin 候选行为继续以当前 Python fixtures、`jiji262/douyin-downloader` 与 `yt-dlp` 的来源分层为依据，独立在现有 Swift 架构实现。
   - 人工确认：不需要；未复制或引入该归档仓库代码。

## NEEDS_DEVICE_TEST

- LiveContainer JIT-less 中的 URLSession、redirect/download、WKWebView/JavaScript/cookie、Photos add-only、图片和视频保存。
- 平台真实 iPhone 网络下的 CDN header/cookie、403 fallback 和 WebView 会话衔接。
- Apple Live Photo 的 MakerApple `17`、MOV content identifier、still-image-time、PHLivePhoto smoke test 与同一 creation request 保存已实现；Photos 中真实 Live badge、长按动态、音频与 key photo 仍必须真机验证。
- 自动剪贴板读取权限提示、拒绝后的 UIPasteControl fallback、从后台回到 active 的去重行为必须真机验证。
