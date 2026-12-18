type: инструкция
category: USB/Запись образа
title: Запись ISO на флешку (dd) и sync только по своему диску
summary:
  Запись образа: определить диск по lsblk (размер, модель, TRAN=usb), размонтировать его разделы и писать dd conv=fsync на ЦЕЛОЕ устройство, не на раздел.
  conv=fsync у dd дописывает содержимое до выхода — отдельный sync не обязателен; если нужен, то sync /dev/sdX по конкретному устройству, а не глобальный, который ждёт все записи системы.
  В свободном месте после образа можно сделать раздел WDISTR_KEYS с «персональным окружением» (папки opencode: конфиг, база с ключами, состояние, кэш) — в живой среде оно подключается в /root автоматически (UEFI loader-запись) или вручную.
  Имена устройств в командах — только стабильные: /dev/disk/by-id (целый диск) и /dev/disk/by-label (разделы с меткой); буквы /dev/sdX плавают при перетыкании (2026-12-18: sdd стал sdf).
date: 2026-10-14

## Определить флешку

```sh
lsblk -o NAME,SIZE,TYPE,TRAN,MOUNTPOINT,MODEL
ls -l /dev/disk/by-id/ | grep usb-
```

Смотреть на `TYPE=disk`, `TRAN=usb` и размер/модель. НЕ писать
образ на уже смонтированные диски с данными — назначение должно быть
очевидно (спасательная флешка, пустое устройство).

## Имена устройств: только by-id и by-label

Буква диска (`/dev/sdd`, `/dev/sdf`) меняется от подключения к
подключению — 2026-12-18 наша DataTraveler была `sdd`, в другой раз
`ssf`/`sdf` (опыт пользователя: пришлось править команды руками).
Поэтому в командах и блоках:

- ЦЕЛЫЙ диск — по `by-id`: `ls -l /dev/disk/by-id/ | grep usb-` даёт
  строку вида `usb-Kingston_DataTraveler_3.0_<серийник>-0:0 -> ../../sdd`;
  в fish берём её так:

```fish
set DISK (readlink -f /dev/disk/by-id/usb-Kingston_DataTraveler_3.0_C860008AE288AF20F0001B3C-0:0)
lsblk -f $DISK
```

- Разделы с известной меткой — по `by-label`: `/dev/disk/by-label/WDISTR_ГГГГММДД`
  (метка ISO — `WDISTR_<дата сборки>`, например `WDISTR_20261218`),
  `/dev/disk/by-label/ARCHISO_EFI`, `/dev/disk/by-label/WDISTR_KEYS`.
- Номер раздела к `$DISK` (когда метки ещё нет, например сразу после
  `sfdisk`): `${DISK}3`.

## Запись

Разделы флешки должны быть размонтированы, иначе dd упадёт с
«Device or resource busy»:

```fish
sudo umount {$DISK}1 {$DISK}2 {$DISK}3 2>/dev/null
sudo dd if=/путь/к/образ.iso of=$DISK bs=4M status=progress conv=fsync
```

Важно: `of=$DISK` — ЦЕЛОЕ устройство без номера раздела (по by-id);
образ (гибридный ISO) сам создаёт свою разметку, содержимое флешки
затирается целиком.

Перед `dd` обязательно сохранить `WDISTR_KEYS`, если на нём есть данные
(особенно изменения, сделанные в живой среде): раздел и файлы исчезнут.
Дерево персонального окружения дальше пересобирается с рабочей машины
(шаг 3 ниже), но старый раздел — страховка:

```fish
sudo rm -rf /tmp/opencode/wdistr-keys-backup
sudo mkdir -p /mnt/keys /tmp/opencode/wdistr-keys-backup
sudo mount /dev/disk/by-label/WDISTR_KEYS /mnt/keys
sudo cp -a /mnt/keys/. /tmp/opencode/wdistr-keys-backup/
sudo umount /mnt/keys
sudo du -sh /tmp/opencode/wdistr-keys-backup   # в 2026-12-19 было 692M
```

После `dd` перед `sfdisk`/`mkfs` дождаться, пока udev перечитает
разметку: `sudo partprobe $DISK` и `sudo udevadm settle`; после `mkfs`
— `sudo udevadm settle` и проверить, что появилась
`/dev/disk/by-label/WDISTR_KEYS`.

