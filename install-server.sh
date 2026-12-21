#!/bin/bash
# Одношаговая установка личного Xray-сервера:
#   Xrayebator (VLESS Reality) + маскировка self-steal + веб-панель.
# Основа: https://github.com/howdeploy/Xrayebator
#
# Запуск на чистом Debian 12/13 или Ubuntu 22.04/24.04 (root, systemd, KVM):
#   sudo EMAIL=you@example.com DOMAIN=example.com bash install-server.sh
#
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info() { echo -e "${CYAN}→${NC} $*"; }
ok() { echo -e "${GREEN}✓${NC} $*"; }
warn() { echo -e "${YELLOW}⚠${NC} $*"; }
die() { echo -e "${RED}✗${NC} $*" >&2; exit 1; }

GITHUB_USER="${GITHUB_USER:-howdeploy}"
GITHUB_REPO="${GITHUB_REPO:-Xrayebator}"
GITHUB_BRANCH="${GITHUB_BRANCH:-main}"
RAW_BASE="https://raw.githubusercontent.com/${GITHUB_USER}/${GITHUB_REPO}/${GITHUB_BRANCH}"

EMAIL="${EMAIL:-}"
DOMAIN="${DOMAIN:-}"
WITHOUT_EMAIL="${WITHOUT_EMAIL:-0}"
SKIP_SELFSTEAL="${SKIP_SELFSTEAL:-0}"
FORCE_DNS="${FORCE_DNS:-0}"
DEPLOY_PQ="${DEPLOY_PQ:-0}"
PANEL_USER="${PANEL_USER:-admin}"
PANEL_PASSWORD="${PANEL_PASSWORD:-}"
PANEL_PORT="${PANEL_PORT:-}"
INFO_FILE="${INFO_FILE:-/root/xray-setup-info.txt}"
PANEL_ROOT="/opt/xray-server-panel"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -z "${BASH_VERSION:-}" ]]; then
  die "Запустите через bash"
fi
[[ $EUID -eq 0 ]] || die "Нужен root: sudo bash $0"
[[ -f /etc/debian_version ]] || command -v apt-get >/dev/null || die "Только Debian/Ubuntu"
command -v systemctl >/dev/null && [[ -d /run/systemd/system ]] || die "Нужен systemd (KVM-VPS, не OpenVZ/Docker)"

if [[ -z "$EMAIL" && "$WITHOUT_EMAIL" != "1" ]]; then
  die "Укажите EMAIL=admin@example.com или WITHOUT_EMAIL=1"
fi
if [[ -n "$EMAIL" && ! "$EMAIL" =~ ^[^@]+@[^@]+\.[^@]+$ ]]; then
  die "Некорректный EMAIL"
