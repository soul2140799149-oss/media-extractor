# Media Extractor Linux deployment

This guide deploys the existing Flask application behind Gunicorn and Nginx. It does not purchase a server, connect to a remote host, configure DNS, or obtain certificates automatically.

## Architecture and constraints

- WSGI entry: `wsgi:app`; Gunicorn binds only to `127.0.0.1:8000`.
- Nginx is the only public HTTP/HTTPS listener.
- Media tokens and CandidatePlan records are in process memory. Keep `WORKERS=1`; the `gthread` worker uses eight threads. Multiple worker processes are unsafe until the store is migrated to a shared backend.
- X/Twitter public-post metadata uses the active `Syndication → FxTwitter → Playwright` chain.
- The application does not use SQLite or any permanent task-history database.
- Temporary ZIP files are created below `APP_TEMP_DIR` and deleted at response completion. iPhone photo-save jobs write prepared images below `IOS_PHOTO_TEMP_DIR`; job TTL cleanup and the cleanup timer remove expired application-owned files.

## 1. Package locally

If Git is available:

```bash
git status
git add .
git commit -m "Prepare production deployment"
git archive --format=tar.gz --output=media-extractor.tar.gz HEAD
```

Do not include `.env`, databases, cache, downloads, logs, certificates, cookies, or debug evidence in the archive.

## 2. Prepare Ubuntu/Debian

```bash
sudo apt update
sudo apt install -y python3 python3-venv python3-pip nginx ca-certificates ffmpeg
sudo useradd --system --home /opt/media-extractor --shell /usr/sbin/nologin mediaapp
sudo mkdir -p /opt/media-extractor
sudo mkdir -p /var/lib/media-extractor/{tmp,cache,downloads,ios-photo-tmp}
sudo mkdir -p /etc/media-extractor
sudo chown -R mediaapp:mediaapp /opt/media-extractor
sudo chown -R mediaapp:mediaapp /var/lib/media-extractor
sudo chown root:mediaapp /etc/media-extractor
sudo chmod 750 /opt/media-extractor /var/lib/media-extractor /etc/media-extractor
```

Upload and extract the source into `/opt/media-extractor`, then install Python dependencies:

```bash
sudo -u mediaapp python3 -m venv /opt/media-extractor/.venv
sudo -u mediaapp /opt/media-extractor/.venv/bin/pip install --upgrade pip
sudo -u mediaapp /opt/media-extractor/.venv/bin/pip install -r /opt/media-extractor/requirements.txt
```

The optional `scripts/bootstrap_ubuntu.sh` performs these local server preparation steps after review. It does not start the service without an environment file and does not install Docker, Node, browsers, Playwright, or TLS certificates.

## 3. Configure the environment

```bash
sudo cp /opt/media-extractor/.env.example /etc/media-extractor/media-extractor.env
sudo editor /etc/media-extractor/media-extractor.env
sudo chown root:mediaapp /etc/media-extractor/media-extractor.env
sudo chmod 640 /etc/media-extractor/media-extractor.env
```

Replace `SECRET_KEY=change-me` with a persistent random value:

```bash
python3 -c "import secrets; print(secrets.token_hex(32))"
```

Keep these settings:

```dotenv
FLASK_ENV=production
HOST=127.0.0.1
PORT=8000
WORKERS=1
GUNICORN_THREADS=8
TIMEOUT=3600
TRUST_PROXY_HEADERS=true
APP_DATA_DIR=/var/lib/media-extractor
APP_TEMP_DIR=/var/lib/media-extractor/tmp
APP_CACHE_DIR=/var/lib/media-extractor/cache
APP_DOWNLOAD_DIR=/var/lib/media-extractor/downloads
IOS_PHOTO_TEMP_DIR=/var/lib/media-extractor/ios-photo-tmp
IOS_PHOTO_SAVE_ENABLED=true
PHOTO_SAVE_ALLOW_HTTP=false
IOS_PHOTO_JOB_MAX_IMAGES=50
IOS_PHOTO_JOB_MAX_TOTAL_BYTES=524288000
IOS_PHOTO_JOB_TTL_SECONDS=1800
PHOTO_SAVE_MANIFEST_READ_LIMIT=3
IOS_PHOTO_PREPARE_WORKERS=2
TWITTER_ENABLED=true
MAX_VIDEO_BYTES=8589934592
VIDEO_STREAM_CHUNK_BYTES=1048576
MAX_CONCURRENT_VIDEO_STREAMS=2
```

