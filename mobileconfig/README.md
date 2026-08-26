# Web Clip mobileconfig 生成器

该生成器只创建一个 `com.apple.webClip.managed` Web Clip payload。它不会加入证书、根证书、VPN、代理、MDM 或设备管理配置，也不收集设备标识。

生产 HTTPS 示例：

```bash
python mobileconfig/generate_mobileconfig.py \
  --url "https://example.com" \
  --name "媒体提取器" \
  --icon "static/icons/apple-touch-icon.png" \
  --output "media-extractor.mobileconfig"
```

本地局域网 HTTP 测试必须显式加入 `--allow-http`：

```bash
python mobileconfig/generate_mobileconfig.py \
  --url "http://192.168.1.10:5000" \
  --icon "static/icons/apple-touch-icon.png" \
  --allow-http \
  --output "media-extractor.mobileconfig"
```

可选参数包括 `--identifier`、`--organization`、`--description`、`--icon`、`--removable/--no-removable`、`--fullscreen/--no-fullscreen`。不传 `--icon` 时使用项目的 `static/icons/apple-touch-icon.png`。输出扩展名必须是 `.mobileconfig`，图标必须是真实 PNG；默认名称为“媒体提取器”，FullScreen 和 IsRemovable 均为 true。

`template.mobileconfig` 用于展示固定结构；生成器使用 `plistlib` 安全构建 XML，并在写入后再次解析验证。图标示例直接使用项目的 `static/icons/apple-touch-icon.png`，建议自定义图标保持正方形 PNG。

## 未签名描述文件

- 可用于自己测试，不需要 Apple Developer 账号。
- 安装时可能显示“未签名”或来源警告，需要用户手动确认。
- 它不是原生 IPA，也不是 App Store App。

## 已签名描述文件

- 签名用于验证来源和完整性，不是 Web Clip 运行的必要条件。
- 本项目不会自动生成或安装根证书。
- 私钥、证书密码和真实证书不得提交到仓库。
- 私钥及证书路径只能通过部署机配置或环境变量提供，并应在仓库外完成签名。
