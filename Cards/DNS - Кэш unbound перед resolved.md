type: инструкция
category: Network/DNS
title: Кэш unbound перед systemd-resolved — переживает рестарты resolved
summary:
  AmneziaVPN перезапускает systemd-resolved при каждом подключении/отключении и обнуляет его кэш, а StaleRetentionSec=0 не даёт отдать устаревшее. Решение: unbound на 127.0.0.1:53 перед stub resolved 127.0.0.53:53, с отдачей просроченного и дампом кэша на диск. Проверено на рабочей машине, внесено в дистрибутив решением 2026-12-19.
date: 2026-12-19

## Симптом и причина

При работе через AmneziaVPN `dig` получал таймауты на stub
`systemd-resolved` (`127.0.0.53`), а кэш resolved не помогал. В журнале
видно, что `AmneziaVPN-service` при каждом подключении и отключении сам
перезапускает `systemd-resolved` (`Restarting systemd-resolved.service`,
02:16:36, 02:19:54, 02:20:15, 02:30:29) — кэш обнуляется в момент, когда
туннель ещё не устоялся. Вышестоящие через `tun2` (`100.64.0.1`,
`8.8.4.4`) при этом периодически деградировали (`Using degraded feature
set...`), а `StaleRetentionSec=0` не даёт отдать устаревшую запись.

## Поток запроса

```
приложение / dig → unbound 127.0.0.1:53 (кэш, stale)
                 → systemd-resolved stub 127.0.0.53:53 (выбор серверов по линкам)
                 → DNS провайдера/VPN
```

`resolved` остаётся менеджером линков: при VPN видны `tun2`
(`100.64.0.1`, `8.8.4.4`), без VPN — `enp6s0`. Логика переключения
VPN/ISP не меняется. `unbound` слушает только `127.0.0.1:53` (stub
`127.0.0.53` — другой адрес, конфликта нет) и форвардит всё в
`127.0.0.53` (`forward-first: no`).

## Файлы в дистрибутиве

Исходники — `install/files/unbound/`, доставляются custom_commands в цель:

- `/etc/unbound/conf.d/local.conf`:
  - `interface: 127.0.0.1`, `port: 53`, `access-control: 127.0.0.0/8 allow`;
  - `do-ip6: no` (вышестоящий IPv4, AAAA-записи резолвятся как обычный тип);
  - `msg-cache-size: 64m`, `rrset-cache-size: 128m`, `neg-cache-size: 16m`;
  - `cache-min-ttl: 300`, `cache-min-negative-ttl: 60`, `cache-max-ttl: 86400`;
  - `serve-expired: yes`, `serve-expired-ttl: 86400`,
    `serve-expired-client-timeout: 1500`, `ede-serve-expired: yes` —
    если обновление затянулось >1,5 с, сразу отдать просроченную запись;
  - `module-config: "iterator"` — валидатор не нужен, DNSSEC-политику
    ведёт resolved (`DNSSEC=no`);
  - `do-not-query-localhost: no` — без строки unbound запрещает
    запросы к вышестоящему `127.0.0.53`;
  - `forward-zone "."` → `127.0.0.53`, `remote-control` на `127.0.0.1:8953`.
- `/etc/unbound/unbound.conf` — в конец дописывается
  `include-toplevel: "/etc/unbound/conf.d/*.conf"` (стоковый конфиг
  Arch ничего из `conf.d` не подключает сам). Файл в backup-массиве
  пакета — правка переживает обновления, новый сток уходит в `.pacnew`.
- `/etc/systemd/system/unbound.service.d/cache-persist.conf` — `ExecStop`
  делает `unbound-control dump_cache` в
  `/var/lib/unbound/cache.dump` (атомарно через `.new`), `ExecStartPost`
  загружает его при старте. `StateDirectory=unbound` в штатном юните
  пакета создаёт каталог. При внезапном падении/выключении света дамп
  теряется (не страшно); `reload` очищает кэш в памяти, файл дампа не трогает.
- `/etc/systemd/resolved.conf.d/10-ignore-foreign-resolv.conf` — `DNS=`
  пустым: после замены симлинка `/etc/resolv.conf` на статический файл
  resolved переходит в режим `foreign` и иначе подхватил бы `127.0.0.1`
  как глобальный вышестоящий — петля `resolved → unbound → resolved`.
