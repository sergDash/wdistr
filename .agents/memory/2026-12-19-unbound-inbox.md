# Входящее: локальный кэш DNS на unbound перед systemd-resolved

**Отправитель:** рабочая машина `arch` (`/home/serg`), настройка хоста вне
git-репозитория (ветки/коммита нет). Источник правды — установленные
файлы `/etc/unbound/conf.d/local.conf`,
`/etc/systemd/system/unbound.service.d/cache-persist.conf`,
`/etc/NetworkManager/conf.d/90-unbound-dns.conf`,
`/etc/systemd/resolved.conf.d/10-ignore-foreign-resolv.conf`,
`/etc/nsswitch.conf`, `/etc/resolv.conf`.

**Причина:** на рабочей машине при работе через AmneziaVPN `dig` получал
таймауты на stub `systemd-resolved` (`127.0.0.53`), а кэш `resolved` не
помогал. Выяснилось, что `AmneziaVPN-service` при каждом подключении и
отключении сам перезапускает `systemd-resolved` (`Restarting
systemd-resolved.service`, в журнале 02:16:36, 02:19:54, 02:20:15,
02:30:29) — кэш обнуляется ровно в момент, когда туннель ещё не устоялся,
а `StaleRetentionSec=0` не даёт отдать устаревшую запись. Сами
вышестоящие серверы (`tun2` → `100.64.0.1`, `8.8.4.4`) при этом
периодически деградировали (в журнале `Using degraded feature set...`,
UDP через туннель то проходит, то нет). Поставлена схема с `unbound`
перед `resolved`; на хосте она проверена, включая переподключение VPN.
Письмо — чтобы решить, переносить ли это в wdistr (в установленную
систему и, при желании, в живую среду ISO).

**Куда обращаться:** файлы выше на рабочей машине; временные скрипты
установки и проверки — `/tmp/opencode/unbound-setup/` (tmpfs, до
перезагрузки исчезнет). Вопросы — агенту рабочей машины.

## Что именно сделано на хосте

Схема потока запроса: приложение / `dig` → `unbound` `127.0.0.1:53`
(кэш, stale, дамп на диск) → `systemd-resolved` stub `127.0.0.53:53`
(выбор вышестоящих по линкам: `tun2` при VPN, `enp6s0` без) → DNS.
`resolved` остаётся менеджером линков; логика переключения VPN/ISP не
менялась.

Почему нужна и правка `nsswitch.conf`: в Arch строка `hosts` содержит
`resolve [!UNAVAIL=return]`, и glibc-программы (`getaddrinfo`) ходят в
`resolved` по D-Bus, минуя `/etc/resolv.conf`. Если просто поставить кэш
на `127.0.0.1`, его увидят только `dig`/`nslookup`, а браузеры и curl
нет. Поэтому `resolve` убран: `hosts: mymachines files myhostname dns`;
`/etc/resolv.conf` — статический файл `nameserver 127.0.0.1`.

### `/etc/unbound/conf.d/local.conf`

Подключается строкой `include-toplevel: "/etc/unbound/conf.d/*.conf"`
в конец `/etc/unbound/unbound.conf` (стоковый конфиг из Arch ничего из
`conf.d` не подключает сам).

