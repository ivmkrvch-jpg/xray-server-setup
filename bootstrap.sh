#!/bin/bash
# Скачивает xray-server-setup на VPS и запускает установку.
#
# На чистом Debian/Ubuntu (root):
#   curl -fsSL https://raw.githubusercontent.com/ivmkrvch-jpg/xray-server-setup/main/bootstrap.sh -o /tmp/xray-bootstrap.sh
#   sudo EMAIL=you@example.com DOMAIN=vpn.example.com bash /tmp/xray-bootstrap.sh
#
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/ivmkrvch-jpg/xray-server-setup.git}"
REPO_BRANCH="${REPO_BRANCH:-main}"
INSTALL_DIR="${INSTALL_DIR:-/opt/xray-server-setup}"

if [[ -z "${BASH_VERSION:-}" ]]; then
  echo "Запустите через bash" >&2
  exit 1
fi
if [[ $EUID -ne 0 ]]; then
  echo "Нужен root: sudo EMAIL=... DOMAIN=... bash $0" >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
if command -v apt-get >/dev/null 2>&1; then
  apt-get -o DPkg::Lock::Timeout=180 update -qq
  apt-get -o DPkg::Lock::Timeout=180 install -y -qq ca-certificates curl git
else
  echo "Нужен Debian/Ubuntu с apt" >&2
  exit 1
fi

if [[ -d "$INSTALL_DIR/.git" ]]; then
  git -C "$INSTALL_DIR" fetch --depth 1 origin "$REPO_BRANCH"
  git -C "$INSTALL_DIR" checkout -f "$REPO_BRANCH"
  git -C "$INSTALL_DIR" reset --hard "origin/$REPO_BRANCH"
else
  rm -rf "$INSTALL_DIR"
  git clone --depth 1 --branch "$REPO_BRANCH" "$REPO_URL" "$INSTALL_DIR"
fi

cd "$INSTALL_DIR"
exec bash ./install-server.sh
