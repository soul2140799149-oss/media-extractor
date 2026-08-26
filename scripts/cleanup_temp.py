#!/usr/bin/env python3
"""Remove expired application-owned temporary files without following symlinks."""

from __future__ import annotations

import argparse
import logging
import sys
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[1]
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from config import load_environment_config
from services.maintenance import cleanup_expired_files


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="Report without deleting files")
    args = parser.parse_args()
    config = load_environment_config()
    logging.basicConfig(
        level=getattr(logging, str(config["LOG_LEVEL"]).upper(), logging.WARNING),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    roots = [
        Path(config["APP_TEMP_DIR"]),
        Path(config["APP_CACHE_DIR"]),
        Path(config["APP_DOWNLOAD_DIR"]),
        Path(config["IOS_PHOTO_TEMP_DIR"]),
        Path(config["APP_LOG_DIR"]),
    ]
    examined, removed = cleanup_expired_files(
        roots,
        ttl_hours=int(config["TEMP_FILE_TTL_HOURS"]),
        dry_run=args.dry_run,
    )
    print(f"Cleanup complete: examined={examined} matched={removed} dry_run={args.dry_run}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