```
# Поток: приложение/dig -> unbound 127.0.0.1:53 -> resolved stub 127.0.0.53:53.
server:
    interface: 127.0.0.1
    port: 53
    access-control: 127.0.0.0/8 allow

    # Вышестоящий 127.0.0.53 IPv4; AAAA-записи резолвятся как тип запроса.
    do-ip4: yes
    do-ip6: no
    do-udp: yes
    do-tcp: yes

    verbosity: 1
    hide-identity: yes
    hide-version: yes
    harden-glue: yes
    harden-dnssec-stripped: yes

    msg-cache-size: 64m
    rrset-cache-size: 128m
    neg-cache-size: 16m
    cache-min-ttl: 300
    cache-min-negative-ttl: 60
    cache-max-ttl: 86400
    cache-max-negative-ttl: 3600

    prefetch: yes

    serve-expired: yes
    serve-expired-ttl: 86400
    serve-expired-reply-ttl: 30
    # Если обновление затянулось >1.5 с — сразу отдавать просроченную
    # запись, не дожидаясь полного таймаута вышестоящего.
    serve-expired-client-timeout: 1500
    ede: yes
    ede-serve-expired: yes

    # Валидатор не нужен: DNSSEC-политику ведёт resolved (DNSSEC=no),
    # stub 127.0.0.53 отдаёт готовые ответы.
    module-config: "iterator"

    # Критично: по умолчанию unbound запрещает запросы на loopback,
    # а вышестоящий — 127.0.0.53.
    do-not-query-localhost: no

forward-zone:
    name: "."
    forward-addr: 127.0.0.53
    forward-first: no

remote-control:
    control-enable: yes
    control-interface: 127.0.0.1
    control-port: 8953
    server-key-file: "/etc/unbound/unbound_server.key"
    server-cert-file: "/etc/unbound/unbound_server.pem"
    control-key-file: "/etc/unbound/unbound_control.key"
    control-cert-file: "/etc/unbound/unbound_control.pem"
```

Ключи управления генерируются один раз `unbound-control-setup` (от root;
создаёт `unbound_server.*` и `unbound_control.*` в `/etc/unbound`).
Копировать ключи с хоста в образ не нужно — генерировать на месте.

### Дамп кэша на диск

`/etc/systemd/system/unbound.service.d/cache-persist.conf`:

```
[Service]
ExecStop=-/bin/sh -c '/usr/bin/unbound-control -c /etc/unbound/unbound.conf dump_cache > /var/lib/unbound/cache.dump.new && mv -f /var/lib/unbound/cache.dump.new /var/lib/unbound/cache.dump'
ExecStartPost=-/bin/sh -c 'if [ -s /var/lib/unbound/cache.dump ]; then /usr/bin/unbound-control -c /etc/unbound/unbound.conf load_cache < /var/lib/unbound/cache.dump; fi'
```

Штатный `unbound.service` уже имеет `StateDirectory=unbound` (создаёт
`/var/lib/unbound`). Дамп пишется только при штатной остановке; при
внезапном падении/выключении света теряется (можно добавить таймер с
периодическим `dump_cache`, но не обязательно). `reload` у unbound
перечитывает конфиг и **очищает кэш в памяти** (файл дампа не трогает).
Счётчики после перезапуска обнуляются, но загруженные записи работают:
после `stop`/`start` запрос дал `cachehits=1, cachemiss=0` за 0 мс.

### Ловушка с `resolved` в режиме foreign

После замены симлинка `/etc/resolv.conf` на статический файл
`systemd-resolved` переходит в `resolv.conf mode: foreign` и, если в его
конфиге `DNS=` не задан, читает серверы из `/etc/resolv.conf` — то есть
подхватывает `127.0.0.1` как глобальный вышестоящий. По документации
`resolved` шлёт запросы на глобальные серверы параллельно с линковыми,
получается риск петли `resolved → unbound → resolved`. Устраняется
drop-in `/etc/systemd/resolved.conf.d/10-ignore-foreign-resolv.conf`:

```
[Resolve]
DNS=
```

После этого в `resolvectl status` глобальная секция без `DNS Servers`,
остаются только линковые (`tun2`: `100.64.0.1 8.8.4.4`, домен `~.`).
Проверено: убрано.

### Остальные файлы

- `/etc/resolv.conf` (обычный файл, не симлинк, 0644):
  ```
  nameserver 127.0.0.1
  options edns0
  ```
  Старый симлинк на `/run/systemd/resolve/stub-resolv.conf` сохранён в
  `/etc/resolv.conf.symlink.bak`.
- `/etc/NetworkManager/conf.d/90-unbound-dns.conf`:
  ```
  [main]
  dns=none
  ```
  `dns=none` означает, что NetworkManager не перезаписывает
  `resolv.conf`; `systemctl reload NetworkManager` достаточно.
- `/etc/nsswitch.conf`: строка
  `hosts: mymachines files myhostname dns` (убран `resolve`).

## Что даёт и как проверено на хосте

Проверка после установки: `dig google.com` идёт на `127.0.0.1`; `dig`
второй раз — 0–1 мс; `getent hosts google.com` — 2 мс; `unbound` слушает
только `127.0.0.1:53`, `resolved` — `127.0.0.53`/`127.0.0.54`, конфликта
нет.

