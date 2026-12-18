type: инструкция
category: USB/Запись образа
title: Запись ISO на флешку (dd) и sync только по своему диску
summary:
  Запись образа: определить диск по lsblk (размер, модель, TRAN=usb), размонтировать его разделы и писать dd conv=fsync на ЦЕЛОЕ устройство, не на раздел.
  conv=fsync у dd дописывает содержимое до выхода — отдельный sync не обязателен; если нужен, то sync /dev/sdX по конкретному устройству, а не глобальный, который ждёт все записи системы.
  В свободном месте после образа можно сделать раздел WDISTR_KEYS с личным конфигом и ключом opencode — в живой среде смонтировать и скопировать в /root.
date: 2026-10-14

## Определить флешку

```sh
lsblk -o NAME,SIZE,TYPE,TRAN,MOUNTPOINT,MODEL
```

Смотреть на `TYPE=disk`, `TRAN=usb` и размер/модель. НЕ писать
образ на уже смонтированные диски с данными — назначение должно быть
очевидно (спасательная флешка, пустое устройство).

## Запись

Разделы флешки должны быть размонтированы, иначе dd упадёт с
«Device or resource busy»:

```sh
sudo umount /dev/sdX1 /dev/sdX2 2>/dev/null
sudo dd if=/путь/к/образ.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

Важно: `of=/dev/sdX` — ЦЕЛОЕ устройство без номера раздела; образ
(гибридный ISO) сам создаёт свою разметку, содержимое флешки
затирается целиком.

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

## Личный конфиг и ключ opencode на той же флешке

В образе зашит весь образ до конца ISO (1,9 ГиБ), дальше на флешке
остаётся свободное место. Туда можно завести третий раздел с личными
файлами — открытый код дистрибутива не меняется, пересборка ISO не
нужна. Раздел нужен для живой среды: её `/root` — tmpfs, после
перезагрузки конфиг и ключ исчезают, а в публичный ISO личное класть
нельзя.

Оговорка: `dd` перезаписывает таблицу разделов из образа — после
каждой новой записи ISO третий раздел и файлы на нём исчезают, шаг
повторяется. На этот момент таблица MBR (dos) образа содержит два
раздела (ISO9660 и EFI vfat); запись в пустой слот MBR не трогает
загрузочный код и файловую систему ISO, но один раз после процедуры
стоит загрузиться с флешки и убедиться, что она грузится.

```fish
# 1. Раздел в свободном месте после образа (проверить размер до mkfs!)
echo ',+,L' | sudo sfdisk -a /dev/sdX
lsblk -f /dev/sdX

# 2. Формат и метка
sudo mkfs.ext4 -L WDISTR_KEYS -m 0 /dev/sdX3