- `status=progress` — показывает скорость и процент (иначе молчит);
- `bs=4M` — блок записи, ускоряет;
- `conv=fsync` — **дописывает всё содержимое на диск до выхода
  команды** — после dd с этим флагом отдельный sync не обязателен.

## sync: почему не глобальный и как по своему диску

Глобальный `sync` (без аргументов) синхронизирует ВСЕ буферы записи
системы и может ждать завершения чужих копирований (по Experience:
13-минутного копирования других файлов — и упирается в него).

GNU coreutils принимает файлы и устройства: `sync /dev/sdX` —
синхронизирует только указанный путь, не дожидаясь остального:

```sh
sync /dev/sdX        # только этот диск
```

В связке с dd удобнее полагаться на `conv=fsync`, а `sync /dev/sdX`
брать как привычку/подстраховку.

## Проверка результата

```sh
sudo fdisk -l /dev/sdX          # разметка должна стать от образа
sudo sh -c 'cmp -n $(stat -c%s /путь/к/образ.iso) /путь/к/образ.iso /dev/sdX' \
  && echo OK                     # побайтовое сравнение образа и диска
```

## Наш спасательный образ

ISO дистрибутива лежит в `iso/out/` репозитория wdistr (последний —
по времени). Спасательная флешка с ним: загрузка с неё даёт живую
среду с `/root/AGENTS.md` — агенту можно доверить диагностику,
если установленная система не поднимается. Перед записью свежих
правок — убедиться, что ISO собран ПОСЛЕДНИМ (правки в install/
попадают в образ только при сборке).

## Персональное окружение на флешке (раздел WDISTR_KEYS)

В образе зашит весь образ до конца ISO (1,9 ГиБ), дальше на флешке
остаётся свободное место. Туда заводится третий раздел с личными
файлами — открытый код дистрибутива не меняется, пересборка ISO не
нужна. Раздел нужен живой среде: её `/root` — tmpfs, после
перезагрузки всё личное пропадает, а в публичный ISO личное класть
нельзя.

«Персональное окружение» — это дерево `/mnt/keys/personal/`,
повторяющее домашний каталог: сейчас там все папки opencode
(`.config/opencode`, `.local/share/opencode`, `.local/state/opencode`,
`.cache/opencode`), потом туда можно докладывать другое личное.
Авторизация отдельно не выковыривается: в opencode v2 учётки лежат
в базе `.local/share/opencode/opencode.db` (таблица `credential`),
поэтому база копируется целиком (сессии и история тоже — флешка
личная). Из дерева исключаются только машинно-зависимые файлы
живого сервиса: `service.json` в конфиге (адрес/порт/пароль
рабочей машины) и в состоянии (регистрация запущенного сервиса),
`opencode.db-wal`/`-shm` (вместо них согласованный снимок базы),
`state/opencode/pty` и `state/opencode/locks`.

Оговорка про разметку: `dd` перезаписывает таблицу разделов из
образа — после каждой новой записи ISO третий раздел и файлы на нём
исчезают, шаг повторяется. На этот момент таблица MBR (dos) образа
содержит два раздела (ISO9660 и EFI vfat); запись в пустой слот MBR
не трогает загрузочный код и файловую систему ISO, но один раз
после процедуры стоит загрузиться с флешки и убедиться, что она
грузится.

