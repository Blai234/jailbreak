#!/usr/bin/env bash
# Подпись уже собранного (unsigned) RecPlayJailbreak.ipa на Linux и установка на iPhone.
#
# Использует plumesign (CLI PlumeImpactor, https://github.com/claration/impactor)
# и libimobiledevice-утилиты (idevicepair / ideviceinfo / ideviceinstaller).
# Если утилиты не стоят в системе, автоматически находит их в ~/Legacy-iOS-Kit
# (включая LD_LIBRARY_PATH с libssl.so.35/libcrypto.so.35 из подпапки lib/).
#
# ВАЖНО: скрипт НЕ передаёт пароль от Apple ID и не обходит 2FA — использует
# уже авторизованную сессию plumesign (~/.config/PlumeImpactor/accounts.json)
# либо предлагает выполнить интерактивный `plumesign account login`.
#
# Примеры:
#   ./scripts/sign-and-install.sh -i RecPlayJailbreak-unsigned.ipa
#   ./scripts/sign-and-install.sh --no-install        # только получить подписанный IPA на рабочем столе
#   ./scripts/sign-and-install.sh -i build/RecPlayJailbreak-unsigned.ipa --udid 00008110-XXXXXXXXXXXX

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

INPUT_IPA=""
OUTPUT_IPA=""
UDID=""
NO_INSTALL=0
NO_REGISTER=0
DOWNLOAD_PLUMESIGN=0
PLUMESIGN_OVERRIDE=""

print_usage() {
    cat <<'EOF'
Использование: scripts/sign-and-install.sh [опции]

Опции:
  -i, --input PATH            Путь к unsigned .ipa (если не задан — ищется самый
                              свежий RecPlayJailbreak*.ipa в текущей папке,
                              build/ и на рабочем столе)
  -o, --output PATH           Куда сохранить подписанный .ipa
                              (по умолчанию ~/Рабочий стол/RecPlayJailbreak-signed.ipa)
  --udid UDID                 UDID целевого iPhone (если не задан — определяется
                              автоматически с подключённого по USB устройства)
  --no-install                Только подписать .ipa (не устанавливать на устройство)
  --no-register               Не пытаться зарегистрировать UDID в Apple Developer
  --download-plumesign        Скачать последнюю версию plumesign в ~/.local/bin,
                              если plumesign не найден на машине
  --plumesign PATH            Явный путь к бинарнику plumesign
  -h, --help                  Показать эту справку

Особенности на этом компьютере (Linux):
  • plumesign уже лежит в ~/Legacy-iOS-Kit/saved/plumesign-linux-x86_64;
  • Apple ID аккаунты сохранены в ~/.config/PlumeImpactor (скрипт явно ставит
    XDG_CONFIG_HOME=$HOME/.config, чтобы настройки находились даже при запуске
    из Flatpak/sandbox окружения, где XDG_CONFIG_HOME другой);
  • idevicepair / ideviceinfo / ideviceinstaller берутся из системного PATH либо
    из ~/Legacy-iOS-Kit/bin/linux/<arch> с его библиотеками в lib/.

Безопасность и срок действия подписи:
  • Бесплатный Apple ID: сертификат и профиль живут 7 дней (потом нужно
    переподписать и поставить заново — данные приложения в Documents при
    переподписи с тем же bundle id и тем же Apple ID обычно сохраняются, но
    закэшированный kernelcache лучше перекачать при смене профиля).
  • Платный Apple Developer ($99/год): профиль действует до 1 года.
  • После первой установки на iPhone включите интернет (Wi-Fi), откройте
    Настройки → Основные → VPN и управление устройством и доверьте сертификату.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -i|--input)
            [[ $# -ge 2 ]] || { echo "Ошибка: для $1 нужен путь" >&2; exit 2; }
            INPUT_IPA="$2"
            shift 2
            ;;
        -o|--output)
            [[ $# -ge 2 ]] || { echo "Ошибка: для $1 нужен путь" >&2; exit 2; }
            OUTPUT_IPA="$2"
            shift 2
            ;;
        --udid)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --udid нужно значение" >&2; exit 2; }
            UDID="$2"
            shift 2
            ;;
        --no-install) NO_INSTALL=1; shift ;;
        --no-register) NO_REGISTER=1; shift ;;
        --download-plumesign) DOWNLOAD_PLUMESIGN=1; shift ;;
        --plumesign)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --plumesign нужен путь" >&2; exit 2; }
            PLUMESIGN_OVERRIDE="$2"
            shift 2
            ;;
        -h|--help)
            print_usage
            exit 0
            ;;
        *)
            # Поддерживаем также позиционный аргумент с путём к IPA
            if [[ -z "$INPUT_IPA" && "$1" != -* ]]; then
                INPUT_IPA="$1"
                shift
            else
                echo "Ошибка: неизвестный аргумент '$1'" >&2
                print_usage >&2
                exit 2
            fi
            ;;
    esac
