# Установка Xray-сервера с панелью и маскировкой

Одношаговый установщик личного VPS на базе [Xrayebator](https://github.com/howdeploy/Xrayebator):

- Xray-core, VLESS + Reality
- мультимаршрутный HAPP-профиль и HTTPS-подписка
- маскировка **self-steal**: свой домен, nginx-заглушка на `127.0.0.1:9444`, Reality `dest` смотрит туда
- веб-панель (логин/пароль) для профилей и ссылок подписки

Это обёртка над upstream Xrayebator, не форк ядра. Исходники Xray-core рядом в `Xray-core-26.11.9` для сборки/изучения; установщик ставит официальный релиз, как `install.sh` Xrayebator.

## Что нужно

- Чистый **Debian 12/13** или **Ubuntu 22.04/24.04**, KVM, systemd, root
- 1 GB RAM желательно, открытые **80/tcp** (ACME) и **443/tcp**
- Для маскировки — домен, **A-запись** на IP VPS, DNS только (не Cloudflare orange cloud)

## Как поставить

SSH на чистый VPS (Debian 12/13 или Ubuntu 22.04/24.04) под root. Подставьте свою почту и домен (A-запись уже должна смотреть на IP сервера):

```bash
curl -fsSL https://raw.githubusercontent.com/ivmkrvch-jpg/xray-server-setup/main/bootstrap.sh \
  -o /tmp/xray-bootstrap.sh
sudo EMAIL=you@example.com DOMAIN=vpn.example.com bash /tmp/xray-bootstrap.sh
```

Без домена:

```bash
curl -fsSL https://raw.githubusercontent.com/ivmkrvch-jpg/xray-server-setup/main/bootstrap.sh \
  -o /tmp/xray-bootstrap.sh
sudo EMAIL=you@example.com bash /tmp/xray-bootstrap.sh
```

Скрипт клонирует этот репозиторий в `/opt/xray-server-setup` и запускает `install-server.sh`.

Если репозиторий уже лежит на диске:

```bash
sudo EMAIL=you@example.com DOMAIN=vpn.example.com bash ./install-server.sh
```

Без домена (Reality всё равно маскируется под чужой TLS SNI, без своей заглушки):

```bash
sudo EMAIL=you@example.com bash ./install-server.sh
```

Без email для Let's Encrypt:

```bash
sudo WITHOUT_EMAIL=1 DOMAIN=vpn.example.com bash ./install-server.sh
```

После установки логин панели, пароль и URL подписки пишутся в `/root/xray-setup-info.txt` (права `600`).

В панель занесите URL подписки в клиент **HAPP** (или v2rayNG / v2rayN) целиком, не одну `vless://` ссылку.

## Переменные

| Переменная | Смысл |
|---|---|
| `EMAIL` | контакт ACME / Let's Encrypt |
| `WITHOUT_EMAIL=1` | регистрация сертификата без почты |
| `DOMAIN` | домен для self-steal и TLS панели |
| `SKIP_SELFSTEAL=1` | не трогать Reality dest |
| `FORCE_DNS=1` | не падать, если A-запись ещё не совпала с IP |
| `DEPLOY_PQ=1` | добавить PQ-маршрут в quickstart |
| `PANEL_USER` / `PANEL_PASSWORD` / `PANEL_PORT` | иначе логин `admin`, пароль и порт случайные |
| `DNS01_DOMAIN` / `DNS01_PROVIDER` / `DNS01_TOKEN` | DNS-01, если хостер режет порт 80 |

CLI после установки: `sudo xrayebator` — полное меню Xrayebator (bypass, cascade, Hysteria 2, AmneziaWG).

## Что слушает какие порты

- **443** — Reality (при self-steal служебный inbound + заглушка внутри)
- **8443** — HTTPS-подписка (quickstart по IP), если не включили DNS-01/доменную подписку
- **80** — только ACME
- **случайный 31xxx** — веб-панель (nginx → `127.0.0.1:18080`)
- **127.0.0.1:9444** — маскировочный сайт, снаружи не виден напрямую

Панель не ставит 3X-UI/Marzban: они конфликтуют с `config.json` Xrayebator. Управление идёт через те же CLI-команды (`inspect`, `profiles`, `profile-create`, `profile-revoke`).

## Обновление и снятие

```bash
sudo xrayebator-update
sudo xrayebator-uninstall
systemctl disable --now xray-server-panel
rm -rf /opt/xray-server-panel /etc/nginx/sites-enabled/xray-server-panel
```
