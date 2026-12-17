# banya-stub

Страница-заглушка «Виды бань» — развёртывание одной командой на чистом сервере Ubuntu/Debian.

Работа только по HTTPS: HTTP используется исключительно для ACME-челленджа Let's Encrypt и редиректа на HTTPS.

## Развёртывание

```bash
curl -fsSL https://raw.githubusercontent.com/korobko099/banya-stub/main/install.sh \
  | sudo bash -s -- --domain banya.example.com --email admin@example.com
```

Аргументы:
- `--domain <name>` — DNS-имя сервера (обязательно);
- `--email <addr>` — email для Let's Encrypt (иначе `--register-unsafely-without-email`);
- `--staging` — тестовый сертификат Let's Encrypt Staging.

Скрипт ставит nginx и certbot, скачивает сайт из этого репозитория, выпускает сертификат и настраивает автообновление (`certbot.timer`).

## Структура

```
├── install.sh        # bootstrap: установка и настройка одной командой
├── nginx/banya.conf  # временный HTTP-блок (ACME + редирект на HTTPS)
└── site/
    ├── index.html    # страница-заглушка
    └── img/          # картинки карточек (файлы добавляются вручную)
```

Картинки кладутся в `site/img/` с именами: `russian-banya.jpg`, `finnish-sauna.jpg`, `turkish-hammam.jpg`, `japanese-banya.jpg`, `infrared-sauna.jpg`, `wood-banya.jpg`.

## Требования

- Ubuntu/Debian с root-доступом;
- DNS-запись домена, указывающая на сервер;
- открытые порты 80 и 443.
