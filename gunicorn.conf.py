from __future__ import annotations

import os


bind = os.getenv("GUNICORN_BIND", f"127.0.0.1:{int(os.getenv('PORT', '8000'))}")
# Tokens live in process memory, so the safe default is one threaded worker.
# Increase only after replacing MediaStore with a short-lived shared store.
requested_workers = int(os.getenv("WORKERS", "1"))
if requested_workers != 1:
    raise RuntimeError(
        "WORKERS must remain 1 while media tokens and CandidatePlan records use in-process memory"
    )
workers = 1
threads = int(os.getenv("GUNICORN_THREADS", "8"))
worker_class = "gthread"
timeout = int(os.getenv("TIMEOUT", "3600"))
graceful_timeout = 30
keepalive = 5
accesslog = "-"
errorlog = "-"
loglevel = os.getenv("LOG_LEVEL", "INFO").lower()
capture_output = True
preload_app = False