```fish
# 1. Раздел в свободном месте после образа (проверить размер до mkfs!)
#    $DISK — целый диск по by-id из раздела «Имена устройств»
echo ',+,L' | sudo sfdisk -a $DISK
sudo partprobe $DISK
sudo udevadm settle
lsblk -f $DISK

# 2. Формат и метка
sudo mkfs.ext4 -L WDISTR_KEYS -m 0 {$DISK}3
sudo udevadm settle
ls -l /dev/disk/by-label/WDISTR_KEYS

# 3. Дерево персонального окружения (снимок БД — через sqlite backup:
#    cp живой базы может поймать несогласованное состояние WAL)
rm -rf /tmp/opencode/personal-env
mkdir -p /tmp/opencode/personal-env/.config /tmp/opencode/personal-env/.local/share /tmp/opencode/personal-env/.local/state /tmp/opencode/personal-env/.cache
cp -a ~/.config/opencode /tmp/opencode/personal-env/.config/
rm -f /tmp/opencode/personal-env/.config/opencode/service.json
tar -C ~/.local/share -cf - --exclude='opencode/opencode.db' --exclude='opencode/opencode.db-wal' --exclude='opencode/opencode.db-shm' opencode | tar -C /tmp/opencode/personal-env/.local/share -xf -
sqlite3 ~/.local/share/opencode/opencode.db ".backup '/tmp/opencode/personal-env/.local/share/opencode/opencode.db'"
chmod 600 /tmp/opencode/personal-env/.local/share/opencode/opencode.db
cp -a ~/.local/state/opencode /tmp/opencode/personal-env/.local/state/
rm -rf /tmp/opencode/personal-env/.local/state/opencode/service.json /tmp/opencode/personal-env/.local/state/opencode/pty /tmp/opencode/personal-env/.local/state/opencode/locks
cp -a ~/.cache/opencode /tmp/opencode/personal-env/.cache/

# 4. Скопировать дерево на флешку (метка, не буква диска; после mkfs
#    раздел пустой — старые плоские файлы удалять нечего)
sudo mkdir -p /mnt/keys
sudo mount /dev/disk/by-label/WDISTR_KEYS /mnt/keys
sudo mkdir -p /mnt/keys/personal
sudo cp -a /tmp/opencode/personal-env/. /mnt/keys/personal/
sudo chown -R root:root /mnt/keys/personal
sudo umount /mnt/keys
```

Если метка сразу не появилась в `/dev/disk/by-label` — перечитать
таблицу разделов (`sudo partprobe $DISK`) или переткнуть флешку.

### Автоподхват в живой среде (UEFI, без правок ISO)

Сама живая среда с разделом `WDISTR_KEYS` ничего не делает. Чтобы
персональное окружение подхватывалось само, правится ТОЛЬКО личная
флешка: на разделе кладётся скрипт `apply.sh`, а в загрузочную
запись systemd-boot на EFI-разделе флешки (`ARCHISO_EFI`, vfat,
`loader/entries/01-archiso-linux.conf`) в строку `options`
дописываются два параметра ядра:

    systemd.mount-extra=LABEL=WDISTR_KEYS:/opt:ext4 script=/opt/apply.sh

`systemd.mount-extra=` (systemd 254+, в живой среде 262) монтирует
раздел в `/opt` (в live это пустой каталог; `/mnt` не годится — его
занимает `setup`) до запуска консоли, а штатный
`/root/.automated_script.sh` (его зовёт `.zlogin` при автовходе root)
копирует и запускает `/opt/apply.sh`, который подключает дерево
`/opt/personal` в `/root` ССЫЛКАМИ (не копией): overlay живой среды
имеет `cow_spacesize` 256M (значение по умолчанию в archiso) — копия
~700 МБ переполняет его с «No space left on device», а ссылки места
почти не занимают и opencode работает прямо с флешки. Весь `/root`
подменить нельзя: там лежат живые `AGENTS.md`, `.automated_script.sh`,
`.zlogin` и каталог `wdistr` с конфигом установки. Дистрибутив и
публичный ISO не меняются, личных данных в образе нет.

