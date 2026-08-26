from __future__ import annotations

import html
import ipaddress
import re
import socket
from urllib.parse import parse_qsl, unquote, urlencode, urljoin, urlsplit, urlunsplit


class URLValidationError(ValueError):
    pass


XHS_SHORTLINK_ROOT_DOMAINS = {
    "xhslink.com",
    "xhslink.cn",
}

XHS_PAGE_ROOT_DOMAINS = {
    "xiaohongshu.com",
    "rednote.com",
    *XHS_SHORTLINK_ROOT_DOMAINS,
}

PAGE_HOSTS = {
    "v.douyin.com",
    "douyin.com",
    "www.douyin.com",
    # Official landing host currently used by v.douyin.com redirects.
    "iesdouyin.com",
    *XHS_PAGE_ROOT_DOMAINS,
    "x.com",
    "www.x.com",
    "twitter.com",
    "www.twitter.com",
    "mobile.twitter.com",
}

TWITTER_PAGE_HOSTS = {
    "x.com",
    "www.x.com",
    "twitter.com",
    "www.twitter.com",
    "mobile.twitter.com",
}
TWITTER_STATUS_RE = re.compile(r"^/([^/]+)/status/(\d+)(?:/.*)?$", re.IGNORECASE)

# Platform rules stay centralized. Exact suffix matching means
# evil-xhscdn.com does not match xhscdn.com.
PLATFORM_MEDIA_HOST_SUFFIXES = {
    "douyin": {
        "www.douyin.com",
        "aweme.snssdk.com",
        "douyinpic.com",
        "douyinvod.com",
        "idouyinvod.com",
        "douyincdn.com",
        "zjcdn.com",
    },
    "xiaohongshu": {
        "xhscdn.com",
        "rednotecdn.com",
        "xiaohongshu.com",
    },
    "twitter": {
        "video.twimg.com",
        "pbs.twimg.com",
    },
}
MEDIA_HOST_SUFFIXES = set().union(*PLATFORM_MEDIA_HOST_SUFFIXES.values())

URL_RE = re.compile(r"https?://[^\s<>\"'\u3000]+", re.IGNORECASE)
TRAILING_PUNCTUATION = ".,;:!?)]}>\"'，。；：！？、）》】」』》《”’　"


def extract_first_url(text: str) -> str:
    if not isinstance(text, str):
        raise URLValidationError("分享内容格式不正确。")
    candidates = [
        match.group(0).rstrip(TRAILING_PUNCTUATION)
        for match in URL_RE.finditer(html.unescape(text))
    ]
    candidates = [candidate for candidate in candidates if candidate]
    if not candidates:
        raise URLValidationError("没有找到 http 或 https 分享链接。")
    # A share message can contain an unrelated URL before the platform link.
    # Prefer the first supported candidate while retaining the first URL for a
    # precise UNSUPPORTED_PLATFORM response when none are supported.
    for candidate in candidates:
        try:
            identify_platform(candidate)
        except URLValidationError:
            continue
        return candidate
    return candidates[0]


def normalized_host(url: str) -> str:
    try:
        host = (urlsplit(url).hostname or "").rstrip(".").encode("idna").decode("ascii").lower()
    except (UnicodeError, ValueError):
        return ""
    return host


def host_matches(host: str, allowed: set[str]) -> bool:
    return any(host == suffix or host.endswith("." + suffix) for suffix in allowed)


def is_xiaohongshu_page_host(host: str) -> bool:
    return host_matches(host, XHS_PAGE_ROOT_DOMAINS)


def is_xiaohongshu_shortlink(url: str) -> bool:
    host = normalized_host(url)
    return host_matches(host, XHS_SHORTLINK_ROOT_DOMAINS) and bool(urlsplit(url).path.strip("/"))


def identify_platform(url: str) -> str:
    host = normalized_host(url)
    if host == "v.douyin.com" or host_matches(host, {"douyin.com"}):
        return "douyin"
    if is_xiaohongshu_page_host(host):
        return "xiaohongshu"
    if host in TWITTER_PAGE_HOSTS:
        return "twitter"
    raise URLValidationError("目前只支持抖音、小红书和 X/Twitter 的公开分享链接。")


def twitter_status_parts(url: str) -> tuple[str, str]:
    """Return the screen name and string post ID for a strict public status URL."""
    try:
        parts = urlsplit(url)
    except ValueError as exc:
        raise URLValidationError("X/Twitter 帖子链接格式无效。") from exc
    host = normalized_host(url)
    if host not in TWITTER_PAGE_HOSTS:
        raise URLValidationError("X/Twitter 链接域名不受支持。")
    match = TWITTER_STATUS_RE.fullmatch(parts.path or "/")
    if not match:
        raise URLValidationError("只支持 X/Twitter 的公开帖子链接，不支持主页、搜索页或私信页。")
    return match.group(1), match.group(2)


def normalize_twitter_status_url(url: str) -> str:
    screen_name, post_id = twitter_status_parts(url)
    return f"https://x.com/{screen_name}/status/{post_id}"