done

desktop_dir() {
    local d=""
    if command -v xdg-user-dir >/dev/null 2>&1; then
        d="$(xdg-user-dir DESKTOP 2>/dev/null || true)"
    fi
    if [[ -z "$d" || ! -d "$d" ]]; then
        if [[ -d "$HOME/Рабочий стол" ]]; then d="$HOME/Рабочий стол"; else d="$HOME/Desktop"; fi
    fi
    mkdir -p "$d"
    printf '%s' "$d"
}

DESKTOP="$(desktop_dir)"

# Если настоящий пользовательский каталог ~/.config содержит профили Plumesign —
# используем его явно (иначе Flatpak XDG_CONFIG_HOME прячет accounts.json).
if [[ -f "$HOME/.config/PlumeImpactor/accounts.json" ]]; then
    export XDG_CONFIG_HOME="$HOME/.config"
fi

# ---------------------------------------------------------------------------
# Поиск входного .ipa
# ---------------------------------------------------------------------------
if [[ -z "$INPUT_IPA" ]]; then
    CANDIDATES=()
    for dir in "$PWD" "$PROJECT_ROOT/build" "$DESKTOP"; do
        for f in "$dir"/RecPlayJailbreak-unsigned.ipa "$dir"/RecPlayJailbreak.ipa; do
            [[ -f "$f" ]] && CANDIDATES+=("$f")
        done
    done
    if [[ ${#CANDIDATES[@]} -gt 0 ]]; then
        # Берём самый свежий по времени изменения через python3 (без GNU-зависимостей в sort)
        INPUT_IPA="$(python3 - "${CANDIDATES[@]}" <<'PYEOF'
import os, sys
paths = sorted(set(sys.argv[1:]), key=lambda p: os.path.getmtime(p), reverse=True)
print(paths[0])
PYEOF
)"
    fi
fi

if [[ -z "$INPUT_IPA" || ! -f "$INPUT_IPA" ]]; then
    echo "Ошибка: не найден исходный unsigned .ipa (указано: '${INPUT_IPA:-пусто}')." >&2
    echo "Сначала скачайте его из GitHub Actions скриптом fetch-ci-ipa.sh или соберите на macOS." >&2
    echo "Укажите путь явно: $0 -i /путь/к/RecPlayJailbreak-unsigned.ipa" >&2
    exit 1
fi

INPUT_IPA="$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$INPUT_IPA")"

if [[ -z "$OUTPUT_IPA" ]]; then
    OUTPUT_IPA="$DESKTOP/RecPlayJailbreak-signed.ipa"
fi
OUTPUT_IPA="$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$OUTPUT_IPA")"
if [[ "$OUTPUT_IPA" == "$INPUT_IPA" ]]; then
    echo "Ошибка: путь выходного .ipa совпадает с входным (скрипт не перезаписывает исходник поверх себя)." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Проверяем, что входной файл — настоящий .ipa (zip с Payload/*.app), а не zip с исходниками
# ---------------------------------------------------------------------------
python3 - "$INPUT_IPA" <<'PYEOF'
import plistlib
import sys
import zipfile

ipa = sys.argv[1]
try:
    with zipfile.ZipFile(ipa) as zf:
        names = zf.namelist()
except zipfile.BadZipFile:
    sys.exit(f"Ошибка: файл {ipa} не является ZIP/IPA архивом.")

# Строгий разбор: ровно Payload/<Name>.app/
top_apps = sorted({parts[1] for n in names if (parts := n.split("/")) and len(parts) >= 3 and parts[0] == "Payload" and parts[1].endswith(".app")})
if not top_apps:
    sys.exit(
        f"Ошибка: в {ipa} нет каталога Payload/<Приложение>.app.\n"
        "Похоже, это zip с исходным кодом, а не настоящий скомпилированный .ipa!"
    )
top = top_apps[0]
exe_rel = f"Payload/{top}/Info.plist"
if exe_rel not in names:
    sys.exit(f"Ошибка: в IPA отсутствует {exe_rel}")
with zipfile.ZipFile(ipa) as zf:
    info = plistlib.loads(zf.read(exe_rel))
    exe_name = info.get("CFBundleExecutable")
    if not exe_name:
        sys.exit("Ошибка: в Info.plist IPA нет CFBundleExecutable")
    bin_data = zf.read(f"Payload/{top}/{exe_name}")
    if bin_data[:4] not in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
        sys.exit(f"Ошибка: {exe_name} внутри IPA не является Mach-O (не iOS бинарь)")
print(f"[OK] Входной IPA настоящий: Payload/{top}, бинарь Mach-O ({len(bin_data)} байт), bundle={info.get('CFBundleIdentifier')}")
PYEOF

# ---------------------------------------------------------------------------
# Находим plumesign
# ---------------------------------------------------------------------------
ARCH="$(uname -m)"
PLUMESIGN_BIN=""

if [[ -n "$PLUMESIGN_OVERRIDE" ]]; then
    PLUMESIGN_BIN="$PLUMESIGN_OVERRIDE"
elif command -v plumesign >/dev/null 2>&1; then
    PLUMESIGN_BIN="$(command -v plumesign)"
elif [[ -x "$HOME/Legacy-iOS-Kit/saved/plumesign-linux-$ARCH" ]]; then
    PLUMESIGN_BIN="$HOME/Legacy-iOS-Kit/saved/plumesign-linux-$ARCH"
elif [[ -x "$HOME/.local/bin/plumesign" ]]; then
    PLUMESIGN_BIN="$HOME/.local/bin/plumesign"
fi

if [[ -z "$PLUMESIGN_BIN" || ! -f "$PLUMESIGN_BIN" ]]; then
    if [[ "$DOWNLOAD_PLUMESIGN" -eq 1 ]]; then
        PLUMESIGN_BIN="$HOME/.local/bin/plumesign"
        mkdir -p "$HOME/.local/bin"
        URL="https://github.com/claration/impactor/releases/latest/download/plumesign-linux-$ARCH"
        echo "Скачиваю plumesign из $URL ..."
        curl -fL --retry 3 -o "$PLUMESIGN_BIN" "$URL"
        chmod 755 "$PLUMESIGN_BIN"
    else
        echo "Ошибка: plumesign не найден." >&2
        echo "Установите PlumeImpactor/plumesign или запустите этот скрипт с флагом --download-plumesign," >&2
        echo "либо скачайте вручную:" >&2
        echo "  mkdir -p ~/.local/bin && curl -fL -o ~/.local/bin/plumesign https://github.com/claration/impactor/releases/latest/download/plumesign-linux-$ARCH && chmod +x ~/.local/bin/plumesign" >&2
        exit 1
    fi
fi

chmod u+x "$PLUMESIGN_BIN" 2>/dev/null || true
echo "=== plumesign: $PLUMESIGN_BIN ==="
env XDG_CONFIG_HOME="$XDG_CONFIG_HOME" "$PLUMESIGN_BIN" --version 2>&1 || true

# Проверяем наличие авторизованного Apple ID
ACCOUNTS_OUT="$(env XDG_CONFIG_HOME="$XDG_CONFIG_HOME" RUST_LOG=warn,plumesign=info "$PLUMESIGN_BIN" account list 2>&1 || true)"
echo "$ACCOUNTS_OUT"
if echo "$ACCOUNTS_OUT" | grep -q "No accounts found"; then
    cat >&2 <<EOF
Ошибка: plumesign не нашёл сохранённых аккаунтов Apple ID.
Искали в: $XDG_CONFIG_HOME/PlumeImpactor/accounts.json

Добавьте аккаунт один раз в интерактивном терминале:
  XDG_CONFIG_HOME="$HOME/.config" "$PLUMESIGN_BIN" account login

plumesign сам спросит email, пароль Apple ID и 6-значный код 2FA с вашего доверенного
устройства. После успешного входа повторите запуск этого скрипта.
EOF
    exit 1
fi

# ---------------------------------------------------------------------------
# Находим idevicepair / ideviceinfo / ideviceinstaller
# ---------------------------------------------------------------------------
LIBIMOBILE_DIR=""
LD_LIBRARY_PATH_SAVED="${LD_LIBRARY_PATH:-}"
setup_libimobile() {
    # Пробуем системные утилиты (если уже установлены и запускаются)
    if command -v ideviceinfo >/dev/null 2>&1 && ideviceinfo --version >/dev/null 2>&1; then
        IDEVICEPAIR="$(command -v idevicepair || true)"
        IDEVICEINFO="$(command -v ideviceinfo)"
        IDEVICEINSTALLER="$(command -v ideviceinstaller || true)"
        LIBIMOBILE_DIR="system"
        return 0
    fi

    # Legacy-iOS-Kit на этом компьютере
    local base="$HOME/Legacy-iOS-Kit/bin/linux/$ARCH"
    if [[ -x "$base/ideviceinfo" ]]; then
        export LD_LIBRARY_PATH="$base/lib${LD_LIBRARY_PATH_SAVED:+:$LD_LIBRARY_PATH_SAVED}"
        if "$base/ideviceinfo" --version >/dev/null 2>&1; then
            IDEVICEPAIR="$base/idevicepair"
            IDEVICEINFO="$base/ideviceinfo"
            IDEVICEINSTALLER="$base/ideviceinstaller"
            LIBIMOBILE_DIR="$base"
            return 0
        fi
    fi
    IDEVICEPAIR=""
    IDEVICEINFO=""
    IDEVICEINSTALLER=""
    return 1
}

HAVE_LIBIMOBILE=0
if setup_libimobile; then
    HAVE_LIBIMOBILE=1
    echo "=== libimobiledevice: $LIBIMOBILE_DIR ==="
fi

# ---------------------------------------------------------------------------
# Определяем UDID и проверяем версию iOS целевого устройства
# ---------------------------------------------------------------------------
if [[ -z "$UDID" && "$HAVE_LIBIMOBILE" -eq 1 && -n "$IDEVICEINFO" ]]; then
    if [[ -n "$IDEVICEPAIR" ]]; then
        echo "Проверяю сопряжение USB (если на iPhone появится «Доверять этому компьютеру» — нажмите «Доверять»)..."
        "$IDEVICEPAIR" pair 2>&1 || true
    fi
    UDID="$("$IDEVICEINFO" -s -k UniqueDeviceID 2>/dev/null || true)"
    if [[ -z "$UDID" ]]; then
        UDID="$("$IDEVICEINFO" -k UniqueDeviceID 2>/dev/null || true)"
    fi
fi

if [[ -z "$UDID" ]]; then
    if [[ "$NO_INSTALL" -eq 1 ]]; then
        echo "Внимание: UDID не задан и iPhone по USB не обнаружен. Подпись запустится без --udid."
        echo "Внимание: профиль провижининга должен содержать UDID целевого iPhone, иначе iOS откажется запускать приложение."
        echo "Рекомендуется подключить iPhone по USB или передать --udid <UDID>."
    else
        cat >&2 <<'EOF'
Ошибка: не удалось определить UDID iPhone по USB.
  1. Подключите iPhone к компьютеру кабелем, разблокируйте экран, нажмите «Доверять».
  2. Либо укажите UDID вручную параметром --udid XXXXXXXX-XXXXXXXXXXXX
     (посмотреть UDID можно в Finder/3uTools/Apple Configurator или на https://udid.tech с самого iPhone).
  3. Чтобы только подписать IPA без подключённого телефона: добавьте --no-install.
EOF
        exit 1
    fi
fi

if [[ "$HAVE_LIBIMOBILE" -eq 1 && -n "$IDEVICEINFO" ]]; then
    DEVICE_PRODUCT_TYPE="$("$IDEVICEINFO" -s -k ProductType 2>/dev/null || true)"
    DEVICE_IOS="$("$IDEVICEINFO" -s -k ProductVersion 2>/dev/null || true)"
    DEVICE_BUILD="$("$IDEVICEINFO" -s -k ProductBuildVersion 2>/dev/null || true)"
    DEVICE_NAME="$("$IDEVICEINFO" -s -k DeviceName 2>/dev/null || true)"
    if [[ -n "$DEVICE_IOS" ]]; then
        echo "=== Обнаружено устройство: $DEVICE_NAME ($DEVICE_PRODUCT_TYPE) ==="
        echo "    iOS $DEVICE_IOS ($DEVICE_BUILD), UDID: $UDID"
        case "$DEVICE_IOS" in
            27.0*|27.1*|27.2*) : ;;
            *) echo "    ПРЕДУПРЕЖДЕНИЕ: Terminus работает только на iOS 27.0–27.2.1! На iOS $DEVICE_IOS эксплойт в приложении будет заблокирован проверкой совместимости (сам интерфейс откроется)." ;;
        esac
        if [[ "$DEVICE_BUILD" == 24C5037* ]]; then
            echo "    ПРЕДУПРЕЖДЕНИЕ: сборка $DEVICE_BUILD — это iOS 27.3 beta 1+, где уязвимость уже исправлена Apple."
        fi
    fi
fi

# Регистрация устройства в Apple Developer (чтобы профиль содержал UDID iPhone)
if [[ -n "$UDID" && "$NO_REGISTER" -eq 0 ]]; then
    DEVICES_OUT="$(env XDG_CONFIG_HOME="$XDG_CONFIG_HOME" RUST_LOG=warn,plumesign=info "$PLUMESIGN_BIN" account devices 2>&1 || true)"
    if echo "$DEVICES_OUT" | grep -q "$UDID"; then
        echo "[OK] Устройство $UDID уже зарегистрировано в выбранном Apple ID."
    else
        echo "Регистрирую UDID $UDID в Apple Developer через plumesign..."
        if ! env XDG_CONFIG_HOME="$XDG_CONFIG_HOME" RUST_LOG=warn,plumesign=info "$PLUMESIGN_BIN" account register-device --udid "$UDID" --name "iPhone" 2>&1; then
            echo "Предупреждение: автоматическая регистрация устройства вернула ошибку (возможно, UDID уже добавлен). Продолжаю к подписи — plumesign проверит профиль."
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Подпись
# ---------------------------------------------------------------------------
mkdir -p "$(dirname "$OUTPUT_IPA")"
SIGN_ARGS=(-p "$INPUT_IPA" --apple-id -o "$OUTPUT_IPA")
if [[ -n "$UDID" ]]; then
    SIGN_ARGS+=(--udid "$UDID")
fi

echo "=== Подписываю IPA через Apple ID (plumesign sign) ==="
echo "Исходник: $INPUT_IPA"
echo "Результат: $OUTPUT_IPA"
env XDG_CONFIG_HOME="$XDG_CONFIG_HOME" RUST_LOG=warn,plumesign=info "$PLUMESIGN_BIN" sign "${SIGN_ARGS[@]}"

# ---------------------------------------------------------------------------
# Независимая проверка результата подписи: профиль + LC_CODE_SIGNATURE + CodeResources
# ---------------------------------------------------------------------------
python3 - "$OUTPUT_IPA" "${UDID:-}" <<'PYEOF'
import datetime
import plistlib
import struct
import sys
import zipfile

ipa_path = sys.argv[1]
expected_udid = sys.argv[2]

with zipfile.ZipFile(ipa_path) as zf:
    assert zf.testzip() is None, "Подписанный IPA повреждён как zip"
    names = zf.namelist()
    top_apps = sorted({p[1] for n in names if (p := n.split("/")) and len(p) >= 3 and p[0] == "Payload" and p[1].endswith(".app")})
    assert top_apps, "В подписанном IPA нет Payload/*.app"
    top = top_apps[0]
    base = f"Payload/{top}"

    prov_name = f"{base}/embedded.mobileprovision"
    assert prov_name in names, "Подписанный IPA не содержит embedded.mobileprovision!"
    prov_raw = zf.read(prov_name)
    start = prov_raw.find(b"<?xml")
    if start == -1:
        start = prov_raw.find(b"<plist")
    end = prov_raw.find(b"</plist>")
    assert start != -1 and end != -1 and end > start, "Не удалось найти plist внутри mobileprovision"
    prov = plistlib.loads(prov_raw[start:end + len(b"</plist>")])

    exp = prov.get("ExpirationDate")
    now = datetime.datetime.now(datetime.timezone.utc)
    if exp is not None and exp.tzinfo is None:
        exp_cmp = exp.replace(tzinfo=datetime.timezone.utc)
    else:
        exp_cmp = exp
    if exp_cmp is not None:
        assert exp_cmp > now, f"Срок действия профиля уже истёк: {exp}"

    teams = prov.get("TeamIdentifier") or ["?"]
    devices = prov.get("ProvisionedDevices")
    if devices is not None and expected_udid and expected_udid not in devices:
        sys.exit(f"ОШИБКА: профиль подписи НЕ содержит UDID устройства {expected_udid}!\n"
                 f"Устройств в профиле: {len(devices)}. Зарегистрируйте устройство или снимите --no-register.")

    cres = f"{base}/_CodeSignature/CodeResources"
    assert cres in names, "Отсутствует _CodeSignature/CodeResources — подпись не применена"

    info = plistlib.loads(zf.read(f"{base}/Info.plist"))
    exe = info["CFBundleExecutable"]
    macho = zf.read(f"{base}/{exe}")

    magic, cputype, _cpusub, _ftype, ncmds, sizeofcmds = struct.unpack_from("<IIIIII", macho, 0)
    assert magic == 0xFEEDFACF, f"Ожидался 64-битный Mach-O, magic={hex(magic)}"
    off = 32
    sig_cmd = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", macho, off)
        if cmd == 0x1D:  # LC_CODE_SIGNATURE
            dataoff, datasize = struct.unpack_from("<II", macho, off + 8)
            sig_cmd = (dataoff, datasize)
        assert cmdsize >= 8
        off += cmdsize
    assert sig_cmd is not None, "В Mach-O не добавлен LC_CODE_SIGNATURE после подписи!"
    dataoff, datasize = sig_cmd
    assert dataoff + datasize <= len(macho), "LC_CODE_SIGNATURE выходит за пределы бинаря"
    blob_magic = struct.unpack(">I", macho[dataoff:dataoff + 4])[0]
    assert blob_magic == 0xFADE0CC0, f"Неверный magic подписи CS_SuperBlob: {hex(blob_magic)}"

print(f"[OK] Подпись проверена независимо (LC_CODE_SIGNATURE + CS_SuperBlob + CodeResources + mobileprovision).")
print(f"     Bundle ID:    {info.get('CFBundleIdentifier')}")
print(f"     Команда/Team: {', '.join(str(t) for t in teams)}")
print(f"     Профиль:      {prov.get('Name')}")
print(f"     Истекает:     {exp} ({'7-дневная' if prov.get('TimeToLive') == 7 or (prov.get('TimeToLive') or 999) <= 7 else 'расширенная'} TTL={prov.get('TimeToLive')})")
if devices is not None:
    print(f"     Устройств в профиле: {len(devices)} (UDID цели учтён)")
PYEOF

SHA="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$OUTPUT_IPA")"
SIZE="$(python3 -c 'import os,sys; print(os.path.getsize(sys.argv[1]))' "$OUTPUT_IPA")"
echo "=== Подписанный IPA готов: $OUTPUT_IPA ==="
echo "    Размер: $SIZE байт, SHA-256: $SHA"

if [[ "$NO_INSTALL" -eq 1 ]]; then
    cat <<EOF

Режим --no-install: установка на устройство пропущена.
Подписанный файл лежит здесь: $OUTPUT_IPA
Вы можете установить его через 3uTools / PlumeImpactor GUI / Sideloadly или позже запустить:
  $0 -i "$INPUT_IPA" -o "$OUTPUT_IPA"
EOF
    exit 0
fi

if [[ "$HAVE_LIBIMOBILE" -ne 1 || -z "$IDEVICEINSTALLER" ]]; then
    echo "Ошибка: ideviceinstaller не найден — подписанный IPA сохранён, но установить автоматически не удалось." >&2
    echo "Установите файл $OUTPUT_IPA вручную через 3uTools или PlumeImpactor." >&2
    exit 1
fi

echo "=== Устанавливаю IPA на iPhone через ideviceinstaller ==="
echo "Внимание: на самом iPhone должна быть включена передача данных / Wi-Fi для проверки подписи Apple."
"$IDEVICEINSTALLER" install "$OUTPUT_IPA"

cat <<EOF

================================================================
УСТАНОВКА ЗАВЕРШЕНА. Что сделать на iPhone:
  1. Если значок приложения «серый» или при первом запуске пишет «Не удаётся
     проверить целостность» — подключите iPhone к интернету и откройте:
     Настройки → Основные → VPN и управление устройством → ваш Apple ID → Доверять.
  2. Приложение «RecPlay Jailbreak» НЕ запускает эксплойт при открытии.
  3. Для теста Terminus на поддерживаемой iOS 27.0–27.2.1:
     • Подключите iPhone к Wi‑Fi (при холодном старте Terminus качает kernelcache).
     • Нажмите «Start Terminus (Kernel R/W)» и ждите до нескольких минут —
       НЕ сворачивайте приложение (при сворачивании AppDelegate сам вызывает krw_deinit
       для безопасности очереди сокета ядра).
     • После зелёного статуса нажмите «Проверить чтение Mach-O ядра» — в логе и окне
       появятся kernelBase и первые байты (cf fa ed fe).
     • Перед выходом из приложения ОБЯЗАТЕЛЬНО нажмите «Stop и восстановить ядро».
  4. Помните про срок действия подписи (при бесплатном Apple ID — 7 дней).

  Эта сборка даёт kernel R/W (как Terminus upstream). Rootless /var/jb bootstrap
  и инъекция твиков в неё НЕ включены — кнопки честно сообщают об этом.
================================================================
EOF
