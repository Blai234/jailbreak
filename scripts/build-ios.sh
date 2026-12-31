#!/usr/bin/env bash
# Реальная сборка RecPlayJailbreak.ipa через Xcode 27 (только macOS).
#
# Использование:
#   ./scripts/build-ios.sh                                  # unsigned IPA для последующей подписи
#   ./scripts/build-ios.sh -o build/RecPlayJailbreak-unsigned.ipa
#   ./scripts/build-ios.sh --team ABCDE12345                 # подписанная сборка под Apple Developer Team
#   ./scripts/build-ios.sh --configuration Debug
#
# На Linux скрипт НЕ пытается «собрать IPA через zip» и НЕ запускает apt/sudo:
# он объясняет, почему нативный iOS .ipa на Linux не компилируется, и указывает
# рабочий путь через GitHub Actions (macOS) + локальную подпись plumesign.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCHEME="RecPlayJailbreak"
CONFIGURATION="Release"
TEAM_ID=""
UDID=""
BUNDLE_ID=""
OUTPUT_PATH=""
RUN_VERIFY=1

print_usage() {
    cat <<'EOF'
Использование: scripts/build-ios.sh [опции]

Опции:
  -o, --output PATH           Путь результата .ipa
                              (по умолчанию build/RecPlayJailbreak-unsigned.ipa
                               или build/RecPlayJailbreak-signed.ipa при --team)
  --team TEAM_ID              Выполнить подписанную сборку с DEVELOPMENT_TEAM,
                              -allowProvisioningUpdates и
                              -allowProvisioningDeviceRegistration
                              (по умолчанию сборка unsigned)
  --udid UDID                 При сборке с --team собирать под конкретный iPhone
                              (-destination id=UDID) и проверять, что его UDID
                              вошёл в embedded.mobileprovision
  --bundle-id BUNDLE_ID       Переопределить PRODUCT_BUNDLE_IDENTIFIER (если
                              com.recplay.jailbreak занят другим Apple ID)
  --configuration CONFIG      Release (по умолчанию) или Debug
  --skip-verify               Пропустить предварительный python3 scripts/verify_project.py
  -h, --help                  Показать эту справку

Требования: macOS, Xcode 27+ с iOS 27 SDK (sdk iphoneos).
Результат: настоящий .ipa с каталогом Payload/RecPlayJailbreak.app внутри.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -o|--output)
            [[ $# -ge 2 ]] || { echo "Ошибка: для $1 нужен путь" >&2; exit 2; }
            OUTPUT_PATH="$2"
            shift 2
            ;;
        --team)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --team нужен Team ID (10 символов)" >&2; exit 2; }
            TEAM_ID="$2"
            shift 2
            ;;
        --udid)
            [[ $# -ge 2 ]] || { echo "Ошибка: для $1 нужен UDID устройства" >&2; exit 2; }
            UDID="$2"
            shift 2
            ;;
        --bundle-id)
            [[ $# -ge 2 ]] || { echo "Ошибка: для $1 нужен Bundle ID" >&2; exit 2; }
            BUNDLE_ID="$2"
            shift 2
            ;;
        --configuration)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --configuration нужно имя" >&2; exit 2; }
            CONFIGURATION="$2"
            shift 2
            ;;
        --skip-verify)
            RUN_VERIFY=0
            shift
            ;;
        -h|--help)
            print_usage
            exit 0
            ;;
        *)
            echo "Ошибка: неизвестный аргумент '$1'" >&2
            print_usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$OUTPUT_PATH" ]]; then
    if [[ -n "$TEAM_ID" ]]; then
        OUTPUT_PATH="$ROOT_DIR/build/RecPlayJailbreak-signed.ipa"
    else
        OUTPUT_PATH="$ROOT_DIR/build/RecPlayJailbreak-unsigned.ipa"
    fi
fi

# ---------------------------------------------------------------------------
# Строгая проверка платформы: никакой имитации .ipa на Linux.
# ---------------------------------------------------------------------------
if [[ "$(uname -s)" != "Darwin" ]]; then
    cat >&2 <<EOF
================================================================
ОШИБКА: сборка iOS .ipa невозможна на этой ОС ($(uname -s)).
================================================================
RecPlayJailbreak — это нативное UIKit-приложение (Swift + Objective-C)
с приватным ANE/IOKit стеком Terminus под arm64e и iPhoneOS SDK.