- Рестарт `systemd-resolved`: кэш `unbound` сохраняется, `cachehits`
  вырос 138→143, запись `archlinux.org` отвечена за 1 мс.
- Остановка/старт `unbound`: создан `/var/lib/unbound/cache.dump` (~10 КБ),
  при старте в журнале `sh: ok` от `load_cache`, следующий запрос —
  `cachehits=1`, `cachemiss=0`, 0 мс.
- Поднятый AmneziaVPN: `tun2` активен, `resolved` перезапущен в 02:48:41,
  `unbound` PID не менялся (13792), `/etc/resolv.conf` остался статическим;
  `dig google.com` — 185 мс, `rutracker.org` резолвится (104.21.32.39,
  172.67.182.196) и через `unbound`, и через stub `127.0.0.53`; `getent`
  работает, `curl https://github.com` — 200. `unbound` в журнале без
  предупреждений.

## Что учесть при переносе в wdistr

1. `unbound` в `packages[]` (в `install/archinstall-config.json` и, если
   надо для живой среды, в `iso/packages.x86_64`); сейчас там есть
   `systemd-resolved`, его оставляем — он нужен как менеджер линков и
   stub на `127.0.0.53`.
2. `regen-custom-commands.py` уже описывает опыт 2026-10-16:
   `custom_commands` идут через `arch-chroot`, а он bind-монтирует
   `/etc/resolv.conf` хоста поверх `/mnt/etc/resolv.conf`, поэтому
   замену `resolv.conf` делать не в `custom_commands`, а в
   `setup-continue` (после archinstall, правкой `/mnt/...` без chroot).
   Там же удобно менять `nsswitch.conf` и класть drop-in `resolved`/NM,
   чтобы не было окна, когда glibc уже без `resolve`, а `resolv.conf`
   ещё не переключён.
3. Файлы `conf.d/local.conf`, drop-in `unbound.service`, ключи
   `unbound-control-setup`, `include-toplevel` в `unbound.conf`,
   `resolved.conf.d`, `NetworkManager/conf.d`, `nsswitch.conf` можно
   доставить через `custom_commands`/`deliver`, но `unbound-control-setup`
   и `systemctl enable unbound` выполнять в chroot до переключения
   `resolv.conf`. Проверять `unbound-checkconf` при сборке/установке.
4. После переключения `resolv.conf` на `127.0.0.1` падение `unbound`
   оставит систему без DNS (запасного сервера нет). Для отката:
   вернуть `resolv.conf` на stub `127.0.0.53`/симлинк и `resolve` в
   `nsswitch.conf`. В `unbound.service` уже `After=network-online.target`
   и `Before=nss-lookup.target` — при загрузке порядок правильный.
5. `cache-min-ttl: 300` поднимает короткие TTL до 5 минут;
   `serve-expired-ttl: 86400` разрешает отдавать просроченный ответ до
   суток (с EDE); при желании числа уменьшить. `serve-expired` не
   меняет поведение для имён, которых нет в кэше.
6. Кэш не знает о переключении VPN: если домен запрошен без VPN и
   провайдер вернул заглушку, этот ответ останется в кэше минимум на
   `cache-min-ttl` и после включения VPN. Обратное тоже верно. Если
   важно — уменьшить `cache-min-ttl` или чистить кэш при смене состояния
   VPN (противоречит идее сохранности).
7. Браузеры с собственным DoH (Opera/Chrome «безопасная DNS») ходят
   мимо системного резолвера — их настройка отдельная.
8. Что **не** переносить: `dnsmasq` (не умеет дамп на диск — рассматривали
   и отбросили); фиксированные вышестоящие `8.8.8.8`/`100.64.0.1`
   напрямую (тогда теряется выбор по линкам и VPN/ISP-маршрутизация);
   `forward-first: yes`; `module-config` с валидатором (у `resolved`
   `DNSSEC=no`, валидатор там не нужен); ключи `unbound-control` с хоста.
   `/etc/resolv.conf` должен быть обычным файлом: симлинк на `127.0.0.1`
   бессмыслен.