```fish
sudo mount /dev/disk/by-label/WDISTR_KEYS /mnt/keys
sudo sh -c 'cat > /mnt/keys/apply.sh <<"EOF"
#!/bin/sh
# Персональное окружение с WDISTR_KEYS (смонтирован в /opt):
# каталоги подключаются в /root ссылками, без копирования (overlay
# живой среды имеет cowspace 256M — копия ~700M его переполняет).
SRC=/opt/personal
[ -d "$SRC" ] || exit 0
for p in "$SRC"/* "$SRC"/.[!.]*; do
    [ -e "$p" ] || continue
    name=${p##*/}
    if [ -e "/root/$name" ]; then
        echo "wdistr: /root/$name уже есть, персональный $name пропущен"
        continue
    fi
    ln -s "$p" "/root/$name"
done
rm -f /root/.config/opencode/service.json /root/.local/state/opencode/service.json
echo "wdistr: персональное окружение подключено с WDISTR_KEYS"
EOF'
sudo chmod 755 /mnt/keys/apply.sh
sudo umount /mnt/keys

sudo mkdir -p /mnt/efi
sudo mount /dev/disk/by-label/ARCHISO_EFI /mnt/efi
sudo cp /mnt/efi/loader/entries/01-archiso-linux.conf /mnt/efi/loader/entries/01-archiso-linux.conf.bak
sudo sh -c 'F=/mnt/efi/loader/entries/01-archiso-linux.conf; grep -q "systemd.mount-extra=LABEL=WDISTR_KEYS" "$F" || sed -i "s#^options .*#& systemd.mount-extra=LABEL=WDISTR_KEYS:/opt:ext4 script=/opt/apply.sh#" "$F"'
cat /mnt/efi/loader/entries/01-archiso-linux.conf
sudo umount /mnt/efi
```

Должна получиться строка `options` с тремя параметрами:
`archisobasedir=arch archisosearchuuid=... systemd.mount-extra=... script=...`.

Оговорки: автоподхват работает при загрузке в UEFI (systemd-boot
читает запись с vfat-раздела EFI). При BIOS-загрузке syslinux-конфиг
лежит внутри ISO9660 и не редактируется — там только ручной путь
ниже. `dd` нового ISO затирает и EFI-раздел, и `WDISTR_KEYS` — после
каждой перезаписи флешки разметку, `apply.sh` и правку записи
загрузчика повторять. Дерево около 700 МБ на флешке места не
занимает в tmpfs (ссылки), opencode пишет WAL/состояние прямо на
ext4 раздела.

Вручную (BIOS, старый образ или если автоподхват не сработал) — в
живой среде root, перед запуском `opencode`:

```sh
mount /dev/disk/by-label/WDISTR_KEYS /mnt
ln -s /mnt/personal/.config /root/.config
ln -s /mnt/personal/.local /root/.local
ln -s /mnt/personal/.cache /root/.cache
opencode
```

Что помнить:

- снимок базы делать только `sqlite3 ... ".backup ..."`: копировать
  живой `opencode.db` через `cp` нельзя (WAL пишется параллельно);
- в дереве нет `service.json` (config и state): это привязка к
  адресу/порту живого сервиса рабочей машины, в живой среде он
  помешал бы запуску;
- overlay живой среды (tmpfs cowspace) по умолчанию 256 МБ
  (`cow_spacesize` в archiso hook) — персональное окружение копией в
  `/root` не помещается; потому симлинки. Если когда-нибудь
  понадобится писать в tmpfs больше, параметр `cow_spacesize=2G`
  можно добавить в ту же строку `options` загрузчика;
- всё содержимое окружения — открытым текстом на флешке (ключи,
  история сессий, логи и выводы команд): флешка личная; потерялась —
  отозвать ключ;
- после изменений в opencode на рабочей машине (новые ключи,
  конфиг) повторить сборку дерева и копирование на флешку;
- альтернатива при частых перезаписях ISO — Ventoy (ISO кладётся
  файлом на раздел данных, личные файлы рядом и переживают
  обновление образа), но это другой загрузчик и другая схема, чем
  наша инструкция с `dd`.

## Проверка загрузкой (UEFI)

После перезаписи флешки один раз загрузиться с неё (UEFI-меню
загрузки, Kingston DataTraveler) и проверить:

- живая среда стартует, `cat /proc/cmdline` содержит
  `systemd.mount-extra=LABEL=WDISTR_KEYS:/opt:ext4 script=/opt/apply.sh`;
- `ls -l /root/.config/opencode` — симлинк на
  `/opt/personal/.config/opencode` (и так же `.local`, `.cache`);
- `opencode` запускается с личным конфигом и сессиями, модель отвечает.

После успешной проверки старый бэкап `/tmp/opencode/wdistr-keys-backup`
больше не нужен (tmpfs очистится при перезагрузке сам); свежее дерево
`/tmp/opencode/personal-env` тоже можно не хранить.
