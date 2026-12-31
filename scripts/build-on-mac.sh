#!/usr/bin/env bash
# build-on-mac.sh — сборка, подпись Apple ID и установка RecPlayJailbreak на Mac (Xcode 27+).
#
# Режимы:
#   --mode install   собрать с подписью вашего Apple ID и сразу установить на подключённый iPhone по USB
#   --mode signed    собрать подписанный RecPlayJailbreak-signed.ipa на Рабочий стол Mac
#   --mode unsigned  собрать неподписанный RecPlayJailbreak-unsigned.ipa на Рабочий стол Mac
#                    (для Sideloadly / AltStore / PlumeImpactor / 3uTools)
#
# Если --mode не передан и скрипт запущен из Terminal / двойным кликом по .command — спросит в меню.
# Совместимо с системным /bin/bash 3.2 на macOS.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE=""
TEAM_ID=""
UDID=""
BUNDLE_ID=""
CONFIGURATION="Release"
ASSUME_YES=0

print_help() {
    cat <<'EOF'
Использование: scripts/build-on-mac.sh [опции]

  --mode install|signed|unsigned   Режим работы (без него откроется интерактивное меню)
  --team TEAM_ID                  10-символьный Team ID Apple Developer / Personal Team
                                  (по умолчанию определяется из сертификатов в Keychain)
  --udid UDID                     UDID целевого iPhone (по умолчанию ищется среди подключённых)
  --bundle-id BUNDLE_ID           Свой Bundle ID (по умолчанию com.recplay.jailbreak)
  --configuration Release|Debug   Конфигурация сборки (по умолчанию Release)
  -y, --yes                       Не спрашивать подтверждение sudo для лицензии/first-launch Xcode
  -h, --help                      Эта справка

Примеры:
  bash scripts/build-on-mac.sh
  bash scripts/build-on-mac.sh --mode install
  bash scripts/build-on-mac.sh --mode unsigned
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --mode нужно install, signed или unsigned" >&2; exit 2; }
            MODE="$2"; shift 2 ;;
        --team)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --team нужен Team ID" >&2; exit 2; }
            TEAM_ID="$2"; shift 2 ;;
        --udid)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --udid нужен UDID" >&2; exit 2; }
            UDID="$2"; shift 2 ;;
        --bundle-id)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --bundle-id нужен Bundle ID" >&2; exit 2; }
            BUNDLE_ID="$2"; shift 2 ;;
        --configuration)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --configuration нужно Release или Debug" >&2; exit 2; }
            CONFIGURATION="$2"; shift 2 ;;
        -y|--yes)
            ASSUME_YES=1; shift ;;
        -h|--help)
            print_help; exit 0 ;;
        *)
            echo "Ошибка: неизвестный аргумент '$1'" >&2
            print_help >&2
            exit 2 ;;
    esac
done

case "$CONFIGURATION" in
    Release|Debug) ;;
    *) echo "Ошибка: --configuration должна быть Release или Debug" >&2; exit 2 ;;
esac

if [[ -n "$MODE" ]]; then
    case "$MODE" in
        install|signed|unsigned) ;;
        *) echo "Ошибка: --mode должен быть install, signed или unsigned" >&2; exit 2 ;;
    esac
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Ошибка: build-on-mac.sh работает только на macOS (сейчас $(uname -s))." >&2
    echo "Скопируйте эту папку проекта на Mac с установленным Xcode 27 и запустите там." >&2
    exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "Ошибка: xcodebuild не найден. Установите Xcode 27 и выполните:" >&2
    echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
    exit 1
fi

