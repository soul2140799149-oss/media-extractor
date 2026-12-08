# 媒体提取器 Pro · LiveContainer 版

媒体提取器 Pro 是为 **LiveContainer（JIT-less）** 构建的 iPhone 原生应用。粘贴抖音或小红书的公开分享链接，即可预览作品的图片、视频并保存到系统相册。想保存实况照片（Live Photo），在图文结果里点「检测实况」。

| 项目 | 说明 |
| --- | --- |
| 当前版本 | **v1.1.0 · 构建 35** |
| 使用环境 | iOS 17 或更新版本，已配置 LiveContainer（JIT-less） |
| 运行方式 | iPhone 联网直连平台，解析、下载和保存都在本机完成，不需要电脑或额外的解析服务 |

## 下载与安装

1. 登录 GitHub，打开 [iOS MediaExtractor 构建记录](https://github.com/soul2140799149-oss/media-extractor/actions/workflows/ios-media-extractor.yml)，进入最新一次成功的运行。
2. 在页面下方 **Artifacts** 下载 `MediaExtractor-unsigned`，解压得到 `MediaExtractor-unsigned.ipa`。构建产物保留 14 天；已过期时，需要重新运行构建获取 IPA。
3. 把 IPA 存到 iPhone 的「文件」，用 [LiveContainer](https://github.com/LiveContainer/LiveContainer) 导入并打开。首次保存时，按系统提示允许添加照片。

## 怎么用

1. 在抖音或小红书复制作品的分享链接，也可以复制整段分享文案。
2. 打开 App，点「粘贴并提取」。也可以把文案贴进输入框，再点「开始提取」。开启「自动读取并提取剪贴板链接」后，App 会识别剪贴板里的新链接并开始提取；如果系统询问，按需允许粘贴。
3. **普通图片**：直接点「保存图」保存当前一张，或点「保存全部」。默认不会为普通图片下载实况动轨。
4. **实况照片**：先点「检测实况」。App 会重复查找，直到这组图片里找到至少一条能配对的动轨，或你点「停止检测」。带实况标记的图片可点「保存实况」，也可批量保存；没有找到对应动轨的图片仍按普通图片保存。保存后在系统相册长按播放。实况按源动轨时长保存，能播放不代表一定有声音。
5. **视频**：在结果里预览，点「保存视频」写入相册。

已经开始的实况检测和图片保存可在切到后台后继续。如果系统暂停执行，回到 App 后会继续检测或处理剩余图片，已保存的图片不会重复写入。

直接解析失败时，如果页面出现「打开网页继续尝试」，可用 App 内置网页再试一次。请只保存你有权保存的内容。

## 开发与构建

仓库当前只维护 LiveContainer 版。应用源码位于 [`ios/MediaExtractor`](ios/MediaExtractor)，抖音和小红书的回归样本随 Swift 测试打包。GitHub Actions 在 macOS 上运行 Swift 测试、构建 iPhoneOS 应用并上传未签名 IPA。

本地开发见 [LiveContainer 版构建与测试说明](ios/MediaExtractor/README.md)。