fi
if [[ -n "$DOMAIN" && ! "$DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]]; then
  die "Некорректный DOMAIN"
fi

export DEBIAN_FRONTEND=noninteractive
apt-get -o DPkg::Lock::Timeout=180 update -qq
apt-get -o DPkg::Lock::Timeout=180 install -y -qq ca-certificates curl wget jq openssl python3 qrencode ufw unzip uuid-runtime

rand_port() {
  local p
  for _ in $(seq 1 40); do
    p=$((31000 + RANDOM % 4000))
    if ! ss -lntu | awk '{print $5}' | grep -qE ":${p}\$"; then
      echo "$p"
      return 0
    fi
  done
  echo "32417"
}

rand_pass() {
  openssl rand -base64 18 | tr -d '/+=' | head -c 20
}

get_ip() {
  curl -fsS --max-time 8 https://api.ipify.org 2>/dev/null \
    || curl -fsS --max-time 8 https://ifconfig.me 2>/dev/null \
    || hostname -I | awk '{print $1}'
}

SERVER_IP="$(get_ip || true)"
[[ -n "$PANEL_PASSWORD" ]] || PANEL_PASSWORD="$(rand_pass)"
[[ -n "$PANEL_PORT" ]] || PANEL_PORT="$(rand_port)"
PANEL_PASS_HASH="$(printf '%s' "$PANEL_PASSWORD" | sha256sum | awk '{print $1}')"
PANEL_SESSION_SECRET="$(openssl rand -hex 32)"

echo
echo -e "${GREEN}Xray server setup${NC}  (Xrayebator + Reality + панель)"
echo "  IP:     ${SERVER_IP:-unknown}"
echo "  email:  ${EMAIL:-<without-email>}"
echo "  domain: ${DOMAIN:-<нет, маскировка через чужой SNI>}"
echo "  panel:  порт ${PANEL_PORT}"
echo

# ── 1. Xrayebator ──────────────────────────────────────────
if [[ ! -x /usr/local/bin/xrayebator ]]; then
  info "Скачиваю официальный install.sh Xrayebator"
  TMP_INSTALL="$(mktemp /tmp/xrayebator-install.XXXXXX.sh)"
  curl -fsSL --connect-timeout 15 --max-time 60 "${RAW_BASE}/install.sh" -o "$TMP_INSTALL"
  head -n 1 "$TMP_INSTALL" | grep -q '^#!/bin/bash' || die "install.sh не похож на bash-скрипт"
  bash -n "$TMP_INSTALL" || die "install.sh не проходит bash -n"
  info "Ставлю Xray-core, systemd, ключи Reality, UFW"
  bash "$TMP_INSTALL"
  rm -f "$TMP_INSTALL"
else
  ok "Xrayebator уже установлен, шаг install.sh пропускаю"
fi
command -v xrayebator >/dev/null || die "xrayebator не появился в PATH"

# ── 2. Quickstart: HAPP-профиль + HTTPS-подписка ───────────
info "Автонастройка профилей и подписки (quickstart)"
if [[ -f /usr/local/etc/xray/.subscription_installed && "${FORCE_QUICKSTART:-0}" != "1" ]]; then
  warn "Подписка уже есть — quickstart пропускаю (FORCE_QUICKSTART=1 чтобы перезапустить)"
  SUB_URL="$(xrayebator inspect --json 2>/dev/null | jq -r '.subscription_url // empty' || true)"
else
QS_ARGS=()
if [[ "$WITHOUT_EMAIL" == "1" ]]; then
  QS_ARGS+=(--without-email)
else
  QS_ARGS+=(--email "$EMAIL")
fi
[[ "$DEPLOY_PQ" == "1" ]] && QS_ARGS+=(--pq)
if [[ -n "${DNS01_DOMAIN:-}" ]]; then
  QS_ARGS+=(--dns01-domain "$DNS01_DOMAIN" --dns01-provider "${DNS01_PROVIDER:?укажите DNS01_PROVIDER}")
  [[ -n "${DNS01_TOKEN:-}" ]] && QS_ARGS+=(--dns01-token "$DNS01_TOKEN")
fi
set +e
QUICK_JSON="$(xrayebator quickstart "${QS_ARGS[@]}" 2>/tmp/xray-quickstart.err)"
QS_RC=$?
set -e
echo "$QUICK_JSON" | jq . >/dev/null 2>&1 || true
if [[ $QS_RC -ne 0 ]]; then
  warn "quickstart вернул код $QS_RC, смотри /tmp/xray-quickstart.err"
  tail -40 /tmp/xray-quickstart.err || true
  echo "$QUICK_JSON" | tail -20
  die "quickstart не завершился"
fi
ok "quickstart готов"
SUB_URL="$(echo "$QUICK_JSON" | jq -r '.subscription_url // empty' 2>/dev/null || true)"
fi

# ── 3. Self-steal маскировка ───────────────────────────────
apply_selfsteal() {
  local domain="$1" email_addr="$2" template="${3:-simple}"
  local resolved
  resolved="$(getent hosts "$domain" 2>/dev/null | awk '{print $1}' | head -1 || true)"
  if [[ -n "$resolved" && -n "$SERVER_IP" && "$resolved" != "$SERVER_IP" && "$FORCE_DNS" != "1" ]]; then
    die "DNS $domain → $resolved, а VPS IP = $SERVER_IP. Поправьте A-запись или FORCE_DNS=1"
  fi

  set +u
  # shellcheck disable=SC1091
  source /usr/local/bin/xrayebator
  set -u
  PRIVATE_KEY="$(cat /usr/local/etc/xray/.private_key)"
  PUBLIC_KEY="$(cat /usr/local/etc/xray/.public_key)"
  SERVER_IP="$(get_server_ip 2>/dev/null || echo "$SERVER_IP")"

  apt-get -o DPkg::Lock::Timeout=180 install -y nginx certbot python3-certbot-nginx >/dev/null
  local certbot_bin
  if [[ -x /snap/bin/certbot ]]; then certbot_bin=/snap/bin/certbot
  else certbot_bin="$(command -v certbot)"; fi
  [[ -x "$certbot_bin" ]] || die "certbot не найден"

  local webroot="/var/www/xrayebator-selfsteal-acme"
  local stub_root="/var/www/xrayebator-reality-stub"
  mkdir -p "$webroot/.well-known/acme-challenge"
  chmod -R 755 "$webroot"
  _selfsteal_write_template "$template" "$domain" "$stub_root"

  cat > /etc/nginx/sites-available/xrayebator-selfsteal <<NGINX_HTTP
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};
    location ^~ /.well-known/acme-challenge/ {
        root ${webroot};
        default_type text/plain;
    }
    location / { return 404; }
}
NGINX_HTTP
  ln -sf /etc/nginx/sites-available/xrayebator-selfsteal /etc/nginx/sites-enabled/xrayebator-selfsteal
  rm -f /etc/nginx/sites-enabled/default
  nginx -t >/tmp/nginx-selfsteal.log 2>&1 || { cat /tmp/nginx-selfsteal.log; die "nginx -t failed"; }
  systemctl enable --now nginx >/dev/null
  systemctl reload nginx

  if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
    limit_firewall_port 80 tcp || warn "не удалось открыть 80/tcp в UFW"
  fi

  local cert_args=(-m "$email_addr" --agree-tos --non-interactive)
  if [[ -z "$email_addr" ]]; then
    cert_args=(--register-unsafely-without-email --agree-tos --non-interactive)
  fi
  info "Выпускаю Let's Encrypt для $domain (маскировочный сайт)"
  if ! "$certbot_bin" certonly --cert-name "$domain" --webroot --webroot-path "$webroot" -d "$domain" \
      "${cert_args[@]}" --deploy-hook "systemctl reload nginx" >/tmp/certbot-selfsteal.log 2>&1; then
    tail -30 /tmp/certbot-selfsteal.log || true
    die "certbot не выдал сертификат. Нужна A-запись домена на ${SERVER_IP}"
  fi
  _certbot_register "$domain" 2>/dev/null || true

  local cert_dir="/etc/letsencrypt/live/${domain}"
  [[ -f "$cert_dir/fullchain.pem" ]] || die "нет $cert_dir/fullchain.pem"

  cat > /etc/nginx/sites-available/xrayebator-selfsteal <<NGINX_TLS
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};
    location ^~ /.well-known/acme-challenge/ {
        root ${webroot};
        default_type text/plain;
    }
    location / { return 404; }
}
server {
    listen ${SELFSTEAL_DEST} ssl http2;
    server_name ${domain};
    ssl_certificate ${cert_dir}/fullchain.pem;
    ssl_certificate_key ${cert_dir}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    root ${stub_root};
    index index.html;
    add_header X-Robots-Tag "noindex, nofollow, nosnippet" always;
    location / { try_files \$uri /index.html; }
}
NGINX_TLS
  nginx -t >/tmp/nginx-selfsteal.log 2>&1 || { cat /tmp/nginx-selfsteal.log; die "nginx TLS failed"; }
  systemctl reload nginx
  _selfsteal_apply_to_reality_inbounds "$domain" || die "не удалось применить dest/SNI к Reality"
  echo "$domain" > "$SELFSTEAL_DOMAIN_FILE"
  echo "$template" > "$SELFSTEAL_TEMPLATE_FILE"
  echo "$SELFSTEAL_DEST" > "$SELFSTEAL_DEST_FILE"
  chmod 644 "$SELFSTEAL_DOMAIN_FILE" "$SELFSTEAL_TEMPLATE_FILE" "$SELFSTEAL_DEST_FILE"
  ok "Маскировка: Reality dest=${SELFSTEAL_DEST}, SNI=${domain}"
}

