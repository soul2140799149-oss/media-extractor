from __future__ import annotations

import argparse
import io
import plistlib
import uuid
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit

from PIL import Image, UnidentifiedImageError


DEFAULT_NAME = "媒体提取器"
DEFAULT_IDENTIFIER = "com.example.media-extractor"
DEFAULT_ORGANIZATION = "Media Extractor"
DEFAULT_DESCRIPTION = "将媒体提取器网站添加到 iPhone 主屏幕"


class MobileConfigError(ValueError):
    pass


def validate_webclip_url(url: str, allow_http: bool = False) -> str:
    try:
        parts = urlsplit(url.strip())
    except (AttributeError, ValueError) as exc:
        raise MobileConfigError("URL 格式无效。") from exc
    allowed_schemes = {"https", "http"} if allow_http else {"https"}
    if parts.scheme.lower() not in allowed_schemes:
        message = "URL 必须使用 http 或 https。" if allow_http else "生产 Web Clip URL 必须使用 https。"
        raise MobileConfigError(message)
    if not parts.hostname or parts.username or parts.password:
        raise MobileConfigError("URL 必须包含有效主机名，且不能包含用户名或密码。")
    if parts.query or parts.fragment:
        raise MobileConfigError("Web Clip URL 不能包含查询参数或片段。")
    path = parts.path.rstrip("/") or ""
    return urlunsplit((parts.scheme.lower(), parts.netloc, path, "", ""))


def generate_mobileconfig_bytes(
    *,
    url: str,
    icon_bytes: bytes,
    name: str = DEFAULT_NAME,
    identifier: str = DEFAULT_IDENTIFIER,
    organization: str = DEFAULT_ORGANIZATION,
    description: str = DEFAULT_DESCRIPTION,
    removable: bool = True,
    fullscreen: bool = True,
    allow_http: bool = False,
) -> bytes:
    safe_url = validate_webclip_url(url, allow_http=allow_http)
    if not identifier or "." not in identifier or any(char.isspace() for char in identifier):
        raise MobileConfigError("PayloadIdentifier 必须使用反向域名格式。")
    _validate_png(icon_bytes)

    root_uuid = str(uuid.uuid4()).upper()
    webclip_uuid = str(uuid.uuid4()).upper()
    webclip = {
        "PayloadUUID": webclip_uuid,
        "PayloadIdentifier": f"{identifier}.webclip",
        "PayloadType": "com.apple.webClip.managed",
        "PayloadVersion": 1,
        "PayloadDisplayName": name,
        "Label": name,
        "URL": safe_url,
        "FullScreen": bool(fullscreen),
        "IsRemovable": bool(removable),
        "Precomposed": True,
        "Icon": icon_bytes,
    }
    profile = {
        "PayloadUUID": root_uuid,
        "PayloadIdentifier": identifier,
        "PayloadType": "Configuration",
        "PayloadVersion": 1,
        "PayloadDisplayName": name,
        "PayloadDescription": description,
        "PayloadOrganization": organization,
        "PayloadContent": [webclip],
    }
    data = plistlib.dumps(profile, fmt=plistlib.FMT_XML, sort_keys=False)
    validated = plistlib.loads(data)
    if validated.get("PayloadType") != "Configuration" or len(validated.get("PayloadContent", [])) != 1:
        raise MobileConfigError("生成的描述文件验证失败。")
    return data


def _validate_png(icon_bytes: bytes) -> None:
    if len(icon_bytes) < 24 or not icon_bytes.startswith(b"\x89PNG\r\n\x1a\n"):
        raise MobileConfigError("图标必须是真实 PNG 文件。")
    try:
        with Image.open(io.BytesIO(icon_bytes)) as icon:
            icon.verify()
            if icon.format != "PNG" or icon.width <= 0 or icon.height <= 0:
                raise MobileConfigError("图标必须是可读取的 PNG 文件。")
    except (UnidentifiedImageError, OSError, ValueError) as exc:
        raise MobileConfigError("图标必须是可读取的 PNG 文件。") from exc


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="生成只包含一个 Apple Web Clip 的 mobileconfig")
    parser.add_argument("--url", required=True, help="PWA 的完整 URL，生产环境应使用 HTTPS")
    parser.add_argument("--name", default=DEFAULT_NAME)
    parser.add_argument("--output", required=True)
    parser.add_argument("--identifier", default=DEFAULT_IDENTIFIER)
    parser.add_argument("--organization", default=DEFAULT_ORGANIZATION)
    parser.add_argument("--description", default=DEFAULT_DESCRIPTION)
    default_icon = Path(__file__).resolve().parents[1] / "static" / "icons" / "apple-touch-icon.png"
    parser.add_argument("--icon", default=str(default_icon), help="正方形 PNG 图标路径")
    parser.add_argument("--removable", action=argparse.BooleanOptionalAction, default=True)
    parser.add_argument("--fullscreen", action=argparse.BooleanOptionalAction, default=True)
    parser.add_argument("--allow-http", action="store_true", help="仅本地/局域网测试时允许 HTTP")
    return parser


def main() -> int:
    args = build_parser().parse_args()
    output = Path(args.output)
    if output.suffix.lower() != ".mobileconfig":
        raise SystemExit("输出文件扩展名必须是 .mobileconfig")
    icon_bytes = Path(args.icon).read_bytes()
    data = generate_mobileconfig_bytes(
        url=args.url,
        icon_bytes=icon_bytes,
        name=args.name,
        identifier=args.identifier,
        organization=args.organization,
        description=args.description,
        removable=args.removable,
        fullscreen=args.fullscreen,
        allow_http=args.allow_http,
    )
    output.write_bytes(data)
    plistlib.loads(output.read_bytes())
    print(f"已生成并验证：{output.resolve()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
