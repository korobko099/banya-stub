# banya-stub

Страница-заглушка «Виды бань» — развёртывание одной командой на чистом сервере Ubuntu/Debian.

Работа только по HTTPS. HTTP используется исключительно для ACME-челленджа Let's Encrypt и редиректа на HTTPS. HTTPS-блок Nginx слушает `127.0.0.1:8443` (схема «за внешним прокси/CDN», как на us1.cmbox.su).

## Развёртывание

```bash
curl -fsSL https://raw.githubusercontent.com/korobko099/banya-stub/main/install.sh \
  | sudo bash -s -- --domain banya.example.com --email admin@example.com
```

Аргументы:
- `--domain <name>` — DNS-имя сервера (обязательно);
- `--email <addr>` — email для Let's Encrypt (иначе `--register-unsafely-without-email`);
- `--staging` — тестовый сертификат Let's Encrypt Staging.

Скрипт ставит nginx и certbot, скачивает сайт из этого репозитория, выпускает сертификат (webroot через `/var/www/html`) и настраивает автообновление (`certbot.timer`).

## Структура

```
├── install.sh        # bootstrap: установка и настройка одной командой
├── nginx/banya.conf  # HTTP-блок (ACME + редирект на HTTPS)
└── site/
    ├── index.html    # страница-заглушка
    └── img/          # картинки карточек (файлы добавляются вручную)
```

Итоговый конфиг на сервере (`/etc/nginx/sites-available/banya-stub.conf`) собирается в два этапа: сначала HTTP-блок из `nginx/banya.conf`, затем HTTPS-блок (`listen 127.0.0.1:8443 ssl http2`) дописывается `install.sh` после выпуска сертификата.

Картинки кладутся в `site/img/` с именами: `russian-banya.jpg`, `finnish-sauna.jpg`, `turkish-hammam.jpg`, `japanese-banya.jpg`, `infrared-sauna.jpg`, `wood-banya.jpg`.

## Требования

- Ubuntu/Debian с root-доступом;
- DNS-запись домена, указывающая на сервер (публичный IP — тот, что виден снаружи; при схеме с прокси/CDN должен указывать на прокси);
- открытый порт 80 (для ACME-челленджа и редиректа).

## Проверка после установки

```bash
curl -k --resolve banya.example.com:8443:127.0.0.1 https://banya.example.com:8443/
```
