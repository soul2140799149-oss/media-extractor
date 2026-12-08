# Windows / Flask 网页版

这是独立保留的电脑版。iPhone 原生版的下载和使用说明见[仓库首页](README.md)。

这是一个运行在电脑或迷你主机上的媒体处理后端。手机通过浏览器或 PWA 打开电脑地址，粘贴公开分享文案，电脑负责识别平台、解析图片或视频，再把结果安全地转发给手机。

当前实际支持：

- 抖音：图文和视频。
- 小红书：图文和视频，支持 `xhslink.cn`、`xhslink.com`、`xiaohongshu.com` 和 `rednote.com`。
- X/Twitter：公开帖子中的视频，按 `Syndication → FxTwitter → Playwright` 顺序回退。

项目不读取浏览器 Cookie，不绕过登录、付费内容、访问控制或 DRM。请只保存你有权访问和保存的内容。

## 电脑和手机分别做什么

- 电脑：运行 Python/Flask，访问平台页面，校验媒体，转换图片，流式转发视频，并临时保存 iPhone 相册任务文件。
- 手机：显示网页、提交分享文案、预览结果，并发起下载或快捷指令保存。
- 前端 API 全部使用 `/api/...` 相对地址，没有写死某台电脑的 IP。

普通图片和视频不会永久保存一份历史副本。图片按请求读取；视频边读取上游边转发；批量 ZIP 和 iPhone 相册文件放在临时目录，默认 24 小时内自动清理。`downloads/` 是可配置下载目录，占位文件不会被清理。

## 项目结构

```text
media-extractor/
├─ app.py                         Flask 主入口和 API
├─ config.py                      统一环境配置
├─ requirements.txt               运行依赖
├─ .env.example                   可复制配置示例
├─ start.bat                      Windows 前台启动入口
├─ parsers/
│  ├─ douyin.py                   抖音解析
│  ├─ xiaohongshu.py              小红书解析
│  └─ twitter.py                  X/Twitter 结果整理
├─ services/                      网络、下载、图片、任务及平台来源
├─ utils/                         URL 安全和媒体数据工具
├─ templates/                     手机网页
├─ static/                        CSS、JavaScript、PWA 和图标
├─ downloads/                     可配置下载目录
├─ scripts/                       清理、图标和 Windows 后台启动脚本
└─ tests/                         不访问真实平台的自动测试
```

## Windows 安装和启动

要求 Python 3.11 或更高版本。建议使用 Python 官方安装程序，并勾选 `Add Python to PATH`。

在项目目录打开 PowerShell：

```powershell
py -3 -m venv .venv
.\.venv\Scripts\python.exe -m pip install --upgrade pip
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe -m playwright install chromium
Copy-Item .env.example .env
.\start.bat
```

也可以不用虚拟环境：

```powershell
pip install -r requirements.txt
python -m playwright install chromium
python app.py
```

`python app.py` 就能启动 Flask；安装 Chromium 是为了启用 X/Twitter 的第三层浏览器回退，不影响 Flask 本身启动。当前普通图片和视频代理不依赖 FFmpeg。

`start.bat` 会优先使用项目内 `.venv`，否则尝试 `py -3` 或 `python`；它会检查 Python 版本和主要依赖，失败时保留窗口显示原因，不会自动安装软件。

## 手机访问

默认监听 `0.0.0.0:5000`。启动后终端会显示手机地址，通常类似：

```text
http://192.168.1.20:5000
```

电脑和手机应连接同一局域网。Windows 防火墙需要允许 Python 在“专用网络”通信，或单独放行配置的 TCP 端口。`127.0.0.1` 只能在电脑自己访问，不能填到手机上。

如果两台设备都安装并登录 Tailscale，也可以访问 `http://电脑的Tailscale-IP:5000`。项目没有绑定某个固定 Tailscale 地址。

