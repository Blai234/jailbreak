#!/usr/bin/env bash
# Скачивание собранного в GitHub Actions неподписанного IPA на компьютер.
#
# Источник: workflow .github/workflows/build-ipa.yml -> artifact "RecPlayJailbreak-unsigned"
#           (внутри zip лежит настоящий RecPlayJailbreak-unsigned.ipa).
#
# Авторизация (для скачивания Actions-артефактов через GitHub API токен обязателен):
#   • --token TOKEN / переменная GITHUB_TOKEN / переменная GH_TOKEN, ИЛИ
#   • установленный и авторизованный `gh` (берётся из `gh auth token`).
# Без токена скрипт бесплатно через публичный API найдёт последний успешный run
# и покажет прямую ссылку на страницу запуска (её можно открыть в браузере, войти
# в бесплатный аккаунт GitHub и кликнуть артефакт RecPlayJailbreak-unsigned).
#
# Примеры:
#   ./scripts/fetch-ci-ipa.sh --repo ivan/RecPlayJailbreak
#   GITHUB_TOKEN=ghp_xxx ./scripts/fetch-ci-ipa.sh --repo ivan/RecPlayJailbreak
#   ./scripts/fetch-ci-ipa.sh --repo ivan/RecPlayJailbreak --sign --no-install

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

REPO=""
RUN_ID=""
WORKFLOW="build-ipa.yml"
ARTIFACT_NAME="RecPlayJailbreak-unsigned"
TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
OUTPUT_DIR=""
DO_SIGN=0
NO_INSTALL=0
TOKEN_ARG=""

print_usage() {
    cat <<'EOF'
Использование: scripts/fetch-ci-ipa.sh [опции]

Опции:
  -r, --repo OWNER/REPO     GitHub репозиторий, где запускался Actions workflow.
                            Если не задан — пробует взять git remote origin из проекта.
      --run-id ID           Взять конкретный запуск (по умолчанию последний успешный)
      --workflow FILE       Имя файла workflow (по умолчанию build-ipa.yml)
      --artifact-name NAME  Имя артефакта (по умолчанию RecPlayJailbreak-unsigned)
      --token TOKEN         Personal Access Token GitHub (или env GITHUB_TOKEN / GH_TOKEN)
  -o, --output-dir DIR      Папка для готового .ipa (по умолчанию Рабочий стол)
      --sign                Сразу запустить подпись скачанного IPA через sign-and-install.sh
      --no-install          Вместе с --sign: только подписать, не ставить на iPhone по USB
  -h, --help                Показать эту справку

Как получить токен для автоматического скачивания:
  GitHub → правый верхний аватар → Settings → Developer settings →
  Personal access tokens → Tokens (classic) → Generate new token → отметить scope "repo"
  (для приватного репозитория) или fine-grained token с правом Actions: Read-only.
  Затем: export GITHUB_TOKEN=ghp_...
  Токен никуда не отправляется, кроме https://api.github.com (для скачивания архива
  используется обычный редирект GitHub на подписанную временную ссылку хранилища).
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -r|--repo)
            [[ $# -ge 2 ]] || { echo "Ошибка: для $1 нужно значение OWNER/REPO" >&2; exit 2; }
            REPO="$2"
            shift 2
            ;;
        --run-id)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --run-id нужно ID" >&2; exit 2; }
            RUN_ID="$2"
            shift 2
            ;;
        --workflow)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --workflow нужно имя файла" >&2; exit 2; }
            WORKFLOW="$2"
            shift 2
            ;;
        --artifact-name)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --artifact-name нужно имя" >&2; exit 2; }
            ARTIFACT_NAME="$2"
            shift 2
            ;;
        --token)
            [[ $# -ge 2 ]] || { echo "Ошибка: для --token нужно значение" >&2; exit 2; }
            TOKEN_ARG="$2"
            shift 2
            ;;
        -o|--output-dir)
            [[ $# -ge 2 ]] || { echo "Ошибка: для $1 нужен путь" >&2; exit 2; }
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --sign) DO_SIGN=1; shift ;;
        --no-install) NO_INSTALL=1; shift ;;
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

if [[ -n "$TOKEN_ARG" ]]; then
    TOKEN="$TOKEN_ARG"
fi

# Если токен не передан явно — попробуем gh (если установлен)
if [[ -z "$TOKEN" ]] && command -v gh >/dev/null 2>&1; then
    TOKEN="$(gh auth token 2>/dev/null || true)"
fi

# Автоопределение OWNER/REPO из git remote origin (если проект склонирован через git)
if [[ -z "$REPO" ]]; then
    GIT_CMD=""
    if command -v git >/dev/null 2>&1; then
        GIT_CMD="git"
    elif [[ -x /app/bin/git ]]; then
        GIT_CMD=/app/bin/git
    fi
    if [[ -n "$GIT_CMD" ]]; then
        REMOTE_URL="$("$GIT_CMD" -C "$PROJECT_ROOT" remote get-url origin 2>/dev/null || true)"
        if [[ -z "$REMOTE_URL" ]]; then
            REMOTE_URL="$("$GIT_CMD" remote get-url origin 2>/dev/null || true)"
        fi
        if [[ -n "$REMOTE_URL" ]]; then
            REPO="$(python3 -c 'import re,sys; m=re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?$", sys.argv[1]); print(m.group(1) if m else "")' "$REMOTE_URL")"
        fi
    fi