Чтобы скомпилировать его, нужны macOS и Xcode 27 с iOS 27 SDK.
На Linux нет ни iPhoneOS SDK, ни UIKit.framework, ни Apple Swift/clang
под Darwin — ни один честный способ не выдаст здесь рабочий .ipa.

НЕ запускайте старый RecPlayJailbreak-Final/build-linux.sh с рабочего стола:
он делает sudo apt-get, ставит Linux Swift и собирает обычный консольный
бинарь Linux (через Package.swift), а не iOS-приложение .ipa.

Рабочий путь с вашего Linux без Mac:
  1. Отправьте этот проект в GitHub-репозиторий и запустите workflow
     «Build iOS IPA» (.github/workflows/build-ipa.yml) на раннере xcode-27.
  2. Скачайте RecPlayJailbreak-unsigned.ipa на рабочий стол скриптом:
       ./scripts/fetch-ci-ipa.sh --repo ВАШ_ЛОГИН/ВАШ_РЕПО
  3. Подпишите его своим Apple ID и установите на iPhone по USB:
       ./scripts/sign-and-install.sh

Полная инструкция лежит в README.md и в README_КАК_ПОЛУЧИТЬ_IPA.txt на рабочем столе.
================================================================
EOF
    exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "Ошибка: xcodebuild не найден. Установите Xcode 27 из App Store / developer.apple.com и выполните:" >&2
    echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
    echo "  sudo xcodebuild -license accept" >&2
    exit 1
fi

XCODE_VERSION="$(xcodebuild -version | awk '/^Xcode / {print $2; exit}')"
XCODE_MAJOR="${XCODE_VERSION%%.*}"
if [[ -z "$XCODE_MAJOR" ]] || [[ ! "$XCODE_MAJOR" =~ ^[0-9]+$ ]] || (( XCODE_MAJOR < 27 )); then
    echo "Ошибка: обнаружен Xcode '${XCODE_VERSION:-unknown}', требуется Xcode 27 или новее." >&2
    echo "Переключите активный Xcode: sudo xcode-select -s /Applications/Xcode_27.app/Contents/Developer" >&2
    exit 1
fi

echo "=== Окружение сборки ==="
xcodebuild -version
SDK_INFO="$(xcodebuild -sdk iphoneos -version 2>&1 || true)"
printf '%s\n' "$SDK_INFO"
# В разных версиях Xcode -sdk iphoneos -version выводит либо "iPhoneOS27.x.sdk", либо "ProductVersion: 27.x"
SDK_BUILD="$(printf '%s\n' "$SDK_INFO" | sed -n 's/^iPhoneOS\([0-9][0-9.]*\)\.sdk.*/\1/p' | head -1)"
if [[ -z "$SDK_BUILD" ]]; then
    SDK_BUILD="$(printf '%s\n' "$SDK_INFO" | awk '/^ProductVersion:/ {print $2; exit}')"
fi
SDK_MAJOR="${SDK_BUILD%%.*}"
if [[ -z "$SDK_MAJOR" ]] || [[ ! "$SDK_MAJOR" =~ ^[0-9]+$ ]] || (( SDK_MAJOR < 27 )); then
    echo "Ошибка: iPhoneOS SDK версии '$SDK_BUILD' слишком старый (нужен iOS 27.0+ SDK под deployment target 27.0)." >&2
    exit 1
fi

if [[ "$RUN_VERIFY" -eq 1 ]]; then
    echo "=== Статическая проверка проекта и целостности Terminus ==="
    if command -v python3 >/dev/null 2>&1; then
        python3 "$ROOT_DIR/scripts/verify_project.py"
    else
        /usr/bin/python3 "$ROOT_DIR/scripts/verify_project.py"
    fi
fi

case "$CONFIGURATION" in
    Debug|Release) ;;
    *) echo "Ошибка: --configuration должна быть Debug или Release, получено '$CONFIGURATION'" >&2; exit 2 ;;
esac

DERIVED_DATA="$ROOT_DIR/build/DerivedData"
STAGE_DIR="$ROOT_DIR/build/ipa-staging"
RESULT_BUNDLE="$ROOT_DIR/build/Build.xcresult"

