# DNS: кэш unbound перед systemd-resolved

`systemd-resolved` — менеджер линков и stub на `127.0.0.53:53`, но его
кэш не переживает перезапуск, а AmneziaVPN перезапускает resolved при
каждом подключении и отключении. Перед ним ставится `unbound` на
`127.0.0.1:53`: кэш, `serve-expired` (отдаёт просроченный ответ, пока
вышестоящий недоступен) и сохранение кэша на диск через drop-in юнита.

Ключевые вещи, без которых схема не работает или зацикливается:

- `nsswitch.conf` без `resolve` в `hosts:` — иначе glibc-программы идут
  в resolved по D-Bus мимо unbound; кэш видит только `dig`;
- `resolv.conf` — обычный файл `nameserver 127.0.0.1`, не симлинк;
- `resolved.conf.d` с пустым `DNS=` — иначе resolved в режиме `foreign`
  читает `127.0.0.1` из resolv.conf и зацикливается `resolved → unbound
  → resolved`;
- `NetworkManager` с `dns=none` — иначе NM перезапишет resolv.conf.

В установке конфиги и ключи unbound доставляются `custom_commands`
(в chroot), а `resolv.conf` и `nsswitch.conf` — в `setup-continue`
напрямую в `/mnt` (bind-монтирование resolv.conf в arch-chroot не даёт
заменить файл). Полный разбор, файлы и замеры — карточка
`Cards/DNS - Кэш unbound перед resolved.md`.
