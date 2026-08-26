"""Start Media Extractor silently and keep its LAN base URL current."""

from __future__ import annotations

import os
import socket
import subprocess
import time
import urllib.error
import urllib.request
import webbrowser
from pathlib import Path


PROJECT_ROOT = Path(__file__).resolve().parent.parent
ENV_PATH = PROJECT_ROOT / ".env"
TASK_NAME = "MediaExtractorService"
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def _read_env() -> tuple[list[str], dict[str, str]]:
    lines = ENV_PATH.read_text(encoding="utf-8").splitlines()
    values: dict[str, str] = {}
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        key, value = stripped.split("=", 1)
        values[key.strip()] = value.strip()
    return lines, values


def _port(values: dict[str, str]) -> int:
    try:
        value = int(values.get("PORT", "5000"))
    except ValueError:
        return 5000
    return value if 1 <= value <= 65535 else 5000


def _current_lan_ipv4() -> str | None:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        address = sock.getsockname()[0]
        return address if address and not address.startswith("127.") else None
    except OSError:
        return None
    finally:
        sock.close()


def _update_lan_base_url(lines: list[str], values: dict[str, str], port: int) -> bool:
    if values.get("PHOTO_SAVE_ALLOW_HTTP", "").lower() not in {"1", "true", "yes", "on"}:
        return False
    address = _current_lan_ipv4()
    if not address:
        return False
    expected = f"http://{address}:{port}"
    if values.get("APP_BASE_URL") == expected:
        return False

    replaced = False
    updated: list[str] = []
    for line in lines:
        if line.lstrip().startswith("APP_BASE_URL="):
            updated.append(f"APP_BASE_URL={expected}")
            replaced = True
        else:
            updated.append(line)
    if not replaced:
        updated.append(f"APP_BASE_URL={expected}")
    temporary = ENV_PATH.with_suffix(".env.tmp")
    temporary.write_text("\n".join(updated) + "\n", encoding="utf-8")
    os.replace(temporary, ENV_PATH)
    return True


def _healthy(port: int) -> bool:
    try:
        with urllib.request.urlopen(
            f"http://127.0.0.1:{port}/healthz",
            timeout=1.0,
        ) as response:
            return response.status == 200
    except (OSError, urllib.error.URLError):
        return False


def _task(action: str, *, required: bool = True) -> bool:
    result = subprocess.run(
        ["schtasks.exe", action, "/TN", TASK_NAME],
        cwd=PROJECT_ROOT,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        creationflags=NO_WINDOW,
        check=False,
    )
    if required and result.returncode != 0:
        raise RuntimeError(f"Windows task {TASK_NAME} could not be started")
    return result.returncode == 0


def _wait_for_health(port: int, timeout: float = 30.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if _healthy(port):
            return True
        time.sleep(0.25)
    return False


def _show_error(message: str) -> None:
    try:
        import ctypes

        ctypes.windll.user32.MessageBoxW(0, message, "Media Extractor", 0x10)
    except Exception:
        pass


def main() -> None:
    try:
        lines, values = _read_env()
        port = _port(values)
        base_changed = _update_lan_base_url(lines, values, port)

        if base_changed or not _healthy(port):
            _task("/End", required=False)
            stop_deadline = time.monotonic() + 10.0
            while _healthy(port) and time.monotonic() < stop_deadline:
                time.sleep(0.2)
            _task("/Run")

        if not _wait_for_health(port):
            raise RuntimeError("Service did not become ready within 30 seconds")
        webbrowser.open(f"http://127.0.0.1:{port}/")
    except Exception as exc:
        _show_error(str(exc))


if __name__ == "__main__":
    main()