fi

if [[ -z "$REPO" ]]; then
    cat >&2 <<'EOF'
Ошибка: не указан GitHub репозиторий OWNER/REPO.
Проект ещё не отправлен в git (или у вас локальная папка без git remote).
Передайте репозиторий явно:
  ./fetch-ci-ipa.sh --repo ВАШ_ЛОГИН/ВАШ_РЕПОЗИТОРИЙ
EOF
    exit 2
fi

if [[ ! "$REPO" =~ ^[^/[:space:]]+/[^/[:space:]]+$ ]]; then
    echo "Ошибка: --repo должен иметь вид OWNER/REPO (получено: '$REPO')" >&2
    exit 2
fi

if [[ -z "$OUTPUT_DIR" ]]; then
    D=""
    if command -v xdg-user-dir >/dev/null 2>&1; then
        D="$(xdg-user-dir DESKTOP 2>/dev/null || true)"
    fi
    if [[ -z "$D" || ! -d "$D" ]]; then
        if [[ -d "$HOME/Рабочий стол" ]]; then D="$HOME/Рабочий стол"; else D="$HOME/Desktop"; fi
    fi
    OUTPUT_DIR="$D"
fi
mkdir -p "$OUTPUT_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

CURL_AUTH=()
if [[ -n "$TOKEN" ]]; then
    CURL_AUTH=(-H "Authorization: Bearer $TOKEN")
fi

api_get() {
    # $1 = URL, $2 = путь к файлу для тела ответа; в stdout печатается HTTP status
    curl -sS -L --max-time 90 \
        -H "Accept: application/vnd.github+json" \
        -H "X-GitHub-Api-Version: 2022-11-28" \
        -H "User-Agent: RecPlayJailbreak-fetch-ci-ipa" \
        "${CURL_AUTH[@]}" \
        -o "$2" -w "%{http_code}" "$1"
}

echo "=== Поиск запуска GitHub Actions в $REPO ==="
if [[ -n "$RUN_ID" ]]; then
    RUN_JSON="$TMP_DIR/run.json"
    CODE="$(api_get "https://api.github.com/repos/$REPO/actions/runs/$RUN_ID" "$RUN_JSON")"
    if [[ "$CODE" != "200" ]]; then
        echo "Ошибка: GitHub API вернул HTTP $CODE для run $RUN_ID:" >&2
        python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("message","?"))' "$RUN_JSON" 2>/dev/null || cat "$RUN_JSON" >&2
        exit 1
    fi
    cp "$RUN_JSON" "$TMP_DIR/chosen_run.json"
else
    RUNS_JSON="$TMP_DIR/runs.json"
    CODE="$(api_get "https://api.github.com/repos/$REPO/actions/workflows/$WORKFLOW/runs?status=success&per_page=10" "$RUNS_JSON")"
    if [[ "$CODE" != "200" ]]; then
        echo "Ошибка: GitHub API вернул HTTP $CODE при запросе списка запусков:" >&2
        python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("message","?"))' "$RUNS_JSON" 2>/dev/null || cat "$RUNS_JSON" >&2
        cat >&2 <<EOF

Подсказка:
  • Если репозиторий приватный или вы ещё ни разу не запускали Actions — задайте GITHUB_TOKEN
    (см. --help) и убедитесь, что workflow $WORKFLOW уже запускался хотя бы раз.
  • Если открытых запусков нет — проверьте, что ветка main/master содержит $WORKFLOW в
    .github/workflows/ и что запуск не отменён/не упал.
EOF
        exit 1
    fi

    RUN_FOUND="$(python3 - "$RUNS_JSON" "$TMP_DIR" <<'PYEOF'
import json, sys

with open(sys.argv[1]) as f:
    data = json.load(f)
runs = [r for r in data.get("workflow_runs", []) if r.get("status") == "completed" and r.get("conclusion") == "success"]
if runs:
    with open(sys.argv[2] + "/chosen_run.json", "w") as out:
        json.dump(runs[0], out)
    print("found")
else:
    print("none")