rm -rf "$STAGE_DIR" "$RESULT_BUNDLE"
mkdir -p "$DERIVED_DATA" "$(dirname "$OUTPUT_PATH")"

DESTINATION="generic/platform=iOS"
if [[ -n "$TEAM_ID" && -n "$UDID" ]]; then
    DESTINATION="id=$UDID"
fi

echo "=== Сборка $SCHEME ($CONFIGURATION, iphoneos, arm64e) ==="
XCB_ARGS=(
    -project "$ROOT_DIR/RecPlayJailbreak.xcodeproj"
    -scheme "$SCHEME"
    -configuration "$CONFIGURATION"
    -sdk iphoneos
    -destination "$DESTINATION"
    -derivedDataPath "$DERIVED_DATA"
    -resultBundlePath "$RESULT_BUNDLE"
    clean build
)

EXTRA_SETTINGS=()
if [[ -n "$BUNDLE_ID" ]]; then
    EXTRA_SETTINGS+=(PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID")
    echo "Bundle ID переопределён: $BUNDLE_ID"
fi

if [[ -n "$TEAM_ID" ]]; then
    echo "Режим: подписанная сборка DEVELOPMENT_TEAM=$TEAM_ID (destination=$DESTINATION)"
    xcodebuild "${XCB_ARGS[@]}" \
        -allowProvisioningUpdates \
        -allowProvisioningDeviceRegistration \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        CODE_SIGN_STYLE=Automatic \
        CODE_SIGNING_ALLOWED=YES \
        "${EXTRA_SETTINGS[@]+"${EXTRA_SETTINGS[@]}"}"
else
    echo "Режим: unsigned сборка (CODE_SIGNING_ALLOWED=NO) — IPA потребуется подписать перед установкой"
    xcodebuild "${XCB_ARGS[@]}" \
        CODE_SIGNING_ALLOWED=NO \
        "${EXTRA_SETTINGS[@]+"${EXTRA_SETTINGS[@]}"}"
fi

APP_PATH="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/${SCHEME}.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "Ошибка: после xcodebuild не найден бандл приложения: $APP_PATH" >&2
    exit 1
fi

if [[ -n "$TEAM_ID" ]]; then
    echo "=== Проверка подписи и provisioning-профиля (embedded.mobileprovision) ==="
    if [[ ! -f "$APP_PATH/embedded.mobileprovision" ]]; then
        echo "Ошибка: в собранном .app нет embedded.mobileprovision — подпись не встроена." >&2
        exit 1
    fi
    PROFILE_PLIST="$DERIVED_DATA/embedded-profile.plist"
    security cms -D -i "$APP_PATH/embedded.mobileprovision" -o "$PROFILE_PLIST"
    python3 - "$TEAM_ID" "$UDID" "$PROFILE_PLIST" <<'PYEOF'
import datetime
import plistlib
import sys
from pathlib import Path

raw = Path(sys.argv[3]).read_bytes()
prof = plistlib.loads(raw)

team_arg, udid_arg = sys.argv[1], sys.argv[2]
teams = prof.get("TeamIdentifier") or []
name = prof.get("Name", "?")
exp = prof.get("ExpirationDate")
if exp is not None and exp.tzinfo is None:
    now = datetime.datetime.utcnow()
else:
    now = datetime.datetime.now(datetime.timezone.utc)
if exp is not None and exp <= now:
    raise SystemExit(f"Ошибка: срок действия provisioning-профиля '{name}' уже истёк ({exp}).")
if team_arg not in teams:
    raise SystemExit(f"Ошибка: профиль '{name}' выдан команде {teams}, а требуется {team_arg}.")

ent = prof.get("Entitlements", {})
gta = ent.get("get-task-allow")
print(f"[OK] Профиль: {name}, Team={teams}, срок до {exp}, get-task-allow={gta}")

if udid_arg:
    devices = prof.get("ProvisionedDevices") or []
    if udid_arg not in devices:
        raise SystemExit(
            f"Ошибка: UDID устройства {udid_arg} НЕ входит в ProvisionedDevices профиля '{name}' "
            f"(в профиле устройств: {len(devices)}). "
            "Подключите iPhone по USB, разблокируйте его, нажмите «Доверять» и повторите сборку "
            "или откройте проект в Xcode и выполните Product -> Run на этом устройстве."
        )
    print(f"[OK] UDID устройства {udid_arg} включён в профиль ({len(devices)} устройств).")
else:
    print("  (UDID не задан — проверка включения конкретного устройства пропущена)")
PYEOF

    if command -v codesign >/dev/null 2>&1; then
        if codesign --verify --strict --deep "$APP_PATH" 2>/dev/null; then
            echo "[OK] codesign --verify пройден"
        else
            echo "ПРЕДУПРЕЖДЕНИЕ: codesign --verify сообщил о замечаниях к подписи $APP_PATH" >&2
            codesign -dvvv "$APP_PATH" 2>&1 | sed 's/^/  /' || true
        fi
    fi
fi

echo "=== Проверка содержимого RecPlayJailbreak.app перед упаковкой ==="
python3 - "$APP_PATH" "$ROOT_DIR/Terminus-Source/Terminus-main" <<'PYEOF'
import hashlib
import json
import plistlib
import struct
import sys
from pathlib import Path

app = Path(sys.argv[1])
terminus = Path(sys.argv[2])

binary = app / "RecPlayJailbreak"
assert binary.is_file() and binary.stat().st_size > 0, f"Нет исполняемого файла {binary}"
data = binary.read_bytes()[:32]
magic = struct.unpack("<I", data[:4])[0]
assert magic in (0xFEEDFACF, 0xFEEDFACE) or data[:4] in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"), \
    f"Файл {binary} не является Mach-O (magic={data[:4].hex()})"
if magic == 0xFEEDFACF:
    cputype = struct.unpack("<I", data[4:8])[0]
    cpusubtype = struct.unpack("<I", data[8:12])[0]
    assert cputype == 0x0100000C, f"Ожидался CPU_TYPE_ARM64 (0x0100000c), получено {hex(cputype)}"
    assert (cpusubtype & 0x00FFFFFF) == 2, (
        f"Ожидался CPU_SUBTYPE_ARM64E (2), получено cpusubtype=0x{cpusubtype:x}"
    )
print(f"[OK] Mach-O бинарь приложения: {binary.stat().st_size} байт, magic OK, cputype=arm64, cpusubtype=arm64e")

with (app / "Info.plist").open("rb") as f:
    info = plistlib.load(f)
assert info.get("CFBundleExecutable") == "RecPlayJailbreak", f"CFBundleExecutable: {info.get('CFBundleExecutable')}"
bid = info.get("CFBundleIdentifier", "")
assert bid and "$(" not in bid, f"CFBundleIdentifier не раскрыт: {bid}"
print(f"[OK] Info.plist: bundle id = {bid}, версия = {info.get('CFBundleShortVersionString')}")

assert (app / "Assets.car").is_file(), "В бандле отсутствует скомпилированный Assets.car (иконка/ассеты)"

# Все 12 .hwx должны лежать плоско в корне .app и совпадать по SHA-256 с upstream.
# Читаем словарь TEMPLATES через AST (без exec — в audit_static.py используется __file__ и компиляция).
import ast
audit_path = terminus / "tests/audit_static.py"
tree = ast.parse(audit_path.read_text(encoding="utf-8"), filename=str(audit_path))
templates = None
for node in tree.body:
    if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "TEMPLATES" for t in node.targets):
        templates = ast.literal_eval(node.value)
        break
