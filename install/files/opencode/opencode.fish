#!/usr/bin/fish
# Сборка OpenCode из тега и установка единственной версией.
#
# Версия обязательна: opencode.fish 2.6.4
# Патчи из ~/bin/opencode-*.patch написаны под v2.6.4 и накладываются после очистки
# рабочей копии. Опыт 2026-12-12: на теге 2.4.4 первые четыре ложатся, а пятый падает
# на packages/tui/src/context/data.tsx:24 — там ещё нет transcriptMedia(), вокруг
# которого строится контекст патча. При смене тега проверять, что git apply проходит
# для всех файлов, а не только для usage-limits.ts.
#
# Сборка идёт в ~/src/opencode: перед каждым тегом каталог сбрасывается через
# switch -f и clean -fd, поэтому постоянных правок в нём нет. Готовый бинарник
# кладётся в ~/bin/opencode-<версия>, а симлинк ~/bin/opencode указывает на него. Обёртки нет: приложение работает
# со стандартными путями (~/.config/opencode, ~/.local/share/opencode,
# ~/.local/state/opencode, ~/.cache/opencode).
#
# Вместе с бинарником для текущей машины всегда собирается версия под Windows:
# ~/bin/opencode-<версия>.exe.

set VER $argv[1]

if test -z "$VER"; or string match -q -- '-*' $VER
    echo "Укажите версию первым аргументом: opencode.fish <версия>" >&2
    echo "Например: opencode.fish 2.5.1" >&2
    exit 1
end

function fail
    echo "Ошибка: команда завершилась с кодом $status" >&2
    exit 1
end

set SRC ~/src/opencode

# Каталог сборки — обычный клон, а не связанная рабочая копия: объектов и
# настроек достаточно в нём самом.
if not test -e $SRC/.git
    git clone https://github.com/sst/opencode.git $SRC; or fail
end

# Опыт 2026-12-05: каталог с исходниками уехал в корзину, а рабочая копия
# ~/src/opencode-v2 осталась со ссылкой в пустоту. Файл .git при этом на месте,
# поэтому проверка на существование его пропускала, и скрипт падал на git fetch
# с кодом 128 и невнятным «gitfile does not point to a valid repository».
# Проверяем, что git действительно открывает каталог, и говорим об этом прямо.
if not git -C $SRC rev-parse --git-dir >/dev/null 2>&1
    echo "Репозиторий $SRC непригоден: git не открывает его служебный каталог." >&2
    echo "Удалите каталог и запустите снова — он будет склонирован заново." >&2
    exit 1
end

cd $SRC; or fail

git fetch origin tag v$VER; or fail
git switch -f --detach v$VER; or fail
git clean -fd; or fail

# Патчи лежат вне репозитория: switch -f и clean сбрасывают рабочую копию,
# поэтому единственный источник правок — файлы ~/bin/opencode-*.patch.
for patch in ~/bin/opencode-*.patch
    test -e $patch; or continue
    git apply $patch; or fail
end

# Окна пикового тарифа в патче — последние известные; models.dev отдаёт Go-модели без
# множителей, а эндпоинт лимитов — только метры, так что в рантайме их взять неоткуда.
# Здесь сборка перезаписывает таблицу свежими значениями из каталога Go. Ключ скрипт
# берёт из таблицы credential в ~/.local/share/opencode/opencode.db. Если спросить каталог
# не удалось (нет сети или ключа), остаются значения, которые нёс патч.
# Ту же сверку ежедневно запускает пользовательский таймер opencode-watch.timer:
# ~/.config/systemd/user/opencode-watch.{timer,service} → ~/bin/opencode-watch.ts.
bun ~/bin/opencode-peaks.ts --write $SRC; or fail

bun install --frozen-lockfile; or fail

# v2.6.3+ встраивает в CLI Rune Web bundle из packages/desktop/target/web: без него
# бинарник собирается только с --skip-web-ui и не отдаёт web-UI (мобильный браузер).
# Сборка bundle требует pwsh (AUR powershell-bin), rustup с целью wasm32 и
# wasm-bindgen ровно версии из Cargo.lock (сейчас 0.2.129).
cd packages/desktop; or fail
OPENCODE_VERSION=$VER pwsh scripts/web.ps1 -NoServe; or fail
cd $SRC; or fail

# v2 собирает CLI из packages/cli, а не из packages/opencode.
# --single собирает только хост-платформу и проверяет бинарник.
OPENCODE_VERSION=$VER bun run ./packages/cli/script/build.ts --single; or fail
install -m 0755 ./packages/cli/dist/cli-linux-x64/bin/opencode ~/bin/opencode-$VER; or fail
ln -sfn opencode-$VER ~/bin/opencode; or fail

# OPENCODE_TARGET фильтрует цели штатно, копировать build.ts не нужно.
OPENCODE_VERSION=$VER OPENCODE_TARGET=windows-x64 bun run ./packages/cli/script/build.ts; or fail
install -m 0644 ./packages/cli/dist/cli-windows-x64/bin/opencode.exe ~/bin/opencode-$VER.exe; or fail

echo "Собрано: ~/bin/opencode-$VER"
echo "Собрано: ~/bin/opencode-$VER.exe"
echo "Запуск: opencode"