ask_confirm() {
    local prompt="$1" reply=""
    if [[ "$ASSUME_YES" -eq 1 ]]; then
        return 0
    fi
    if [[ ! -t 0 ]]; then
        echo "Нет интерактивного ввода — выполните вручную в Terminal команду из подсказки выше, либо добавьте -y." >&2
        return 1
    fi
    read -r -p "$prompt [y/N]: " reply || reply=""
    case "$reply" in
        y|Y|yes|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

echo "================================================================"
echo " RecPlayJailbreak — сборка и подпись на macOS"
echo " Проект: $ROOT_DIR"
echo "================================================================"

# 1. Подготовка Xcode: путь, лицензия, первый запуск (iOS Device Support)
XCODE_PATH="$(xcode-select -p 2>/dev/null || true)"
echo "Активный Developer-путь: $XCODE_PATH"
if ! xcodebuild -version >/dev/null 2>&1; then
    echo "Лицензия Xcode ещё не принята."
    if ask_confirm "Принять лицензию сейчас (sudo xcodebuild -license accept)?"; then
        sudo xcodebuild -license accept
    else
        echo "Выполните в Terminal: sudo xcodebuild -license accept" >&2
        exit 1
    fi
fi

if ! xcodebuild -check-first-launch-status >/dev/null 2>&1; then
    echo "Xcode ещё не выполнял первичную установку компонентов (iOS Device Support и др.)."
    if ask_confirm "Выполнить sudo xcodebuild -runFirstLaunch сейчас (может занять 1-3 минуты)?"; then
        sudo xcodebuild -runFirstLaunch
    else
        echo "Выполните в Terminal: sudo xcodebuild -runFirstLaunch" >&2
        exit 1
    fi
fi

echo "=== Xcode / SDK ==="
xcodebuild -version
xcodebuild -sdk iphoneos -version || true

# 2. Интерактивный выбор режима
if [[ -z "$MODE" ]]; then
    if [[ -t 0 ]]; then
        echo ""
        echo "Выберите, что нужно сделать:"
        echo "  1) Собрать с подписью моего Apple ID и СРАЗУ установить на iPhone по USB (рекомендуется на Mac)"
        echo "  2) Собрать ПОДПИСАННЫЙ файл RecPlayJailbreak-signed.ipa на Рабочий стол Mac"
        echo "  3) Собрать НЕПОДПИСАННЫЙ RecPlayJailbreak-unsigned.ipa на Рабочий стол Mac"
        printf "Ваш выбор [1]: "
        choice=""
        read -r choice || choice=""
        case "${choice:-1}" in
            1) MODE="install" ;;
            2) MODE="signed" ;;
            3) MODE="unsigned" ;;
            *) echo "Неизвестный выбор." >&2; exit 2 ;;
        esac
    else
        echo "Ошибка: без интерактивного ввода укажите --mode install, signed или unsigned" >&2
        exit 2
    fi
fi

echo "Выбран режим: $MODE"

# 3. Поиск подключённых iPhone/iPad (UDID, модель, версия iOS)
detect_devices() {
    xcrun xctrace list devices 2>/dev/null | /usr/bin/python3 -c '
import re, sys
for line in sys.stdin:
    line = line.strip()
    if line.startswith("== Simulators"):
        break
    if not (line.startswith("iPhone") or line.startswith("iPad")):
        continue
    m = re.match(r"^(.*?)\s*\(([0-9]+\.[0-9.]+)\)\s*\(([0-9A-Fa-f-]{20,45})\)\s*$", line)
    if m:
        name, ver, udid = m.group(1), m.group(2), m.group(3)
        if "Mac" not in name:
            print("\t".join([udid, name, ver]))
' || true
}

# 4. Для режимов с подписью — подбираем Team ID и UDID целевого iPhone
if [[ "$MODE" == "signed" || "$MODE" == "install" ]]; then
    if [[ -z "$TEAM_ID" ]]; then
        TEAMS_RAW="$(security find-identity -v -p codesigning 2>/dev/null | /usr/bin/python3 -c '
import re, sys
seen = []
for line in sys.stdin:
    if ("Apple Development:" not in line) and ("iPhone Developer:" not in line):
        continue
    for m in re.findall(r"\(([A-Z0-9]{10})\)", line):
        if m not in seen:
            seen.append(m)
for t in seen:
    print(t)