PYEOF
)"

    if [[ "$RUN_FOUND" != "found" ]]; then
        echo "Успешно завершённых запусков '$WORKFLOW' пока нет. Проверяю текущие запуски (вдруг сборка ещё идёт)..."
        ALL_RUNS="$TMP_DIR/all_runs.json"
        CODE2="$(api_get "https://api.github.com/repos/$REPO/actions/workflows/$WORKFLOW/runs?per_page=5" "$ALL_RUNS")"
        if [[ "$CODE2" == "200" ]]; then
            python3 - "$ALL_RUNS" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
runs = d.get("workflow_runs", [])
if not runs:
    print("Запусков workflow не найдено вообще — запустите workflow вручную на вкладке Actions → Build iOS IPA → Run workflow.")
for r in runs[:5]:
    print(f"  run #{r.get('run_number')} (id={r.get('id')}): status={r.get('status')}, conclusion={r.get('conclusion')}, branch={r.get('head_branch')}\n    {r.get('html_url')}")
PYEOF
        fi
        exit 1
    fi
fi

eval "$(python3 - "$TMP_DIR/chosen_run.json" <<'PYEOF'
import json, sys, shlex
r = json.load(open(sys.argv[1]))
print("CHOSEN_RUN_ID=" + shlex.quote(str(r["id"])))
print("RUN_HTML_URL=" + shlex.quote(str(r["html_url"])))
print("RUN_BRANCH=" + shlex.quote(str(r.get("head_branch"))))
print("RUN_NUMBER=" + shlex.quote(str(r.get("run_number"))))
PYEOF
)"

echo "Выбран запуск #$RUN_NUMBER (id=$CHOSEN_RUN_ID), ветка: $RUN_BRANCH"
echo "Страница запуска: $RUN_HTML_URL"

ARTIFACTS_JSON="$TMP_DIR/artifacts.json"
CODE="$(api_get "https://api.github.com/repos/$REPO/actions/runs/$CHOSEN_RUN_ID/artifacts?per_page=100" "$ARTIFACTS_JSON")"
if [[ "$CODE" != "200" ]]; then
    echo "Ошибка: не удалось получить список артефактов (HTTP $CODE)." >&2
    exit 1
fi

ART_INFO="$(python3 - "$ARTIFACTS_JSON" "$ARTIFACT_NAME" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
name = sys.argv[2]
arts = [a for a in d.get("artifacts", []) if a["name"] == name]
active = [a for a in arts if not a.get("expired")]
if active:
    a = active[0]
    print(f"OK {a['id']} {a['size_in_bytes']}")
elif arts:
    print("EXPIRED 0 0")
else:
    print("MISSING 0 0")
PYEOF
)"

case "$ART_INFO" in
    OK\ *)
        ARTIFACT_ID="$(echo "$ART_INFO" | awk '{print $2}')"
        ART_SIZE="$(echo "$ART_INFO" | awk '{print $3}')"
        ;;
    EXPIRED*)
        echo "Ошибка: артефакт '$ARTIFACT_NAME' в этом запуске уже удалён GitHub (истёк retention-days: 14)." >&2
        echo "Запустите workflow заново (Actions → Build iOS IPA → Run workflow) и повторите." >&2
        exit 1
        ;;
    *)
        echo "Ошибка: артефакт '$ARTIFACT_NAME' не найден в запуске $CHOSEN_RUN_ID." >&2
        echo "Возможно, шаг build-ipa.sh не дошёл до upload-artifact (тесты или сборка упали)." >&2
        echo "Проверьте логи на странице: $RUN_HTML_URL" >&2
        exit 1
        ;;
esac

echo "Найден артефакт '$ARTIFACT_NAME' (id=$ARTIFACT_ID, размер zip: $ART_SIZE байт)"

if [[ -z "$TOKEN" ]]; then
    cat <<EOF

────────────────────────────────────────────────────────────────
Чтобы скачать артефакт автоматически, нужен токен GitHub (для скачивания
Actions-артефактов через API GitHub требует авторизацию даже у публичных репо).

Вариант A (без создания токена — через браузер):
  1. Откройте: $RUN_HTML_URL
  2. Войдите в свой бесплатный аккаунт GitHub, если попросит.
  3. Внизу страницы в разделе Artifacts нажмите «$ARTIFACT_NAME».
  4. Скачавшийся zip (внутри лежит RecPlayJailbreak-unsigned.ipa) распакуйте и запустите:
       sign-and-install-recplay.sh -i /путь/к/RecPlayJailbreak-unsigned.ipa
     (подписанный IPA сохранится на Рабочем столе и установится на подключённый iPhone).

Вариант B (полностью автоматически):
  export GITHUB_TOKEN=ghp_ваш_токен
  $0 --repo $REPO
