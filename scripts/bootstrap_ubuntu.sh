#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -eq 0 ]]; then
  echo "Run this script as a regular sudo-enabled administrator, not as root." >&2
  exit 1
fi
if ! sudo -v; then
  echo "This script requires sudo access." >&2
  exit 1
fi

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_ROOT=/opt/media-extractor
DATA_ROOT=/var/lib/media-extractor
CONFIG_ROOT=/etc/media-extractor
ENV_FILE="${CONFIG_ROOT}/media-extractor.env"
STAMP="$(date +%Y%m%d-%H%M%S)"

sudo apt update
sudo apt install -y python3 python3-venv python3-pip nginx ca-certificates ffmpeg

if ! id mediaapp >/dev/null 2>&1; then
  sudo useradd --system --home "${APP_ROOT}" --shell /usr/sbin/nologin mediaapp
fi

sudo install -d -o mediaapp -g mediaapp -m 0750 "${APP_ROOT}"
sudo install -d -o mediaapp -g mediaapp -m 0750 \
  "${DATA_ROOT}" "${DATA_ROOT}/tmp" "${DATA_ROOT}/cache" "${DATA_ROOT}/downloads"
sudo install -d -o root -g mediaapp -m 0750 "${CONFIG_ROOT}"

sudo tar --exclude=.git --exclude=.env --exclude=.venv --exclude=debug \
  --exclude=__pycache__ --exclude=.pytest_cache -C "${PROJECT_ROOT}" -cf - . \
  | sudo tar -C "${APP_ROOT}" -xf -
sudo chown -R mediaapp:mediaapp "${APP_ROOT}"
sudo -u mediaapp python3 -m venv "${APP_ROOT}/.venv"
sudo -u mediaapp "${APP_ROOT}/.venv/bin/pip" install --upgrade pip
sudo -u mediaapp "${APP_ROOT}/.venv/bin/pip" install -r "${APP_ROOT}/requirements.txt"

for unit in media-extractor.service media-extractor-cleanup.service media-extractor-cleanup.timer; do
  target="/etc/systemd/system/${unit}"
  if [[ -e "${target}" ]]; then
    sudo cp -a "${target}" "${target}.${STAMP}.bak"
  fi
  sudo cp "${APP_ROOT}/deploy/${unit}" "${target}"
done

NGINX_TARGET=/etc/nginx/sites-available/media-extractor
if [[ -e "${NGINX_TARGET}" ]]; then
  sudo cp -a "${NGINX_TARGET}" "${NGINX_TARGET}.${STAMP}.bak"
fi
sudo cp "${APP_ROOT}/deploy/nginx-media-extractor.conf" "${NGINX_TARGET}"
sudo ln -sfn "${NGINX_TARGET}" /etc/nginx/sites-enabled/media-extractor
sudo nginx -t
sudo systemctl daemon-reload

echo
echo "Files are installed, but the application was not started."
if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Next: copy ${APP_ROOT}/.env.example to ${ENV_FILE}, edit all example values, then chmod 0640 it."
fi
echo "Replace example.com in ${NGINX_TARGET}, verify nginx -t, then enable the service and cleanup timer."
echo "See ${APP_ROOT}/README_DEPLOY.md for the remaining commands."