在 iPhone Safari 中打开页面后，可用“分享 → 添加到主屏幕”安装 PWA。iPhone 相册快捷指令的说明页是 `/install-shortcut`。

## 配置

项目只读取项目根目录的 `.env`；没有 `.env` 时使用安全默认值。所有相对目录都以项目根目录为基准，因此整个文件夹移动到其他盘符后仍可使用。

常用配置：

- `HOST=0.0.0.0`：允许手机访问。
- `PORT=5000`：服务端口。
- `DEBUG=false`：默认关闭调试；生产模式始终强制关闭。
- `APP_BASE_URL=`：iPhone 相册和安装描述使用的完整地址，例如局域网 IP 加端口。
- `SECRET_KEY=`：长期运行时应填写随机值，不要分享真实值。
- `APP_DOWNLOAD_DIR=downloads`：下载目录。
- `APP_TEMP_DIR`、`APP_CACHE_DIR`、`IOS_PHOTO_TEMP_DIR`、`APP_LOG_DIR`：运行数据目录。
- `OUTBOUND_PROXY_URL=`：可选的电脑端出站代理；留空表示直连。
- `TWITTER_*_PROVIDER_ENABLED`：X/Twitter 三层来源开关。
- `PHOTO_SAVE_ALLOW_HTTP=true`：仅用于局域网 iPhone 联调；正式公网应改为 `false` 并使用 HTTPS。

本项目当前不使用平台 Cookie，所以没有 Cookie 文件路径配置，也不依赖当前电脑的浏览器登录状态。

## 后台常驻（可选）

普通 `python app.py` 或 `start.bat` 是前台运行，关闭它的终端后服务会停止。若希望关闭终端和浏览器后仍保持运行，可在完成依赖安装后，以管理员 PowerShell 执行一次：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\install_windows_task.ps1
```

该脚本使用当前项目路径注册 `MediaExtractorService` 计划任务，并创建桌面快捷方式；不会写死用户名或盘符。复制到新电脑后需要在新电脑重新运行一次，不能复制旧电脑的 `.venv` 或计划任务。

## 迁移到另一台电脑

1. 复制整个项目目录，但不要复制 `.venv/`、`.service-venv/`、`.runtime/`、日志、缓存和下载内容。
2. 在新电脑安装 Python 3.11+。
3. 按“Windows 安装和启动”重新创建虚拟环境并安装依赖。
4. 从 `.env.example` 新建 `.env`，填写新电脑的局域网地址和新的 `SECRET_KEY`。
5. 启动后用新电脑显示的局域网 IP 访问；必要时重新配置防火墙。

## 测试

```powershell
.\.venv\Scripts\python.exe -m pip install -r requirements-dev.txt
.\.venv\Scripts\python.exe -m pytest -q
```

自动测试使用本地 fixture 和模拟响应，不会登录平台，也不会下载大型视频。真实平台规则和网络状态会变化，因此离线测试通过不等于任意公开链接此刻都一定能解析。

## 常见问题

- 手机打不开：确认服务仍在运行、手机和电脑网络互通、防火墙允许端口，并使用电脑局域网 IP。
- 页面能打开但解析失败：先看错误编号；代理软件关闭或平台临时限制都可能导致上游连接失败。
- X/Twitter 前两层失败：确认已经执行 `python -m playwright install chromium`。
- PWA 显示旧页面：用 Safari 刷新，必要时删除旧主屏幕图标后重新添加。
- iPhone 相册按钮不可用：检查 `APP_BASE_URL`、`PHOTO_SAVE_ALLOW_HTTP` 和快捷指令是否按 `/install-shortcut` 创建。
- 公网部署：必须使用 HTTPS、持久随机 `SECRET_KEY`，关闭 HTTP 测试模式，并在反向代理处配置访问控制。

当前已知限制：平台页面结构和反爬规则可能变化；媒体 token 保存在单进程内存，重启服务后会失效；X/Twitter 浏览器回退需要额外 Chromium 文件；项目没有 B 站解析器。