# 3. Положить конфиг и ключи (файлы — с рабочей машины)
sudo mkdir -p /mnt/keys
sudo mount /dev/disk/by-label/WDISTR_KEYS /mnt/keys
sudo install -m 600 ~/.config/opencode/opencode.jsonc /mnt/keys/opencode.jsonc
test -f ~/.config/opencode/nano-gpt.key && sudo install -m 600 ~/.config/opencode/nano-gpt.key /mnt/keys/nano-gpt.key
test -f ~/.local/share/opencode/auth.json && sudo install -m 600 ~/.local/share/opencode/auth.json /mnt/keys/auth.json
sudo umount /mnt/keys
```

Если метка сразу не появилась в `/dev/disk/by-label` — перечитать
таблицу разделов (`sudo partprobe /dev/sdX`) или переткнуть флешку.

### Автоподхват в живой среде (UEFI, без правок ISO)

Сама живая среда с разделом `WDISTR_KEYS` ничего не делает. Чтобы
конфиг и ключи подхватывались сами, правится ТОЛЬКО личная флешка:
на разделе рядом с конфигом кладётся скрипт `apply.sh`, а в
загрузочную запись systemd-boot на EFI-разделе флешки
(`ARCHISO_EFI`, vfat, `loader/entries/01-archiso-linux.conf`) в
строку `options` дописываются два параметра ядра:

    systemd.mount-extra=LABEL=WDISTR_KEYS:/opt:ext4 script=/opt/apply.sh

`systemd.mount-extra=` (systemd 254+, в живой среде 262) монтирует
раздел в `/opt` (в live это пустой каталог; `/mnt` не годится — его
занимает `setup`) до запуска консоли, а штатный
`/root/.automated_script.sh` (его зовёт `.zlogin` при автовходе root)
копирует и запускает `/opt/apply.sh`. Дистрибутив и публичный ISO не
меняются, личных данных в образе нет.

Скрипт на разделе (записать один раз после форматирования):

```fish
sudo mkdir -p /mnt/keys
sudo mount /dev/sdd3 /mnt/keys
sudo sh -c 'cat > /mnt/keys/apply.sh <<"EOF"
#!/bin/sh
# Личный скрипт живой среды (лежит на WDISTR_KEYS, монтируется в /opt).
SRC=/opt
mkdir -p /root/.config/opencode /root/.local/share/opencode
if [ -f "$SRC/opencode.jsonc" ]; then
    install -m 600 "$SRC/opencode.jsonc" /root/.config/opencode/opencode.jsonc
fi
if [ -f "$SRC/nano-gpt.key" ]; then
    install -m 600 "$SRC/nano-gpt.key" /root/.config/opencode/nano-gpt.key
fi
if [ -f "$SRC/auth.json" ]; then
    install -m 600 "$SRC/auth.json" /root/.local/share/opencode/auth.json
fi
echo "wdistr: конфиг opencode загружен с WDISTR_KEYS"
EOF'
sudo chmod 755 /mnt/keys/apply.sh
sudo umount /mnt/keys

sudo mkdir -p /mnt/efi
sudo mount /dev/sdd2 /mnt/efi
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
загрузчика повторять.

Вручную (BIOS, старый образ или если автоподхват не сработал) — в
живой среде root, перед запуском `opencode`:

```sh
mkdir -p /root/.config/opencode /root/.local/share/opencode
mount /dev/disk/by-label/WDISTR_KEYS /mnt
install -m 600 /mnt/opencode.jsonc /root/.config/opencode/opencode.jsonc
test -f /mnt/nano-gpt.key && install -m 600 /mnt/nano-gpt.key /root/.config/opencode/nano-gpt.key
test -f /mnt/auth.json && install -m 600 /mnt/auth.json /root/.local/share/opencode/auth.json
opencode
```

Что помнить:

- конфиг из `~/.config/opencode/opencode.jsonc` может содержать
  локальные провайдеры (`127.0.0.1`) и MCP-серверы (`fff`,
  `codebase-memory-mcp` и т. п.), которых в живой среде нет; для
  флешки лучше держать упрощённую копию только с внешним провайдером
  и его ключом (либо проверить в деле, что лишние записи не мешают);
- opencode v2 хранит учётки OAuth (`opencode auth login`) в базе
  `~/.local/share/opencode/opencode.db` (таблица `credential`), а не
  в `auth.json` — в живой среде окажутся только провайдеры, ключи
  которых лежат в `opencode.jsonc`/отдельном файле ключа; модель по
  умолчанию из такого конфига может смотреть на провайдера без
  ключа, тогда в TUI нужно выбрать модель провайдера с ключом (или
  поправить `"model"` в копии конфига на флешке);
- ключ лежит на флешке открытым текстом: флешка потерялась — ключ
  отозвать;
- после смены ключа/конфига обновить файл на разделе (смонтировать и
  снова `install`);
- альтернатива при частых перезаписях ISO — Ventoy (ISO кладётся
  файлом на раздел данных, личные файлы рядом и переживают
  обновление образа), но это другой загрузчик и другая схема, чем
  наша инструкция с `dd`.