assert isinstance(templates, dict), "Не удалось прочитать словарь TEMPLATES из audit_static.py"
assert len(templates) == 12
for name, digest in templates.items():
    p = app / name
    assert p.is_file(), f"В бандле отсутствует ресурс {name} (ожидался плоско в корне .app)"
    actual = hashlib.sha256(p.read_bytes()).hexdigest()
    assert actual == digest, f"SHA-256 ресурса {name} в .app не совпал с upstream"
print(f"[OK] Все {len(templates)} .hwx присутствуют в корне .app и совпадают по SHA-256")

jsons = sorted(p.name for p in (terminus / "device_profiles").glob("*.json"))
assert len(jsons) == 8
for name in jsons:
    p = app / name
    assert p.is_file(), f"В бандле отсутствует {name}"
    json.loads(p.read_text(encoding="utf-8"))
print(f"[OK] Все {len(jsons)} device_profiles/*.json присутствуют и валидны")
PYEOF

echo "=== Упаковка Payload/ -> $OUTPUT_PATH ==="
mkdir -p "$STAGE_DIR/Payload"
ditto "$APP_PATH" "$STAGE_DIR/Payload/RecPlayJailbreak.app"

TMP_IPA="$STAGE_DIR/RecPlayJailbreak.tmp.ipa"
rm -f "$TMP_IPA"
if command -v ditto >/dev/null 2>&1; then
    # --keepParent сохраняет имя каталога "Payload" в корне архива (обязательный формат .ipa)
    ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR/Payload" "$TMP_IPA"