' || true)"

        TEAM_COUNT="$(printf '%s\n' "$TEAMS_RAW" | grep -c '[A-Z0-9]' || true)"
        if [[ "$TEAM_COUNT" == "1" ]]; then
            TEAM_ID="$(printf '%s\n' "$TEAMS_RAW" | grep '[A-Z0-9]' | head -1)"
            echo "Найден Apple Development Team ID в Keychain: $TEAM_ID"
        elif [[ "$TEAM_COUNT" -gt 1 ]]; then
            echo "В Keychain найдено несколько Team ID:"
            i=1
            while IFS= read -r t; do
                [[ -z "$t" ]] && continue
                echo "  $i) $t"
                i=$((i + 1))
            done <<< "$TEAMS_RAW"
            if [[ -t 0 ]]; then
                printf "Введите номер или сам 10-значный Team ID: "
                t_in=""
                read -r t_in || t_in=""
                case "$t_in" in
                    1|2|3|4|5)
                        TEAM_ID="$(printf '%s\n' "$TEAMS_RAW" | sed -n "${t_in}p")"
                        ;;
                    *)
                        TEAM_ID="$t_in"
                        ;;
                esac
            fi
        fi

        if [[ -z "$TEAM_ID" ]]; then
            echo ""
            echo "Сертификат Apple Development в Keychain не найден. Сначала добавьте ваш Apple ID в Xcode:"
            echo "  1. Откройте Xcode -> в меню Settings... (Cmd+,) -> вкладка Accounts."
            echo "  2. Нажмите '+' -> Apple ID -> войдите своим Apple ID (подойдёт и бесплатный, Personal Team)."
            echo "  3. Нажмите 'Manage Certificates...' -> '+' -> Apple Development (если кнопка активна), затем Done."
            echo "  Затем перезапустите этот скрипт. Либо укажите Team ID вручную ниже."
            if [[ -t 0 ]]; then
                printf "Введите 10-значный Team ID (Enter — выйти): "
                read -r TEAM_ID || TEAM_ID=""
            fi
            [[ -n "$TEAM_ID" ]] || { echo "Team ID не указан." >&2; exit 1; }
        fi
    fi

    if [[ -z "$UDID" ]]; then
        DEVICES_LIST="$(detect_devices)"
        DEV_COUNT="$(printf '%s\n' "$DEVICES_LIST" | grep -c '[0-9A-Fa-f]' || true)"
        if [[ "$DEV_COUNT" == "0" ]]; then
            echo ""
            echo "Подключённые iPhone по USB не обнаружены через xctrace."
            echo "Подключите iPhone кабелем к Mac, разблокируйте экран и нажмите «Доверять» на телефоне."
            echo "UDID можно посмотреть в Xcode: Window -> Devices and Simulators -> ваш iPhone -> строка Identifier."
            if [[ -t 0 ]]; then
                printf "Введите UDID устройства (Enter — попробовать собрать без привязки к UDID): "
                read -r UDID || UDID=""
            fi
        elif [[ "$DEV_COUNT" == "1" ]]; then
            UDID="$(printf '%s\n' "$DEVICES_LIST" | head -1 | cut -f1)"
            D_NAME="$(printf '%s\n' "$DEVICES_LIST" | head -1 | cut -f2)"
            D_IOS="$(printf '%s\n' "$DEVICES_LIST" | head -1 | cut -f3)"
            echo "Найден подключённый iPhone: $D_NAME, iOS $D_IOS, UDID $UDID"
            IOS_MAJOR="$(printf '%s' "$D_IOS" | cut -d. -f1)"
            IOS_MINOR="$(printf '%s' "$D_IOS" | cut -d. -f2)"
            if [[ "$IOS_MAJOR" != "27" ]]; then
                echo ""
                echo "ВНИМАНИЕ: на устройстве iOS $D_IOS. Движок Terminus работает ТОЛЬКО на iOS 27.0–27.2.1"
                echo "(и не на сборках 24C5037*). На iOS 18 / 26 / 27.3+ ядерный эксплойт не сработает —"
                echo "приложение установится, но честно покажет несовместимость."
            elif [[ "$IOS_MAJOR" == "27" && "$IOS_MINOR" -gt 2 ]]; then
                echo ""
                echo "ВНИМАНИЕ: на устройстве iOS $D_IOS — новее 27.2.1. Возможность Terminus на нём не гарантируется."
            fi
            if [[ "$MODE" == "install" ]]; then
                # для install UDID обязателен как устройство установки
                true
            fi
        else
            echo "Подключено несколько iOS-устройств:"
            i=1
            while IFS=$'\t' read -r u n v; do
                [[ -z "$u" ]] && continue
                echo "  $i) $n (iOS $v) — UDID $u"
                i=$((i + 1))
            done <<< "$DEVICES_LIST"
            if [[ -t 0 ]]; then
                printf "Выберите номер устройства [1]: "
                d_in=""
                read -r d_in || d_in=""
                UDID="$(printf '%s\n' "$DEVICES_LIST" | sed -n "${d_in:-1}p" | cut -f1)"
            else
                UDID="$(printf '%s\n' "$DEVICES_LIST" | head -1 | cut -f1)"
            fi
        fi
    fi

    if [[ "$MODE" == "install" && -z "$UDID" ]]; then
        echo "Для режима install нужен UDID подключённого iPhone." >&2
        exit 1
    fi
fi

# 5. Папка вывода — Рабочий стол Mac
DESKTOP_DIR="$HOME/Desktop"
[[ -d "$DESKTOP_DIR" ]] || mkdir -p "$DESKTOP_DIR" 2>/dev/null || DESKTOP_DIR="$HOME"

if [[ "$MODE" == "unsigned" ]]; then
    OUT_IPA="$DESKTOP_DIR/RecPlayJailbreak-unsigned.ipa"
else
    OUT_IPA="$DESKTOP_DIR/RecPlayJailbreak-signed.ipa"
fi

LOG_DIR="$ROOT_DIR/build/logs"
mkdir -p "$LOG_DIR"