if [[ -n "$DOMAIN" && "$SKIP_SELFSTEAL" != "1" ]]; then
  info "Включаю self-steal маскировку для $DOMAIN"
  apply_selfsteal "$DOMAIN" "$EMAIL" simple
else
  warn "Self-steal пропущен. Reality маскируется под чужой TLS (SNI из списка Xrayebator)."
fi

# ── 4. Веб-панель ──────────────────────────────────────────
info "Ставлю веб-панель на 127.0.0.1 (снаружи — порт ${PANEL_PORT})"
mkdir -p "$PANEL_ROOT"
if [[ -f "$SCRIPT_DIR/panel/panel.py" ]]; then
  install -m 755 "$SCRIPT_DIR/panel/panel.py" "$PANEL_ROOT/panel.py"
else
  die "Рядом со скриптом нет panel/panel.py — скопируйте каталог server-setup целиком"
fi

umask 077
cat > "${PANEL_ROOT}/panel.env" <<ENV
PANEL_BIND=127.0.0.1
PANEL_PORT_INTERNAL=18080
PANEL_USER=${PANEL_USER}
PANEL_PASSWORD_SHA256=${PANEL_PASS_HASH}
PANEL_SESSION_SECRET=${PANEL_SESSION_SECRET}
XRAYEBATOR_BIN=/usr/local/bin/xrayebator
ENV
chmod 600 "${PANEL_ROOT}/panel.env"

