#!/usr/bin/env bash
#
# install.sh — развёртывание страницы-заглушки «Виды бань» одной командой.
# Работа только по HTTPS: HTTP используется исключительно для ACME-челленджа
# и редиректа на HTTPS. HTTPS-блок слушает 127.0.0.1:8443 (за внешним
# прокси/CDN, как в рабочем конфиге us1.cmbox.su).
#
# Использование:
#   curl -fsSL https://raw.githubusercontent.com/korobko099/banya-stub/main/install.sh \
#     | sudo bash -s -- --domain banya.example.com [--email admin@example.com] [--staging]
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Настройки репозитория
# ---------------------------------------------------------------------------
GITHUB_USER="${GITHUB_USER:-korobko099}"
GITHUB_REPO="${GITHUB_REPO:-banya-stub}"
GITHUB_REF="${GITHUB_REF:-main}"

# Приватный репозиторий: задайте токен (classic PAT с scope repo, или fine-grained)
#   curl -fsSL -H "Authorization: Bearer $GITHUB_TOKEN" https://raw.githubusercontent.com/... \
#     | sudo GITHUB_TOKEN="$GITHUB_TOKEN" bash -s -- --domain ...
GITHUB_TOKEN="${GITHUB_TOKEN:-}"

WEB_ROOT="/var/www/site"
ACME_ROOT="/var/www/html"
SITE_NAME="banya-stub"
NGINX_CONF="/etc/nginx/sites-available/${SITE_NAME}.conf"

# ---------------------------------------------------------------------------
# Служебные функции
# ---------------------------------------------------------------------------
log()  { echo "[install] $*"; }
warn() { echo "[install][WARN] $*" >&2; }
die()  { echo "[install][ERROR] $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: install.sh --domain <name> [--email <addr>] [--staging] [-h|--help]

  --domain <name>   DNS-имя сервера (обязательно; без TTY — обязателен аргументом)
  --email <addr>    Email для Let's Encrypt (иначе --register-unsafely-without-email)
  --staging         Выпуск тестового сертификата Let's Encrypt Staging
  -h, --help        Эта справка

Пример:
  curl -fsSL https://raw.githubusercontent.com/korobko099/banya-stub/main/install.sh \
    | sudo bash -s -- --domain banya.example.com --email admin@example.com
EOF
}

# ---------------------------------------------------------------------------
# Аргументы
# ---------------------------------------------------------------------------
DOMAIN=""
EMAIL=""
STAGING=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain) DOMAIN="${2:-}"; shift 2 ;;
    --email)  EMAIL="${2:-}";  shift 2 ;;
    --staging) STAGING="--staging"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Неизвестный аргумент: $1 (см. --help)" ;;
  esac
done

# Интерактивный ввод домена, если есть TTY
if [[ -z "$DOMAIN" && -t 0 ]]; then
  read -rp "Введите DNS-имя сервера (например, banya.example.com): " DOMAIN
fi
[[ -n "$DOMAIN" ]] || die "Домен не указан. Передайте --domain <name>."

# Валидация домена
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] \
  || die "Некорректное DNS-имя: $DOMAIN"

log "Домен: $DOMAIN"

# ---------------------------------------------------------------------------
# Проверка прав root
# ---------------------------------------------------------------------------
[[ $EUID -eq 0 ]] || die "Запустите от root: curl ... | sudo bash -s -- ..."

# ---------------------------------------------------------------------------
# Проверка DNS-резолва ДО установки пакетов
# ---------------------------------------------------------------------------
log "Проверяю DNS-запись для $DOMAIN ..."
RESOLVED="$(getent hosts "$DOMAIN" | awk '{print $1}' | head -n1 || true)"
LOCAL_IPS="$(hostname -I || true)"
if [[ -z "$RESOLVED" ]]; then
  warn "Домен $DOMAIN не резолвится. Проверьте DNS-запись перед выпуском сертификата."
elif ! grep -qw "$RESOLVED" <<<"$LOCAL_IPS"; then
  warn "$DOMAIN резолвится в $RESOLVED, но IP этого сервера: $LOCAL_IPS"
  if [[ -t 0 ]]; then
    read -rp "Продолжить? [y/N]: " ans
    [[ "${ans:-}" =~ ^[yY]$ ]] || die "Отменено пользователем."
  else
    die "DNS не указывает на этот сервер, а подтверждение невозможно (нет TTY)."
  fi
fi

# ---------------------------------------------------------------------------
# Установка пакетов
# ---------------------------------------------------------------------------
log "Устанавливаю пакеты (nginx, certbot, ...) ..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq nginx certbot curl tar ca-certificates openssl

# ---------------------------------------------------------------------------
# Скачивание репозитория (без git, через codeload)
# ---------------------------------------------------------------------------
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

ARCHIVE_URL="https://codeload.github.com/${GITHUB_USER}/${GITHUB_REPO}/tar.gz/refs/heads/${GITHUB_REF}"
log "Скачиваю архив: $ARCHIVE_URL"
if [[ -n "$GITHUB_TOKEN" ]]; then
  curl -fsSL -H "Authorization: Bearer ${GITHUB_TOKEN}" "$ARCHIVE_URL" -o "$TMP_DIR/repo.tar.gz"
