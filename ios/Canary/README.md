# MediaExtractor Capability Canary

这不是正式 App。它只验证 LiveContainer JIT-less 中的关键能力：

- SwiftUI App 启动
- URLSession HTTPS、redirect、download task 和临时文件
- WKWebView 页面、JavaScript 和 WKHTTPCookieStore
- Photos add-only 授权、测试图片保存、测试视频保存

## 实机步骤

1. 从 GitHub Actions 下载 `MediaExtractor-Canary-unsigned.ipa`。
2. 导入 LiveContainer，确认处于 JIT-less 可运行状态。
3. 打开 Canary，等待 WebKit 两项出结果。
4. 点“运行自动测试”，同意 add-only 权限。
5. 在 Photos 中打开 Canary 图片和约 1 秒视频，确认资源真实可用。
6. 记录每一项 PASS/FAIL 和原始错误；任何失败都不得被当作正式 App 能力已通过。

`App 启动`、网络、WebKit、cookie、Photos 和媒体保存均标记 PASS 后，才进入正式 Swift Core/Provider 迁移。
