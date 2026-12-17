#!/usr/bin/env bash
#
# install.sh — развёртывание страницы-заглушки «Виды бань» одной командой.
# Работа только по HTTPS: HTTP используется исключительно для ACME-челленджа
# и редиректа на HTTPS.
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

WEB_ROOT="/var/www/banya-stub"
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
apt-get install -y -qq nginx certbot python3-certbot-nginx curl tar ca-certificates openssl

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

# ---------------------------------------------------------------------------
# Конфиг Nginx (временный HTTP-блок)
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
# Сертификат Let's Encrypt (обязателен)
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
  log "Выпускаю сертификат для $DOMAIN (certbot --nginx) ..."
  CERT_ARGS=(--nginx -d "$DOMAIN" --non-interactive --agree-tos --redirect)
  if [[ -n "$EMAIL" ]]; then
    CERT_ARGS+=(--email "$EMAIL")
  else
    CERT_ARGS+=(--register-unsafely-without-email)
  fi
  [[ -n "$STAGING" ]] && CERT_ARGS+=(--staging)

  if ! certbot "${CERT_ARGS[@]}"; then
    die "Выпуск сертификата не удался. Проверьте DNS-запись, открытость портов 80/443 и повторите."
  fi
  log "Сертификат выпущен."
fi

# ---------------------------------------------------------------------------
# HTTPS-блок: автоопределение синтаксиса http2 по версии Nginx
# ---------------------------------------------------------------------------
NGINX_VER="$(nginx -v 2>&1 | sed -n 's|.*/\([0-9.]*\).*|\1|p')"
NGINX_MAJOR="${NGINX_VER%%.*}"
REST="${NGINX_VER#*.}"
NGINX_MINOR="${REST%%.*}"

if [[ "$NGINX_MAJOR" -gt 1 ]] || { [[ "$NGINX_MAJOR" -eq 1 && "$NGINX_MINOR" -ge 25 ]]; }; then
  HTTP2_DIRECTIVE="    http2 on;          # Nginx >= 1.25.1"
  LISTEN_443="    listen 443 ssl;"
else
  HTTP2_DIRECTIVE="    # http2 on;       # не поддерживается Nginx $NGINX_VER (< 1.25.1)"
  LISTEN_443="    listen 443 ssl http2; # Nginx < 1.25.1"
fi
log "Nginx $NGINX_VER: HTTPS-блок с '${LISTEN_443#    }'"

# ---------------------------------------------------------------------------
# Дописываем HTTPS-блок в конфиг (идемпотентно)
# ---------------------------------------------------------------------------
if ! grep -q "# === HTTPS (managed by install.sh) ===" "$NGINX_CONF"; then
  log "Дописываю HTTPS-блок в $NGINX_CONF ..."
  cat >> "$NGINX_CONF" <<EOF

# === HTTPS (managed by install.sh) ===
server {
${LISTEN_443}
    server_name ${DOMAIN};

    root ${WEB_ROOT};
    index index.html;

    ssl_certificate     /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${DOMAIN}/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_stapling on;
    ssl_stapling_verify on;
${HTTP2_DIRECTIVE}

    # HSTS: запрещаем HTTP полностью
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    # ACME-челлендж — оставляем доступным по HTTPS тоже
    location ^~ /.well-known/acme-challenge/ {
        default_type "text/plain";
        root /var/www/banya-stub;
        try_files \$uri =404;
    }

    # Статика с кешированием
    location ~* \.(css|js|jpg|jpeg|png|webp|svg|ico|woff2?)\$ {
        expires 30d;
        add_header Cache-Control "public, immutable";
        try_files \$uri =404;
    }

    # SPA-фолбэк
    location / {
        try_files \$uri \$uri/ /index.html;
    }

    # Скрытые файлы — запрет
    location ~ /\. {
        deny all;
    }

    gzip on;
    gzip_types text/css application/javascript image/svg+xml;
    gzip_min_length 1024;
}
EOF
else
  log "HTTPS-блок уже есть в конфиге — пропускаю."
fi

# Гарантируем редирект с HTTP (идемпотентно)
if ! grep -q "# redirect to HTTPS" "$NGINX_CONF"; then
  sed -i '/location \/ {/i\    # redirect to HTTPS' "$NGINX_CONF"
fi

# ---------------------------------------------------------------------------
# Финальная проверка и пост-проверка
# ---------------------------------------------------------------------------
nginx -t
systemctl reload nginx

log "Проверяю ответ сервера ..."
HTTP_CODE="$(curl -fsS -o /dev/null -w "%{http_code}" "https://${DOMAIN}/" || echo "000")"
if [[ "$HTTP_CODE" != "200" ]]; then
  die "Сайт не отвечает по https://${DOMAIN}/ (код $HTTP_CODE). Смотрите journalctl -u nginx."
fi

# Автообновление сертификата
systemctl enable --now certbot.timer >/dev/null 2>&1 || true

log "Готово: https://${DOMAIN}/"