else
  curl -fsSL "$ARCHIVE_URL" -o "$TMP_DIR/repo.tar.gz"
fi
tar -xzf "$TMP_DIR/repo.tar.gz" -C "$TMP_DIR"
REPO_DIR="$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d | head -n1)"
[[ -d "$REPO_DIR/site" && -f "$REPO_DIR/nginx/banya.conf" ]] \
  || die "В архиве не найдены site/ и nginx/banya.conf — проверьте структуру репозитория."

# ---------------------------------------------------------------------------
# Размещение сайта
# ---------------------------------------------------------------------------
log "Копирую сайт в $WEB_ROOT ..."
rm -rf "$WEB_ROOT"
mkdir -p "$WEB_ROOT"
cp -r "$REPO_DIR/site/." "$WEB_ROOT/"
chown -R www-data:www-data "$WEB_ROOT"
find "$WEB_ROOT" -type d -exec chmod 755 {} +
find "$WEB_ROOT" -type f -exec chmod 644 {} +

# Каталог для ACME-челленджа
mkdir -p "$ACME_ROOT/.well-known/acme-challenge"
chown -R www-data:www-data "$ACME_ROOT"

# ---------------------------------------------------------------------------
# Конфиг Nginx (HTTP-блок)
# ---------------------------------------------------------------------------
log "Создаю конфиг Nginx ..."
sed -e "s/__SITE_DOMAIN__/${DOMAIN}/g" \
    -e "s|__WEB_ROOT__|${WEB_ROOT}|g" \
    "$REPO_DIR/nginx/banya.conf" > "$NGINX_CONF"

ln -sf "$NGINX_CONF" "/etc/nginx/sites-enabled/${SITE_NAME}.conf"
rm -f /etc/nginx/sites-enabled/default

nginx -t
systemctl reload nginx

# ---------------------------------------------------------------------------
# Сертификат Let's Encrypt (обязателен), аутентификация webroot
# ---------------------------------------------------------------------------
CERT_DIR="/etc/letsencrypt/live/${DOMAIN}"
CERT_OK=0

if [[ -f "$CERT_DIR/fullchain.pem" && -f "$CERT_DIR/privkey.pem" ]]; then
  if openssl x509 -in "$CERT_DIR/fullchain.pem" -noout -checkend 604800 >/dev/null 2>&1; then
    CERT_OK=1
    log "Сертификат $DOMAIN уже существует и действителен (> 7 дней)."
  else
    warn "Сертификат $DOMAIN истекает менее чем через 7 дней — обновляю."
  fi
fi

if [[ $CERT_OK -eq 0 ]]; then
  log "Выпускаю сертификат для $DOMAIN (certbot --webroot) ..."
  CERT_ARGS=(certonly --webroot -w "$ACME_ROOT" -d "$DOMAIN" --non-interactive --agree-tos)
  if [[ -n "$EMAIL" ]]; then
    CERT_ARGS+=(--email "$EMAIL")
  else
    CERT_ARGS+=(--register-unsafely-without-email)
  fi
  [[ -n "$STAGING" ]] && CERT_ARGS+=(--staging)

  if ! certbot "${CERT_ARGS[@]}"; then
    die "Выпуск сертификата не удался. Проверьте DNS-запись, открытость порта 80 и повторите."
  fi
  log "Сертификат выпущен."
fi

# ---------------------------------------------------------------------------
# Дописываем HTTPS-блок (127.0.0.1:8443) в конфиг, идемпотентно
# ---------------------------------------------------------------------------
if ! grep -q "# === HTTPS (managed by install.sh) ===" "$NGINX_CONF"; then
  log "Дописываю HTTPS-блок в $NGINX_CONF ..."
  cat >> "$NGINX_CONF" <<EOF

# === HTTPS (managed by install.sh) ===
server {
    listen 127.0.0.1:8443 ssl http2;
    server_name ${DOMAIN};

    ssl_certificate /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${DOMAIN}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;

    root ${WEB_ROOT};
    index index.html;
}
EOF
else
  log "HTTPS-блок уже есть в конфиге — пропускаю."
fi

nginx -t
systemctl reload nginx

# ---------------------------------------------------------------------------
# Пост-проверка: запрос к локальному 8443 с правильным SNI
# ---------------------------------------------------------------------------
log "Проверяю ответ сервера ..."
HTTP_CODE="$(curl -kfsS --resolve "${DOMAIN}:8443:127.0.0.1" \
  -o /dev/null -w "%{http_code}" "https://${DOMAIN}:8443/" || echo "000")"
if [[ "$HTTP_CODE" != "200" ]]; then
  die "Nginx не отвечает на https://127.0.0.1:8443 (код $HTTP_CODE). Смотрите journalctl -u nginx."
fi

# Автообновление сертификата
systemctl enable --now certbot.timer >/dev/null 2>&1 || true

log "Готово. Локально: https://127.0.0.1:8443/ (SNI: ${DOMAIN})"
