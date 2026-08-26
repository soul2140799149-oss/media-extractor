from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests" / "fixtures"
MANIFEST = FIXTURES / "ios-parity.json"
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from parsers import DouyinParser, XiaohongshuParser
from services.http_client import PageResponse


class FixtureClient:
    def __init__(self, filename: str):
        self.filename = filename

    def fetch_page(self, url: str, referer: str | None = None) -> PageResponse:
        return PageResponse(
            url=url,
            body=(FIXTURES / self.filename).read_bytes(),
            content_type="text/html; charset=utf-8",
        )


def normalize(result, source_url: str) -> dict:
    return {
        "platform": result.platform,
        "sourceURL": source_url,
        "resolvedURL": result.canonical_url,
        "title": result.title,
        "author": result.author,
        "contentType": result.content_type,
        "images": [
            {
                "index": asset.index,
                "candidates": [
                    {
                        "url": candidate.url,
                        "sourceField": candidate.source_field,
                        "priority": candidate.priority,
                    }
                    for candidate in asset.candidates
                ],
                "liveVideoCandidates": [candidate.url for candidate in asset.live_video_candidates],
            }
            for asset in result.image_assets
        ],
        "videos": [
            {
                "variants": [candidate.url for candidate in asset.candidates],
                "downloadVariants": [candidate.url for candidate in asset.download_candidates],
            }
            for asset in result.video_assets
        ],
        "livePhotos": [
            {
                "imageIndex": asset.index,
                "imageCandidates": [candidate.url for candidate in asset.candidates],
                "videoCandidates": [candidate.url for candidate in asset.live_video_candidates],
            }
            for asset in result.image_assets
            if asset.live_video_candidates
        ],
    }


def build_manifest() -> dict:
    douyin_url = "https://v.douyin.com/abc/"
    xhs_url = "https://xhslink.com/a"
    return {
        "douyin": normalize(
            DouyinParser(FixtureClient("douyin.html")).parse(douyin_url),
            douyin_url,
        ),
        "xiaohongshu": normalize(
            XiaohongshuParser(FixtureClient("xiaohongshu.html")).parse(xhs_url),
            xhs_url,
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    generated = build_manifest()
    if args.check:
        current = json.loads(MANIFEST.read_text(encoding="utf-8"))
        if current != generated:
            print("ios-parity.json is out of date")
            return 1
        print("ios-parity.json matches current Python parser behavior")
        return 0
    print(json.dumps(generated, ensure_ascii=False, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