cat > /etc/systemd/system/xray-server-panel.service <<UNIT
[Unit]
Description=Xray server web panel (Xrayebator frontend)
After=network.target xray.service
Wants=xray.service

[Service]
Type=simple
EnvironmentFile=${PANEL_ROOT}/panel.env
ExecStart=/usr/bin/python3 ${PANEL_ROOT}/panel.py
Restart=on-failure
RestartSec=3
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
UNIT

apt-get -o DPkg::Lock::Timeout=180 install -y nginx >/dev/null
PANEL_SSL_BLOCK=""
if [[ -n "$DOMAIN" && -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]]; then
  PANEL_SSL_BLOCK="ssl_certificate /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${DOMAIN}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;"
  PANEL_LISTEN="listen ${PANEL_PORT} ssl http2;"
  PANEL_SCHEME="https"
else
  PANEL_LISTEN="listen ${PANEL_PORT};"
  PANEL_SCHEME="http"
fi

cat > /etc/nginx/sites-available/xray-server-panel <<NGINX_PANEL
server {
    ${PANEL_LISTEN}
    server_name ${DOMAIN:-_};
    ${PANEL_SSL_BLOCK}
    add_header X-Frame-Options DENY always;
    add_header X-Content-Type-Options nosniff always;
    location / {
        proxy_pass http://127.0.0.1:18080;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_read_timeout 180s;
    }
}
NGINX_PANEL
ln -sf /etc/nginx/sites-available/xray-server-panel /etc/nginx/sites-enabled/xray-server-panel
nginx -t >/tmp/nginx-panel.log 2>&1 || { cat /tmp/nginx-panel.log; die "nginx panel config failed"; }
systemctl reload nginx
systemctl daemon-reload
systemctl enable --now xray-server-panel.service

if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow "${PANEL_PORT}/tcp" >/dev/null || true
fi

PANEL_HOST="${DOMAIN:-$SERVER_IP}"
PANEL_URL="${PANEL_SCHEME}://${PANEL_HOST}:${PANEL_PORT}/"

systemctl is-active --quiet xray && ok "Xray запущен" || warn "Xray ещё не active — проверьте journalctl -u xray"
systemctl is-active --quiet xray-server-panel && ok "Панель запущена" || warn "панель не active"

umask 077
{
  echo "Xray server setup"
  echo "date:        $(date -Is)"
  echo "vps_ip:      ${SERVER_IP}"
  echo "domain:      ${DOMAIN:-none}"
  echo "panel_url:   ${PANEL_URL}"
  echo "panel_user:  ${PANEL_USER}"
  echo "panel_pass:  ${PANEL_PASSWORD}"
  echo "subscription:${SUB_URL}"
  echo "cli:         sudo xrayebator"
} > "$INFO_FILE"
chmod 600 "$INFO_FILE"

echo
echo -e "${GREEN}╔══════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║  Установка закончена                         ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════════╝${NC}"
echo
echo -e "  Панель:     ${YELLOW}${PANEL_URL}${NC}"
echo -e "  Логин:      ${YELLOW}${PANEL_USER}${NC}"
echo -e "  Пароль:     ${YELLOW}${PANEL_PASSWORD}${NC}"
[[ -n "$SUB_URL" ]] && echo -e "  Подписка:   ${YELLOW}${SUB_URL}${NC}"
echo -e "  Сохранено:  ${CYAN}${INFO_FILE}${NC}"
echo
echo -e "  CLI: ${CYAN}sudo xrayebator${NC}"
echo -e "  Клиенты: HAPP / v2rayNG / v2rayN — импортируйте URL подписки, не одну vless:// ссылку."
echo
if [[ "$PANEL_SCHEME" == "http" ]]; then
  warn "Панель без TLS (нет домена). Не открывайте её из публичных сетей дольше, чем нужно."
fi
