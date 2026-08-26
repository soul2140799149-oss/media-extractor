"""Run the Flask service without allocating a Windows console window."""

from __future__ import annotations

import os
import sys
import traceback
from pathlib import Path


PROJECT_ROOT = Path(__file__).resolve().parent.parent
STARTUP_ERROR_LOG = PROJECT_ROOT / "service.startup-error.log"


def _detach_standard_streams() -> None:
    # pythonw normally exposes no console streams.  Give Flask/logging valid
    # sinks so startup messages cannot crash the process or open a terminal.
    sink = open(os.devnull, "w", encoding="utf-8")
    sys.stdout = sink
    sys.stderr = sink


def main() -> None:
    os.chdir(PROJECT_ROOT)
    sys.path.insert(0, str(PROJECT_ROOT))
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    os.environ.setdefault("PYTHONUNBUFFERED", "1")
    os.environ.setdefault("LOG_TO_FILE", "true")
    os.environ.setdefault("LOG_LEVEL", "WARNING")
    _detach_standard_streams()

    try:
        from app import app

        app.run(
            host=str(app.config["HOST"]),
            port=int(app.config["PORT"]),
            debug=False,
            use_reloader=False,
        )
    except BaseException:
        STARTUP_ERROR_LOG.write_text(traceback.format_exc(), encoding="utf-8")
        raise


if __name__ == "__main__":
    main()