run_build() {
    local bid="$1"
    local log_file="$LOG_DIR/xcodebuild-$(date +%Y%m%d-%H%M%S).log"
    LOG_FILE_CURRENT="$log_file"
    ARGS=(-o "$OUT_IPA" --configuration "$CONFIGURATION")
    if [[ "$MODE" == "signed" || "$MODE" == "install" ]]; then
        ARGS+=(--team "$TEAM_ID")
        [[ -n "$UDID" ]] && ARGS+=(--udid "$UDID")
    fi
    [[ -n "$bid" ]] && ARGS+=(--bundle-id "$bid")

    echo ""
    echo "Запускаю сборку: scripts/build-ios.sh ${ARGS[*]}"
    echo "Лог сборки сохраняется в: $log_file"
    if bash "$ROOT_DIR/scripts/build-ios.sh" "${ARGS[@]}" 2>&1 | tee "$log_file"; then
        return 0
    fi
    return 1
}

echo ""
echo "=== Сборка (статическая проверка -> xcodebuild -> проверка бандла -> упаковка IPA) ==="
LOG_FILE_CURRENT="$LOG_DIR/build.log"
BUILD_OK=0
if run_build "$BUNDLE_ID"; then
    BUILD_OK=1
elif [[ "$MODE" != "unsigned" && -z "$BUNDLE_ID" ]] && grep -qiE "is not available|Please enter a different string|App ID.*not available|Failed to register.*bundle" "$LOG_FILE_CURRENT"; then
    SUFFIX="$(/usr/bin/python3 -c 'import secrets; print(secrets.token_hex(4))')"
    BUNDLE_ID="com.recplay.jailbreak.$SUFFIX"
    echo ""
    echo "Стандартный Bundle ID занят. Повторяю сборку с уникальным Bundle ID: $BUNDLE_ID"
    if run_build "$BUNDLE_ID"; then
        BUILD_OK=1
    fi
fi

if [[ "$BUILD_OK" -ne 1 ]]; then
    echo ""
    echo "СБОРКА ЗАВЕРШИЛАСЬ С ОШИБКОЙ. Полный лог: $LOG_FILE_CURRENT" >&2
    echo "Последние строки с ошибками:" >&2
    grep -E "error:|Ошибка|FAILED|failed" "$LOG_FILE_CURRENT" | tail -25 >&2 || true
    exit 1
fi

APP_BUNDLE="$ROOT_DIR/build/DerivedData/Build/Products/${CONFIGURATION}-iphoneos/RecPlayJailbreak.app"

echo ""
echo "================================================================"
echo "СБОРКА УСПЕШНА!"
echo "Файл IPA:  $OUT_IPA"
shasum -a 256 "$OUT_IPA" || true
echo "Бандл .app (подписанный при режимах install/signed): $APP_BUNDLE"
echo "================================================================"

if [[ "$MODE" == "install" ]]; then
    echo ""
    echo "=== Установка на iPhone через Xcode devicectl (по USB) ==="
    DEVCTL_JSON="$ROOT_DIR/build/devicectl-devices.json"
    DEV_ID=""
    if xcrun devicectl list devices --json-output "$DEVCTL_JSON" --timeout 30 >/dev/null 2>&1; then
        DEV_ID="$(/usr/bin/python3 - "$DEVCTL_JSON" "$UDID" <<'PYEOF'
import json, sys
from pathlib import Path
p = Path(sys.argv[1])
udid = sys.argv[2]
try:
    data = json.loads(p.read_text(encoding="utf-8"))
    devs = (data.get("result") or {}).get("devices") or []
    for d in devs:
        hw = d.get("hardwareProperties") or {}
        if hw.get("udid") == udid:
            print(d.get("identifier") or "")
            break
except Exception:
    pass
PYEOF
)"
    fi
    [[ -z "$DEV_ID" ]] && DEV_ID="$UDID"

    INSTALL_OK=0
    if [[ -d "$APP_BUNDLE" ]] && xcrun devicectl device install app --device "$DEV_ID" "$APP_BUNDLE"; then
        INSTALL_OK=1
    elif xcrun devicectl device install app --device "$DEV_ID" "$OUT_IPA"; then
        INSTALL_OK=1
    fi

    if [[ "$INSTALL_OK" -eq 1 ]]; then
        echo ""
        echo "УСТАНОВКА НА УСТРОЙСТВО ВЫПОЛНЕНА."
        echo "Дальше на самом iPhone:"
        echo "  1. Настройки -> Основные -> VPN и управление устройством -> выберите ваш Apple ID -> «Доверять»."
        echo "  2. Подключите телефон к Wi-Fi (на холодном старте Terminus может скачивать kernelcache до ~5 минут)."
        echo "  3. Запустите приложение RecPlay Jailbreak на экране iPhone."
    else
        echo "Авто-установка через devicectl не прошла, но IPA собран и подписан: $OUT_IPA" >&2
        echo "Установите вручную через Xcode: Window -> Devices and Simulators -> выберите iPhone ->" >&2
        echo "  раздел Installed Apps -> '+' -> выберите файл $APP_BUNDLE (или $OUT_IPA)." >&2
    fi
else
    open -R "$OUT_IPA" 2>/dev/null || true
fi
