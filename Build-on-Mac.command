#!/bin/bash
# Двойной клик в Finder запускает сборку RecPlayJailbreak через Xcode на Mac.
cd "$(dirname "$0")" || exit 1

bash scripts/build-on-mac.sh "$@"
rc=$?

echo ""
if [[ -t 0 ]]; then
    printf "Нажмите любую клавишу, чтобы закрыть окно Terminal... "
    read -n 1 -s -r _ || true
    echo ""
fi

exit "$rc"