────────────────────────────────────────────────────────────────
EOF
    if command -v xdg-open >/dev/null 2>&1 && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" && -t 0 ]]; then
        echo "Открываю страницу запуска в браузере..."
        (xdg-open "$RUN_HTML_URL" >/dev/null 2>&1 &) || true
    fi
    exit 3
fi

echo "Скачиваю артефакт через GitHub API..."
ZIP_OUT="$TMP_DIR/artifact.zip"
# curl без --location-trusted не пересылает GitHub Authorization-токен на сторонний хост хранилища после 302
curl -fL --retry 3 --max-time 300 \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -o "$ZIP_OUT" \
    "https://api.github.com/repos/$REPO/actions/artifacts/$ARTIFACT_ID/zip"

IPA_EXTRACTED="$TMP_DIR/RecPlayJailbreak-unsigned.ipa"
python3 - "$ZIP_OUT" "$IPA_EXTRACTED" <<'PYEOF'
import plistlib
import sys
import zipfile

zpath, out_ipa = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(zpath) as zf:
    assert zf.testzip() is None, "Скачанный zip артефакта повреждён"
    names = [n for n in zf.namelist() if n.endswith(".ipa") and not n.startswith("__MACOSX/")]
    if not names:
        sys.exit("Ошибка: в zip артефакта не найден ни один .ipa файл")
    target = "RecPlayJailbreak-unsigned.ipa" if "RecPlayJailbreak-unsigned.ipa" in names else names[0]
    data = zf.read(target)

with open(out_ipa, "wb") as f:
    f.write(data)

# Проверяем, что внутри настоящий скомпилированный IPA, а не заглушка
import io
with zipfile.ZipFile(io.BytesIO(data)) as izf:
    assert izf.testzip() is None, "Вложенный .ipa повреждён"
    inames = izf.namelist()
    apps = sorted({p[1] for n in inames if (p := n.split("/")) and len(p) >= 3 and p[0] == "Payload" and p[1].endswith(".app")})
    assert apps, "Внутри скачанного .ipa нет Payload/*.app"
    top = apps[0]
    info = plistlib.loads(izf.read(f"Payload/{top}/Info.plist"))
    exe = info["CFBundleExecutable"]
    macho = izf.read(f"Payload/{top}/{exe}")
    assert macho[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe"), \
        "Бинарь внутри IPA не Mach-O — это не скомпилированное приложение!"
    hwx = [n for n in inames if n.endswith(".hwx")]
    print(f"[OK] Проверен настоящий .ipa: {top}, бинарь {len(macho)} байт (Mach-O), .hwx внутри: {len(hwx)}, bundle={info.get('CFBundleIdentifier')}")
PYEOF

DEST_IPA="$OUTPUT_DIR/RecPlayJailbreak-unsigned.ipa"
cp -f "$IPA_EXTRACTED" "$DEST_IPA"
SHA="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$DEST_IPA")"

cat <<EOF
================================================================
IPA СКАЧАН И ПРОВЕРЕН!
  Путь:    $DEST_IPA
  SHA-256: $SHA

Это пока НЕПОДПИСАННАЯ сборка. Следующий шаг — подписать Apple ID и поставить на iPhone:
EOF

SIGN_SCRIPT=""
if [[ -f "$SCRIPT_DIR/sign-and-install.sh" ]]; then
    SIGN_SCRIPT="$SCRIPT_DIR/sign-and-install.sh"
elif [[ -f "$OUTPUT_DIR/sign-and-install-recplay.sh" ]]; then
    SIGN_SCRIPT="$OUTPUT_DIR/sign-and-install-recplay.sh"
elif [[ -f "$HOME/Рабочий стол/sign-and-install-recplay.sh" ]]; then
    SIGN_SCRIPT="$HOME/Рабочий стол/sign-and-install-recplay.sh"
fi

if [[ "$DO_SIGN" -eq 1 ]]; then
    if [[ -z "$SIGN_SCRIPT" ]]; then
        echo "Ошибка: не найден sign-and-install.sh рядом со скриптом или на рабочем столе." >&2
        exit 1
    fi
    echo "================================================================"
    SIGN_ARGS=(-i "$DEST_IPA")
    [[ "$NO_INSTALL" -eq 1 ]] && SIGN_ARGS+=(--no-install)
    bash "$SIGN_SCRIPT" "${SIGN_ARGS[@]}"
else
    if [[ -n "$SIGN_SCRIPT" ]]; then
        echo "  \"$SIGN_SCRIPT\" -i \"$DEST_IPA\""
        echo "  (или добавьте --sign к этому скрипту, чтобы подписать сразу автоматически)"
    else
        echo "  Используйте PlumeImpactor GUI / Sideloadly / 3uTools с вашим Apple ID."
    fi
    echo "================================================================"
fi