Leave platform Cookie variables empty unless a future, explicitly authorized workflow requires them. Never put Cookie values in source control, systemd units, logs, HTML, or API responses.

## 4. Test Gunicorn and health

```bash
cd /opt/media-extractor
sudo -u mediaapp env $(sudo grep -v '^#' /etc/media-extractor/media-extractor.env | xargs) \
  /opt/media-extractor/.venv/bin/gunicorn -c gunicorn.conf.py wsgi:app
```

From another shell:

```bash
curl -i http://127.0.0.1:8000/healthz
```

Expected status is HTTP 200 with service `media-extractor`. Stop this foreground smoke test before installing systemd.

## 5. Install systemd services

```bash
sudo cp deploy/media-extractor.service /etc/systemd/system/
sudo cp deploy/media-extractor-cleanup.service /etc/systemd/system/
sudo cp deploy/media-extractor-cleanup.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now media-extractor
sudo systemctl enable --now media-extractor-cleanup.timer
sudo systemctl status media-extractor
sudo systemctl status media-extractor-cleanup.timer
```

The service runs as `mediaapp`, writes only below `/var/lib/media-extractor`, and sends logs to journald.

## 6. Install Nginx and HTTPS

First edit the placeholder domain:

```bash
sudo cp deploy/nginx-media-extractor.conf /etc/nginx/sites-available/media-extractor
sudo editor /etc/nginx/sites-available/media-extractor
sudo ln -s /etc/nginx/sites-available/media-extractor /etc/nginx/sites-enabled/media-extractor
sudo nginx -t
sudo systemctl reload nginx
curl -i http://127.0.0.1/healthz
```

Point the domain A/AAAA records at the server and verify ordinary HTTP first. Then install Certbot or use the server provider's HTTPS feature. For example:

```bash
sudo apt install -y certbot python3-certbot-nginx
sudo certbot --nginx -d example.com
sudo nginx -t
sudo systemctl reload nginx
```

TLS is terminated by Nginx, not implemented in Python. HTTPS is required for reliable PWA, Service Worker, and iPhone home-screen behavior.

Open only ports 22, 80, and 443 in the firewall. Restrict SSH sources when possible. Do not expose port 8000, SQLite, Flask debug, or any other diagnostic port.

## 7. Verification and operations

```bash
curl -i http://127.0.0.1:8000/healthz
curl -i http://127.0.0.1/healthz
journalctl -u media-extractor -n 100 --no-pager
journalctl -u media-extractor -f
sudo systemctl restart media-extractor
python scripts/cleanup_temp.py --dry-run
```

Nginx forwards `Host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto`, `Range`, and `If-Range`. Dynamic API and media routes use `no-store`; media proxy buffering is disabled. Static assets may be cached for one hour.

## 8. Update and rollback

Update:

```bash
sudo systemctl stop media-extractor
# Back up /etc/media-extractor/media-extractor.env and any future database file.
# Replace the source while preserving /var/lib/media-extractor.
sudo -u mediaapp /opt/media-extractor/.venv/bin/pip install -r /opt/media-extractor/requirements.txt
sudo systemctl start media-extractor
sudo systemctl status media-extractor
curl -i http://127.0.0.1:8000/healthz
```

Rollback by retaining the previous source archive, stopping the service, restoring that archive, reinstalling its dependency versions, and starting and checking `/healthz`. Do not delete the environment file or application data during rollback.

## Known production limitations

- In-memory tokens require one Gunicorn worker process. Restarting the process invalidates outstanding tokens.
- Platform page changes, anti-bot responses, expired public links, and CDN restrictions can still affect parsing.
- Gunicorn is for Linux/Unix. Test it on the target Linux server; it is not supported as a native Windows production server.
- Public deployment needs rate limiting, monitoring, backups, and server egress/security policy appropriate to the operator.