else
    (cd "$STAGE_DIR" && zip -qry "$TMP_IPA" Payload)
fi

# Финальная проверка структуры .ipa: корень Payload/RecPlayJailbreak.app/...
python3 - "$TMP_IPA" <<'PYEOF'
import sys
import zipfile

ipa = sys.argv[1]
with zipfile.ZipFile(ipa, "r") as zf:
    bad = zf.testzip()
    assert bad is None, f"Повреждён архив внутри IPA: {bad}"
    names = zf.namelist()
    files = [n for n in names if not n.endswith("/")]
    assert files, "IPA пуст!"
    outside = [n for n in files if not n.startswith("Payload/RecPlayJailbreak.app/")]
    # Разрешаем только служебные __MACOSX (их не должно быть при --sequesterRsrc, но проверим)
    outside = [n for n in outside if not n.startswith("__MACOSX/")]
    assert not outside, f"Файлы вне Payload/RecPlayJailbreak.app: {outside[:5]}"
    assert "Payload/RecPlayJailbreak.app/RecPlayJailbreak" in names, "В IPA нет главного бинаря"
    assert "Payload/RecPlayJailbreak.app/Info.plist" in names, "В IPA нет Info.plist"
    hwx = [n for n in names if n.startswith("Payload/RecPlayJailbreak.app/") and n.endswith(".hwx")]
    assert len(hwx) == 12, f"В IPA найдено {len(hwx)} .hwx вместо 12"
print(f"[OK] Структура .ipa корректна ({len(files)} файлов, Payload/RecPlayJailbreak.app, 12 HWX)")
PYEOF

mv -f "$TMP_IPA" "$OUTPUT_PATH"
rm -rf "$STAGE_DIR"

IPA_SHA="$(shasum -a 256 "$OUTPUT_PATH" | awk '{print $1}')"
IPA_SIZE="$(stat -f%z "$OUTPUT_PATH")"

echo "================================================================"
echo "ГОТОВО: настоящий .ipa собран через Xcode!"
echo "  Путь:    $OUTPUT_PATH"
echo "  Размер:  $IPA_SIZE байт"
echo "  SHA-256: $IPA_SHA"
if [[ -z "$TEAM_ID" ]]; then
    echo ""
    echo "Это НЕПОДПИСАННАЯ сборка (arm64e, без подписи Apple). Перед установкой подпишите её:"
    echo "  • На Linux (Apple ID + plumesign): ./scripts/sign-and-install.sh -i '$OUTPUT_PATH'"
    echo "  • Через Xcode на Mac: откройте проект, выберите свою Team и Product → Archive/Run на устройстве"
    echo "  • Через Sideloadly / PlumeImpactor GUI / 3uTools с вашим Apple ID."
else
    echo ""
    echo "Подписанная сборка готова (arm64e). Установка по USB на iPhone:"
    echo "  • Через Xcode (без сторонних программ, $APP_PATH):"
    echo "      xcrun devicectl device install app --device ${UDID:-UDID_ВАШЕГО_IPHONE} '$APP_PATH'"
    echo "    либо в Xcode: Window -> Devices and Simulators -> выберите iPhone -> Installed Apps -> '+' и"
    echo "      укажите $APP_PATH (или просто нажмите Product -> Run в Xcode)."
    echo "  • Сторонними утилитами (ideviceinstaller / 3uTools / Sideloadly): '$OUTPUT_PATH'"
    echo "После установки на iPhone: Настройки -> Основные -> VPN и управление устройством -> доверять разработчику."
fi
echo "================================================================"
