#!/usr/bin/fish
# Сборка OpenCode из тега и установка единственной версией.
#
# Версия обязательна: opencode.fish 2.4.4
# Патчи накладываются из ~/bin/opencode-*.patch после очистки рабочей копии.
#
# Сборка идёт в отдельной рабочей копии ~/src/opencode-v2, чтобы не трогать
# источники в ~/src/opencode. Готовый бинарник кладётся в ~/bin/opencode-<версия>,
# а симлинк ~/bin/opencode указывает на него. Обёртки нет: приложение работает
# со стандартными путями (~/.config/opencode, ~/.local/share/opencode,
# ~/.local/state/opencode, ~/.cache/opencode).
#
# Вместе с бинарником для текущей машины всегда собирается версия под Windows:
# ~/bin/opencode-<версия>.exe.

set VER $argv[1]

if test -z "$VER"; or string match -q -- '-*' $VER
    echo "Укажите версию первым аргументом: opencode.fish <версия>" >&2
    echo "Например: opencode.fish 2.4.4" >&2
    exit 1
end

function fail
    echo "Ошибка: команда завершилась с кодом $status" >&2
    exit 1
end

set SRC ~/src/opencode-v2

# В связанной рабочей копии .git — файл, поэтому проверяем существование, а не каталог.
if not test -e $SRC/.git
    if test -d ~/src/opencode/.git
        git -C ~/src/opencode fetch origin tag v$VER; or fail
        git -C ~/src/opencode worktree add $SRC v$VER; or fail
    else
        git clone https://github.com/sst/opencode.git $SRC; or fail
    end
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

bun install --frozen-lockfile; or fail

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