- `/etc/NetworkManager/conf.d/90-unbound-dns.conf` — `[main] dns=none`:
  NM не перезаписывает статический `resolv.conf`.
- `/etc/nsswitch.conf` — убрать `resolve` из строки `hosts:`:
  `hosts: mymachines files myhostname dns`. Иначе glibc-программы
  (`getaddrinfo`) ходят в resolved по D-Bus мимо unbound, и кэш видят
  только `dig`/`nslookup`.
- `/etc/resolv.conf` — обычный файл `nameserver 127.0.0.1` + `options edns0`.
- Ключи `unbound-control` (`unbound_server.*`, `unbound_control.*`) не
  хранятся в репозитории — генерируются в chroot при установке:
  `unbound-control-setup -d /etc/unbound` (нужен `openssl`, приходит
  зависимостью unbound).

## Где выполняются правки при установке

- Пакет `unbound` — в `packages[]` (`install/archinstall-config.json`),
  служба — в `services[]`.
- Доставка конфигов, `include-toplevel`, генерация ключей и
  `unbound-checkconf` — `custom_commands` (в arch-chroot, пакет уже стоит).
- `resolv.conf` и `nsswitch.conf` — в `setup-continue` напрямую в `/mnt`
  после archinstall: custom_commands идут через `arch-chroot`, который
  bind-монтирует `/etc/resolv.conf` хоста поверх `/mnt/etc/resolv.conf`,
  поэтому замена файла там падает с `Device or resource busy`
  (опыт 2026-10-16). `resolv.conf` перед записью удаляется (`rm -f`):
  мог остаться симлинк.

## Проверка на рабочей машине (2026-12-19)

- `dig google.com` идёт на `127.0.0.1`; повторный `dig` — 0–1 мс;
  `getent hosts google.com` — 2 мс.
- `unbound` слушает только `127.0.0.1:53`, `resolved` — `127.0.0.53`/`.54`,
  конфликта нет.
- Рестарт `systemd-resolved`: кэш unbound сохраняется, `cachehits`
  вырос 138→143, `archlinux.org` отвечен за 1 мс.
- Стоп/старт `unbound`: создан `/var/lib/unbound/cache.dump` (~10 КБ),
  в журнале при старте `load_cache`, следующий запрос — `cachehits=1`,
  `cachemiss=0`, 0 мс.
- Поднятый AmneziaVPN: `tun2` активен, resolved перезапущен, PID unbound
  не менялся, `/etc/resolv.conf` остался статическим; `dig google.com` —
  185 мс; `getent` и `curl https://github.com` (200) работают.

## Откат и ограничения

- Если unbound не поднимется, DNS пропадёт совсем (запасного сервера
  нет). Откат: вернуть `/etc/resolv.conf` симлинком на
  `/run/systemd/resolve/stub-resolv.conf`, вернуть `resolve` в
  `nsswitch.conf`, убрать drop-in NM/resolved и выключить unbound.
- Кэш не знает о переключении VPN: ответ-заглушка провайдера без VPN
  останется минимум на `cache-min-ttl` (5 минут) и после включения VPN.
  Если важно — уменьшить `cache-min-ttl` или чистить кэш при смене
  состояния VPN (противоречит идее сохранности).
- Браузеры с собственным DoH ходят мимо системного резолвера — их
  настройка отдельная.
- Что не переносить: `dnsmasq` (не умеет дамп на диск), фиксированные
  вышестоящие `8.8.8.8`/`100.64.0.1` (теряется выбор по линкам),
  `forward-first: yes`, валидатор DNSSEC, ключи `unbound-control` с хоста.
  `/etc/resolv.conf` не может быть симлинком на `127.0.0.1`.
  Оговорка про `dnsmasq` относится к замене им `unbound` целиком;
  как отдельная прокладка для имён с GeoDNS он обсуждается в карточке
  `DNS - Российские сайты с GeoDNS и dnsmasq.md`.
- Живая среда ISO остаётся на resolved без unbound: сеть там одноразовая,
  правки затрагивают только установленную систему.
