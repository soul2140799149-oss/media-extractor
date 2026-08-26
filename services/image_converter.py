from __future__ import annotations

import io
import tempfile
import time
from pathlib import Path

from PIL import Image, ImageOps, UnidentifiedImageError


class ImageConversionError(RuntimeError):
    """Raised when an upstream response is not a safe, decodable image."""


Image.MAX_IMAGE_PIXELS = 60_000_000


FORMAT_CONTENT_TYPES = {
    "JPEG": "image/jpeg",
    "PNG": "image/png",
    "WEBP": "image/webp",
    "GIF": "image/gif",
    "AVIF": "image/avif",
}


def response_to_image_bytes(response, max_bytes: int) -> tuple[bytes, str]:
    try:
        status = int(getattr(response, "status_code", 0) or 0)
        if status < 200 or status >= 300:
            raise ImageConversionError(f"图片服务器返回 HTTP {status or '未知'}。")

        content_type = response.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if not content_type.startswith("image/"):
            raise ImageConversionError("图片服务器返回了网页、JSON 或验证页面，而不是真实图片。")

        declared_length = _integer(response.headers.get("Content-Length"))
        if declared_length and declared_length > max_bytes:
            raise ImageConversionError("图片超过允许的大小限制。")

        total = 0
        with tempfile.SpooledTemporaryFile(max_size=2 * 1024 * 1024) as source:
            for chunk in response.iter_content(chunk_size=64 * 1024):
                if not chunk:
                    continue
                total += len(chunk)
                if total > max_bytes:
                    raise ImageConversionError("图片超过允许的大小限制。")
                source.write(chunk)
            if total < 32:
                raise ImageConversionError("图片响应过小，可能是错误占位内容。")
            source.seek(0)
            try:
                with Image.open(source) as opened:
                    opened.load()
                    detected = FORMAT_CONTENT_TYPES.get((opened.format or "").upper())
                    if not detected:
                        raise ImageConversionError("图片格式不在允许的预览格式中。")
            except (UnidentifiedImageError, OSError, ValueError, Image.DecompressionBombError) as exc:
                raise ImageConversionError("上游内容无法解码为有效图片，下载已取消。") from exc
            source.seek(0)
            return source.read(), detected
    finally:
        response.close()


def response_to_image_file(
    response,
    destination: Path,
    max_bytes: int,
    *,
    deadline: float | None = None,
) -> tuple[str, int]:
    """Stream and validate an upstream image without retaining the body in RAM."""
    destination = Path(destination)
    try:
        status = int(getattr(response, "status_code", 0) or 0)
        if status < 200 or status >= 300:
            raise ImageConversionError(f"图片服务器返回 HTTP {status or '未知'}。")
        content_type = response.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if not content_type.startswith("image/") or content_type == "image/svg+xml":
            raise ImageConversionError("图片服务器没有返回真实位图。")
        declared_length = _integer(response.headers.get("Content-Length"))
        if declared_length and declared_length > max_bytes:
            raise ImageConversionError("图片超过允许的大小限制。")

        total = 0
        with destination.open("wb") as handle:
            for chunk in response.iter_content(chunk_size=64 * 1024):
                if not chunk:
                    continue
                if deadline is not None and time.monotonic() >= deadline:
                    raise ImageConversionError("批量下载任务已超时。")
                total += len(chunk)
                if total > max_bytes:
                    raise ImageConversionError("图片超过允许的大小限制。")
                handle.write(chunk)
        if total < 32:
            raise ImageConversionError("图片响应过小，可能是错误占位内容。")
        try:
            with Image.open(destination) as opened:
                opened.verify()
                detected = FORMAT_CONTENT_TYPES.get((opened.format or "").upper())
                if not detected:
                    raise ImageConversionError("图片格式不在允许的下载格式中。")
        except (UnidentifiedImageError, OSError, ValueError, Image.DecompressionBombError) as exc:
            raise ImageConversionError("上游内容无法解码为有效图片，下载已取消。") from exc
        return detected, total
    except Exception:
        destination.unlink(missing_ok=True)
        raise
    finally:
        response.close()


def image_bytes_to_jpeg(body: bytes, quality: int = 95) -> bytes:
    try:
        with Image.open(io.BytesIO(body)) as opened:
            opened.load()
            image = ImageOps.exif_transpose(opened)
            rgb = _flatten_to_rgb(image)
            output = io.BytesIO()
            rgb.save(output, format="JPEG", quality=quality, optimize=True)
            return output.getvalue()
    except (UnidentifiedImageError, OSError, ValueError, Image.DecompressionBombError) as exc:
        raise ImageConversionError("图片无法转换为 JPEG。") from exc


def image_bytes_to_preview_jpeg(
    body: bytes, *, max_edge: int = 1080, quality: int = 88
) -> tuple[bytes, int, int]:
    """Create a display-sized JPEG; the original bytes are never used for downloads."""
    try:
        with Image.open(io.BytesIO(body)) as opened:
            opened.load()
            image = ImageOps.exif_transpose(opened)
            image.thumbnail((max_edge, max_edge), Image.Resampling.LANCZOS)
            rgb = _flatten_to_rgb(image)
            output = io.BytesIO()
            rgb.save(output, format="JPEG", quality=quality, optimize=True)
            return output.getvalue(), rgb.width, rgb.height
    except (UnidentifiedImageError, OSError, ValueError, Image.DecompressionBombError) as exc:
        raise ImageConversionError("图片无法生成安全的预览图。") from exc


def response_to_jpeg(response, max_bytes: int, quality: int = 95) -> bytes:
    body, _ = response_to_image_bytes(response, max_bytes)
    return image_bytes_to_jpeg(body, quality=quality)


def _flatten_to_rgb(image: Image.Image) -> Image.Image:
    has_alpha = image.mode in {"RGBA", "LA"} or (
        image.mode == "P" and "transparency" in image.info
    )
    if has_alpha:
        rgba = image.convert("RGBA")
        background = Image.new("RGB", rgba.size, (255, 255, 255))
        background.paste(rgba, mask=rgba.getchannel("A"))
        return background
    return image.convert("RGB")


def _integer(value: str | None) -> int | None:
    try:
        return int(value) if value else None
    except ValueError:
        return None
