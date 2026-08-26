from __future__ import annotations

import logging
import os
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from PIL import Image, ImageOps, UnidentifiedImageError

from services.image_converter import ImageConversionError


Image.MAX_IMAGE_PIXELS = 60_000_000


class IOSImagePrepareError(RuntimeError):
    """Raised when no safe candidate can be prepared for iOS Photos."""


@dataclass(frozen=True)
class PreparedIOSImage:
    path: Path
    content_type: str
    extension: str
    size: int
    width: int
    height: int


class IOSImagePreparer:
    """Stream one media-store image to SSD and normalize only when required."""

    def __init__(
        self,
        http_client: Any,
        temp_dir: Path,
        *,
        max_source_bytes: int,
        jpeg_quality: int = 95,
        chunk_bytes: int = 64 * 1024,
    ) -> None:
        self.http_client = http_client
        self.temp_dir = Path(temp_dir)
        self.temp_dir.mkdir(parents=True, exist_ok=True)
        self.max_source_bytes = int(max_source_bytes)
        self.jpeg_quality = max(80, min(int(jpeg_quality), 100))
        self.chunk_bytes = max(16 * 1024, min(int(chunk_bytes), 1024 * 1024))
        self.logger = logging.getLogger(__name__)

    def prepare(self, record: Any, index: int) -> PreparedIOSImage:
        failures: list[str] = []
        for candidate_index, candidate in record.ordered_candidates():
            source_path = self._temporary_path("source", ".part")
            response = None
            try:
                response = self.http_client.stream_media(
                    candidate.url,
                    candidate.referer or record.referer,
                    media_kind="image",
                    platform=record.platform or None,
                )
                status = int(getattr(response, "status_code", 0) or 0)
                if status < 200 or status >= 300:
                    raise IOSImagePrepareError(f"upstream_status_{status or 'unknown'}")
                content_type = str(response.headers.get("Content-Type", "")).split(";", 1)[0].strip().lower()
                if not content_type.startswith("image/") or content_type == "image/svg+xml":
                    raise IOSImagePrepareError("upstream_not_raster_image")
                declared = _positive_int(response.headers.get("Content-Length"))
                if declared and declared > self.max_source_bytes:
                    raise IOSImagePrepareError("source_too_large")

                total = 0
                with source_path.open("wb") as handle:
                    for chunk in self.http_client.iter_chunks(response, self.chunk_bytes):
                        if not chunk:
                            continue
                        total += len(chunk)
                        if total > self.max_source_bytes:
                            raise IOSImagePrepareError("source_too_large")
                        handle.write(chunk)
                response = None
                if total < 32:
                    raise IOSImagePrepareError("source_too_small")
                prepared = self._normalize(source_path)
                return prepared
            except (IOSImagePrepareError, ImageConversionError, UnidentifiedImageError, OSError, ValueError) as exc:
                failures.append(f"{candidate.source_field}:{type(exc).__name__}:{str(exc)[:120]}")
                self.logger.warning(
                    "iOS photo candidate failed candidate=%s error_type=%s",
                    candidate_index,
                    exc.__class__.__name__,
                )
            except Exception as exc:
                failures.append(f"{candidate.source_field}:{type(exc).__name__}")
                self.logger.warning(
                    "iOS photo candidate failed candidate=%s error_type=%s",
                    candidate_index,
                    exc.__class__.__name__,
                )
            finally:
                if response is not None:
                    try:
                        response.close()
                    except Exception:
                        pass
                source_path.unlink(missing_ok=True)
        detail = " | ".join(failures[-3:]) or "no_candidates"
        raise IOSImagePrepareError(f"all_candidates_failed: {detail}")

    def _normalize(self, source_path: Path) -> PreparedIOSImage:
        try:
            with Image.open(source_path) as opened:
                source_format = str(opened.format or "").upper()
                width, height = opened.size
                opened.verify()
        except (UnidentifiedImageError, OSError, ValueError, Image.DecompressionBombError) as exc:
            raise ImageConversionError("上游文件不是可验证的真实图片。") from exc

        if source_format not in {"JPEG", "PNG", "GIF", "WEBP", "AVIF", "HEIF", "HEIC"}:
            raise ImageConversionError(f"iOS 照片任务不支持 {source_format or '未知'} 格式。")

        try:
            with Image.open(source_path) as opened:
                orientation = int(opened.getexif().get(274, 1) or 1)
        except (OSError, ValueError):
            orientation = 1

        if source_format == "GIF" or (source_format in {"JPEG", "PNG"} and orientation == 1):
            extension = {"JPEG": "jpg", "PNG": "png", "GIF": "gif"}[source_format]
            content_type = {"JPEG": "image/jpeg", "PNG": "image/png", "GIF": "image/gif"}[source_format]
            final_path = self._temporary_path("prepared", f".{extension}")
            os.replace(source_path, final_path)
            return PreparedIOSImage(
                final_path,
                content_type,
                extension,
                final_path.stat().st_size,
                width,
                height,
            )

        try:
            with Image.open(source_path) as opened:
                opened.load()
                icc_profile = opened.info.get("icc_profile")
                transposed = ImageOps.exif_transpose(opened)
                width, height = transposed.size
                has_alpha = _has_alpha(transposed)
                output_format = "PNG" if has_alpha or source_format == "PNG" else "JPEG"
                extension = "png" if output_format == "PNG" else "jpg"
                content_type = "image/png" if output_format == "PNG" else "image/jpeg"
                final_path = self._temporary_path("prepared", f".{extension}")
                save_options: dict[str, Any] = {}
                if icc_profile:
                    save_options["icc_profile"] = icc_profile
                if output_format == "JPEG":
                    image = _flatten_to_rgb(transposed)
                    save_options.update(quality=self.jpeg_quality, optimize=True)
                else:
                    image = transposed
                    save_options.update(optimize=True)
                image.save(final_path, format=output_format, **save_options)
        except (UnidentifiedImageError, OSError, ValueError, Image.DecompressionBombError) as exc:
            final_path = locals().get("final_path")
            if isinstance(final_path, Path):
                final_path.unlink(missing_ok=True)
            raise ImageConversionError("图片无法准备为 iOS 照片兼容格式。") from exc

        return PreparedIOSImage(
            final_path,
            content_type,
            extension,
            final_path.stat().st_size,
            width,
            height,
        )

    def _temporary_path(self, prefix: str, suffix: str) -> Path:
        descriptor, name = tempfile.mkstemp(
            prefix=f"ios-photo-{prefix}-",
            suffix=suffix,
            dir=self.temp_dir,
        )
        os.close(descriptor)
        return Path(name)


def _has_alpha(image: Image.Image) -> bool:
    return image.mode in {"RGBA", "LA"} or (
        image.mode == "P" and "transparency" in image.info
    )


def _flatten_to_rgb(image: Image.Image) -> Image.Image:
    if _has_alpha(image):
        rgba = image.convert("RGBA")
        background = Image.new("RGB", rgba.size, (255, 255, 255))
        background.paste(rgba, mask=rgba.getchannel("A"))
        return background
    return image.convert("RGB")


def _positive_int(value: Any) -> int | None:
    try:
        number = int(value)
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None