def _reject_unsafe_ip(ip_text: str) -> None:
    try:
        ip = ipaddress.ip_address(ip_text.split("%", 1)[0])
    except ValueError as exc:
        raise URLValidationError("目标地址解析结果无效。") from exc
    if not ip.is_global:
        raise URLValidationError("出于安全原因，不能访问本机、私网或保留网络地址。")
    # Explicit defense-in-depth for the common cloud metadata endpoint.
    if ip == ipaddress.ip_address("169.254.169.254"):
        raise URLValidationError("禁止访问云元数据地址。")


def validate_url(
    url: str,
    purpose: str = "page",
    resolve_dns: bool = True,
    platform: str | None = None,
) -> str:
    try:
        parts = urlsplit(url)
        port = parts.port
    except ValueError as exc:
        raise URLValidationError("链接格式无效。") from exc
    if parts.scheme.lower() not in {"http", "https"}:
        raise URLValidationError("只允许 http 或 https 链接。")
    if parts.username or parts.password:
        raise URLValidationError("链接中不能包含用户名或密码。")
    if port not in {None, 80, 443}:
        raise URLValidationError("链接使用了不允许的端口。")
    host = normalized_host(url)
    if not host:
        raise URLValidationError("链接缺少有效域名。")

    allowed = PAGE_HOSTS
    if purpose != "page":
        allowed = PLATFORM_MEDIA_HOST_SUFFIXES.get(platform, MEDIA_HOST_SUFFIXES)
    if not host_matches(host, allowed):
        message = "链接域名不在支持列表中。" if purpose == "page" else "媒体地址不属于允许的官方 CDN。"
        raise URLValidationError(message)

    if purpose == "page" and host in TWITTER_PAGE_HOSTS:
        twitter_status_parts(url)

    try:
        _reject_unsafe_ip(host)
    except URLValidationError:
        # A hostname is not an IP literal and will be resolved below.
        try:
            ipaddress.ip_address(host)
        except ValueError:
            pass
        else:
            raise

    if resolve_dns:
        try:
            addresses = socket.getaddrinfo(host, port or (443 if parts.scheme == "https" else 80), type=socket.SOCK_STREAM)
        except socket.gaierror as exc:
            raise URLValidationError("目标域名暂时无法解析，请稍后再试。") from exc
        if not addresses:
            raise URLValidationError("目标域名没有可用网络地址。")
        for address in addresses:
            _reject_unsafe_ip(address[4][0])

    clean_path = parts.path or "/"
    query = parts.query
    if purpose == "page" and is_xiaohongshu_page_host(host) and parts.fragment:
        # Some current RedNote/Xiaohongshu links carry xsec_token in the hash.
        # Preserve only that security token; all other fragments stay stripped.
        fragment_query = parts.fragment.split("?", 1)[-1].lstrip("#?")
        fragment_pairs = [
            (key, value)
            for key, value in parse_qsl(fragment_query, keep_blank_values=True)
            if key.lower() == "xsec_token"
        ]
        query_pairs = parse_qsl(query, keep_blank_values=True)
        if fragment_pairs and not any(key.lower() == "xsec_token" for key, _ in query_pairs):
            query = urlencode([*query_pairs, *fragment_pairs], doseq=True)
    return urlunsplit((parts.scheme.lower(), parts.netloc, clean_path, query, ""))


def xiaohongshu_redirect_path_target(url: str) -> str | None:
    """Extract an encoded Xiaohongshu/RedNote target from a /404 redirect URL."""
    try:
        parts = urlsplit(url)
    except ValueError:
        return None
    if not is_xiaohongshu_page_host(normalized_host(url)):
        return None
    if parts.path.rstrip("/").lower() != "/404":
        return None
    raw_target = next(
        (value for key, value in parse_qsl(parts.query, keep_blank_values=True) if key.lower() == "redirectpath"),
        "",
    )
    if not raw_target:
        return None
    target = html.unescape(raw_target)
    for _ in range(2):
        decoded = unquote(target)
        if decoded == target:
            break
        target = decoded
    return urljoin(url, target)


def carry_xiaohongshu_security_token(source_url: str, target_url: str) -> str:
    """Carry an xsec_token across a controlled Xiaohongshu redirect when absent."""
    try:
        source = urlsplit(source_url)
        target = urlsplit(target_url)
    except ValueError:
        return target_url
    target_pairs = parse_qsl(target.query, keep_blank_values=True)
    if any(key.lower() == "xsec_token" for key, _ in target_pairs):
        return target_url
    source_fragment = source.fragment.split("?", 1)[-1].lstrip("#?")
    source_pairs = [
        *parse_qsl(source.query, keep_blank_values=True),
        *parse_qsl(source_fragment, keep_blank_values=True),
    ]
    security_pair = next(
        ((key, value) for key, value in source_pairs if key.lower() == "xsec_token"),
        None,
    )
    if not security_pair:
        return target_url
    query = urlencode([*target_pairs, security_pair], doseq=True)
    return urlunsplit((target.scheme, target.netloc, target.path, query, target.fragment))


def validate_redirect(
    current_url: str,
    location: str,
    purpose: str,
    resolve_dns: bool = True,
    platform: str | None = None,
) -> str:
    if not location:
        raise URLValidationError("远程服务器返回了无效重定向。")
    return validate_url(
        urljoin(current_url, location),
        purpose=purpose,
        resolve_dns=resolve_dns,
        platform=platform,
    )
