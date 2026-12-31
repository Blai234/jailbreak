#!/usr/bin/env python3
"""
push_and_build_ipa.py — получение настоящего неподписанного RecPlayJailbreak-unsigned.ipa
через GitHub Actions без установленного git и без ручной загрузки файлов в браузере.

Что делает:
  1. Читает проект из архива RecPlayJailbreak-iOS-source-v2.zip (сохраняя режим +x скриптов и .github).
  2. Проверяет GitHub токен (X-OAuth-Scopes для classic PAT: нужны repo и workflow).
  3. Создаёт репозиторий при необходимости и отправляет туда исходники:
     - в пустую ветку — настоящим git smart HTTP push (packfile v2, 2 HTTP-запроса, без лимита 1 МБ REST blob);
     - в существующую непустую ветку — неразрушающим коммитом поверх текущего HEAD через Git Data API
       (никогда не делает force-push и не удаляет чужие файлы).
  4. Дожидается (или запускает через workflow_dispatch) workflow Build iOS IPA (.github/workflows/build-ipa.yml).
  5. При успехе скачивает артефакт RecPlayJailbreak-unsigned (не передавая токен при 302-редиректе на CDN),
     проверяет Mach-O / arm64 / Info.plist / 12 .hwx внутри IPA и сохраняет RecPlayJailbreak-unsigned.ipa
     в целевую папку (по умолчанию ~/Рабочий стол).
  6. При падении CI скачивает архив логов на рабочий стол и печатает строки ошибок.

Токен никогда не записывается на диск и вырезается ('***') из любых сообщений об ошибках.
"""

import argparse
import base64
import getpass
import hashlib
import io
import json
import os
import plistlib
import re
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
import zlib
from pathlib import Path

API_VERSION = "2022-11-28"
WORKFLOW_FILE = "build-ipa.yml"
ARTIFACT_NAME = "RecPlayJailbreak-unsigned"
IPA_NAME = "RecPlayJailbreak-unsigned.ipa"
ZERO_SHA = "0" * 40


def die(msg, code=1):
    print(f"\nОШИБКА: {msg}", file=sys.stderr)
    sys.exit(code)


class SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Не пересылает Authorization и Cookie при редиректе на другой хост (Azure CDN и т.п.)."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new_req = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new_req is None:
            return None
        old_origin = urllib.parse.urlsplit(req.full_url)
        new_origin = urllib.parse.urlsplit(newurl)
        same_origin = (old_origin.scheme.lower(), old_origin.hostname, old_origin.port) == (
            new_origin.scheme.lower(), new_origin.hostname, new_origin.port
        )
        if not same_origin:
            for h in list(new_req.headers):
                if h.lower() in ("authorization", "cookie", "proxy-authorization"):
                    new_req.headers.pop(h, None)
            for h in list(new_req.unredirected_hdrs):
                if h.lower() in ("authorization", "cookie", "proxy-authorization"):
                    new_req.unredirected_hdrs.pop(h, None)
            # 302/303 на скачивание должны идти без тела и без Content-* заголовков
            new_req.data = None
            for h in list(new_req.headers):
                if h.lower() in ("content-type", "content-length"):
                    new_req.headers.pop(h, None)
        return new_req


OPENER = urllib.request.build_opener(SafeRedirectHandler)


class GitHubClient:
    def __init__(self, token, api_url="https://api.github.com", server_url="https://github.com"):
        self.token = token
        self.api_url = api_url.rstrip("/")
        self.server_url = server_url.rstrip("/")
        self.user_login = None

    def redact(self, text):
        if not text:
            return text
        return text.replace(self.token, "***")

    def request(self, method, url, json_body=None, data_bytes=None, headers=None,
                accept="application/vnd.github+json", raw=False, extra_headers=None):
        hdrs = {
            "Accept": accept,
            "X-GitHub-Api-Version": API_VERSION,
            "User-Agent": "RecPlayJailbreak-IPA-Fetcher/1.0",
        }
        if headers:
            hdrs.update(headers)
        # Токен прикрепляем только если запрос идёт на доверенные хосты GitHub API / github.com
        # и вызывающий код не передал свой Authorization (например Basic для git push).
        host = (urllib.parse.urlsplit(url).hostname or "").lower()
        trusted_exact = ("github.com", "api.github.com", "github.localhost", "localhost", "127.0.0.1")
        trusted_suffix = (".github.com", ".githubusercontent.com", ".github.localhost")
        is_trusted = host in trusted_exact or host.endswith(trusted_suffix)
        if is_trusted and not any(k.lower() == "authorization" for k in hdrs):
            hdrs["Authorization"] = f"Bearer {self.token}"

        body = None
        if json_body is not None:
            body = json.dumps(json_body, ensure_ascii=False).encode("utf-8")
            hdrs["Content-Type"] = "application/json"
        elif data_bytes is not None:
            body = data_bytes
        if extra_headers:
            hdrs.update(extra_headers)

        req = urllib.request.Request(url, data=body, headers=hdrs, method=method)
        try:
            with OPENER.open(req, timeout=180) as resp:
                payload = resp.read()
                if raw:
                    return resp.status, dict(resp.headers), payload
                if not payload:
                    return resp.status, dict(resp.headers), {}
                try:
                    return resp.status, dict(resp.headers), json.loads(payload.decode("utf-8"))
                except ValueError:
                    return resp.status, dict(resp.headers), payload
        except urllib.error.HTTPError as e:
            raw_err = b""
            try:
                raw_err = e.read()
            except Exception:
                pass
            text = self.redact(raw_err.decode("utf-8", errors="replace"))
            raise ApiError(e.code, text, dict(e.headers)) from None
        except urllib.error.URLError as e:
            raise RuntimeError(f"Сетевая ошибка при обращении к {url}: {self.redact(str(e.reason))}") from None

    def api(self, method, path, json_body=None, allow_statuses=()):
        url = path if path.startswith("http") else self.api_url + path
        try:
            st, hdrs, data = self.request(method, url, json_body=json_body)
            return st, data
        except ApiError as e:
            if e.status in allow_statuses:
                return e.status, {"_error_text": e.body, "_headers": e.headers}
            raise

    def download(self, url, headers=None, accept="application/vnd.github+json"):
        st, hdrs, payload = self.request("GET", url, headers=headers, accept=accept, raw=True)
        return payload


class ApiError(Exception):
    def __init__(self, status, body, headers):
        self.status = status
        self.body = body
        self.headers = headers or {}
        super().__init__(f"HTTP {status}: {body[:600]}")


# ---------------------------------------------------------------------------
# Чтение исходников из zip архива проекта
# ---------------------------------------------------------------------------

def load_files_from_zip(zip_path):
    zip_path = Path(zip_path).expanduser()
    if not zip_path.is_file():
        die(f"Не найден архив проекта: {zip_path}")
    files = {}  # rel_path -> (bytes, mode_str)
    with zipfile.ZipFile(zip_path) as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            name = info.filename
            if name.startswith("RecPlayJailbreak/"):
                rel = name[len("RecPlayJailbreak/"):]
            else:
                rel = name
            if not rel or rel.startswith("/") or ".." in rel.split("/"):
                continue
            mode = "100755" if ((info.external_attr >> 16) & 0o111) else "100644"
            files[rel] = (zf.read(info), mode)

    required = [
        "RecPlayJailbreak.xcodeproj/project.pbxproj",
        ".github/workflows/build-ipa.yml",
        "scripts/build-ios.sh",
        "Terminus-Source/Terminus-main/tests/audit_static.py",
    ]
    missing = [r for r in required if r not in files]
    if missing:
        die("В архиве отсутствуют обязательные файлы проекта: " + ", ".join(missing))
    # Гарантируем исполняемость рабочих .sh в git-дереве
    for k in list(files):
        if k.startswith("scripts/") and k.endswith(".sh"):
            files[k] = (files[k][0], "100755")
    return files


# ---------------------------------------------------------------------------
# Pure-Python git pack v2 + smart HTTP push (для пустой ветки — быстро и надёжно)
# ---------------------------------------------------------------------------

def git_object_sha(kind, body):
    hdr = f"{kind} {len(body)}\0".encode("ascii")
    return hashlib.sha1(hdr + body).digest()


def pkt_line(payload: bytes) -> bytes:
    if len(payload) > 65516:
        raise ValueError("pkt-line too long")
    return f"{len(payload) + 4:04x}".encode("ascii") + payload


def build_pack_and_commit(files, branch, author_name, author_email, message):
    objects = {}  # hex_sha -> (type_num, kind_str, body)
    order = []

    def add_obj(type_num, kind, body):
        sha_b = git_object_sha(kind, body)
        key = sha_b.hex()
        if key not in objects:
            objects[key] = (type_num, kind, body)
            order.append(key)
        return sha_b

    entries = []
    for rel, (data, mode) in sorted(files.items()):
        sha_b = add_obj(3, "blob", data)
        entries.append((rel, mode, sha_b))

    # Строим деревья рекурсивно с точным git-порядком сортировки
    def build_tree(prefix_parts):
        sub_files = [e for e in entries if tuple(e[0].split("/")[:len(prefix_parts)]) == tuple(prefix_parts)]
        immediate_blobs = {}
        sub_dirs = set()
        plen = len(prefix_parts)
        for path, mode, sha_b in sub_files:
            parts = path.split("/")
            if len(parts) == plen + 1:
                immediate_blobs[parts[-1]] = (mode, sha_b)
            elif len(parts) > plen + 1:
                sub_dirs.add(parts[plen])

        items = []  # (sort_key_bytes, mode_str, name_str, raw20sha)
        for name, (mode, sha_b) in immediate_blobs.items():
            items.append((name.encode("utf-8"), mode, name, sha_b))
        for d in sub_dirs:
            sub_tree_sha = build_tree(prefix_parts + [d])
            items.append(((d + "/").encode("utf-8"), "40000", d, sub_tree_sha))

        items.sort(key=lambda x: x[0])
        body = bytearray()
        for _, mode_str, name_str, raw_sha in items:
            body.extend(f"{mode_str} {name_str}".encode("utf-8"))
            body.append(0)
            body.extend(raw_sha)
        return add_obj(2, "tree", bytes(body))

    tree_hex = build_tree([]).hex()
    ts = int(time.time())
    tz = "+0000"
    ident = f"{author_name} <{author_email}> {ts} {tz}"
    commit_text = (
        f"tree {tree_hex}\n"
        f"author {ident}\n"
        f"committer {ident}\n"
        f"\n{message}\n"
    )
    commit_hex = add_obj(1, "commit", commit_text.encode("utf-8")).hex()

    # Pack v2: все объекты целые (non-delta)
    pack = bytearray(b"PACK" + struct.pack(">II", 2, len(order)))
    for key in order:
        type_num, _, body = objects[key]
        size = len(body)
        first = (type_num << 4) | (size & 0x0F)
        size >>= 4
        if size:
            first |= 0x80
        pack.append(first)
        while size:
            b = size & 0x7F
            size >>= 7
            if size:
                b |= 0x80
            pack.append(b)
        pack.extend(zlib.compress(body, 6))
    pack.extend(hashlib.sha1(pack).digest())
    return commit_hex, bytes(pack)


def push_pack_to_github(client, owner, repo, branch, commit_hex, pack_bytes):
    git_base = f"{client.server_url}/{owner}/{repo}.git"
    basic = base64.b64encode(f"x-access-token:{client.token}".encode("utf-8")).decode("ascii")
    auth_hdr = {"Authorization": f"Basic {basic}"}

    # 1. GET info/refs?service=git-receive-pack (protocol v0)
    info_url = f"{git_base}/info/refs?service=git-receive-pack"
    st, _, body = client.request(
        "GET", info_url,
        headers={**auth_hdr, "User-Agent": "git/2.43.0"},
        accept="application/x-git-receive-pack-advertisement",
        raw=True,
    )
    if st != 200:
        raise RuntimeError(f"info/refs вернул HTTP {st}")

    # Проверяем, что ветка действительно отсутствует/нулевая
    pos = 0
    refs = {}
    first_line_seen = False
    while pos + 4 <= len(body):
        try:
            plen = int(body[pos:pos + 4], 16)
        except ValueError:
            break
        pos += 4
        if plen == 0:
            continue
        chunk = body[pos:pos + plen - 4]
        pos += plen - 4
        if not first_line_seen and chunk.startswith(b"# service="):
            first_line_seen = True
            continue
        line = chunk.split(b"\x00", 1)[0].decode("utf-8", errors="replace").strip()
        if line and " " in line:
            sha, ref = line.split(" ", 1)
            refs[ref] = sha

    refname = f"refs/heads/{branch}"
    existing = refs.get(refname)
    if existing and existing != ZERO_SHA:
        raise RuntimeError(f"Ветка {branch} уже содержит коммит {existing} (не ожидалось для git push в пустую ветку)")

    # 2. POST git-receive-pack (без side-band — ответ приходит простыми pkt-lines)
    cmd = pkt_line(f"{ZERO_SHA} {commit_hex} {refname}\0report-status\n".encode("ascii")) + b"0000"
    payload = cmd + pack_bytes
    # Отправляем тело с правильным Content-Type
    req_headers = {
        **auth_hdr,
        "User-Agent": "git/2.43.0",
        "Content-Type": "application/x-git-receive-pack-request",
    }
    st, _, resp = client.request(
        "POST", f"{git_base}/git-receive-pack",
        data_bytes=payload,
        headers=req_headers,
        accept="application/x-git-receive-pack-result",
        raw=True,
    )
    if st != 200:
        raise RuntimeError(f"git-receive-pack вернул HTTP {st}")

    out_lines = []
    p = 0
    while p + 4 <= len(resp):
        hdr = resp[p:p + 4]
        try:
            plen = int(hdr, 16)
        except ValueError:
            out_lines.append(resp[p:].decode("utf-8", errors="replace"))
            break
        p += 4
        if plen == 0:
            continue
        chunk = resp[p:p + plen - 4]
        p += plen - 4
        out_lines.append(chunk.decode("utf-8", errors="replace"))
    report = "".join(out_lines)
    if "unpack ok" not in report or f"ok {refname}" not in report:
        raise RuntimeError("Git-сервер не подтвердил приём ветки. Ответ сервера:\n" + client.redact(report[:2000]))


# ---------------------------------------------------------------------------
# Git Data API push для непустой существующей ветки (неразрушающий fast-forward)
# ---------------------------------------------------------------------------

def push_via_git_data_api(client, owner, repo, branch, files, parent_sha):
    _, commit_obj = client.api("GET", f"/repos/{owner}/{repo}/git/commits/{parent_sha}")
    base_tree_sha = commit_obj["tree"]["sha"]
    _, tree_resp = client.api("GET", f"/repos/{owner}/{repo}/git/trees/{base_tree_sha}?recursive=1")
    existing_blobs = {
        item["path"]: item["sha"]
        for item in tree_resp.get("tree", [])
        if item.get("type") == "blob"
    }

    indexed = []
    to_upload_count = 0
    for rel, (data, mode) in sorted(files.items()):
        local_sha = git_object_sha("blob", data).hex()
        if existing_blobs.get(rel) == local_sha:
            indexed.append({"path": rel, "mode": mode, "type": "blob", "sha": local_sha})
        else:
            indexed.append((rel, mode, data))
            to_upload_count += 1

    print(f"Обновление существующей ветки {branch}: {len(files) - to_upload_count} файлов без изменений, "
          f"{to_upload_count} файлов нужно загрузить...")

    final_tree_entries = []
    uploaded = 0
    for item in indexed:
        if isinstance(item, dict):
            final_tree_entries.append(item)
            continue
        rel, mode, data = item
        b64 = base64.b64encode(data).decode("ascii")
        try:
            _, blob_obj = client.api("POST", f"/repos/{owner}/{repo}/git/blobs",
                                     {"content": b64, "encoding": "base64"})
        except ApiError as e:
            raise RuntimeError(
                f"Не удалось загрузить blob {rel} через REST API ({e.status}). "
                "Если файл крупный — используйте новый пустой репозиторий (там отправка идёт через git push "
                "и не имеет лимита REST blob). Текст ответа: " + client.redact(e.body[:400])
            ) from None
        uploaded += 1
        if uploaded % 10 == 0 or uploaded == to_upload_count:
            print(f"  Загружено blob: {uploaded}/{to_upload_count}", flush=True)
        final_tree_entries.append({"path": rel, "mode": mode, "type": "blob", "sha": blob_obj["sha"]})

    _, new_tree = client.api("POST", f"/repos/{owner}/{repo}/git/trees", {
        "base_tree": base_tree_sha,
        "tree": final_tree_entries,
    })
    _, new_commit = client.api("POST", f"/repos/{owner}/{repo}/git/commits", {
        "message": "RecPlayJailbreak Step 2: Terminus kernel R/W + Xcode project + CI build",
        "tree": new_tree["sha"],
        "parents": [parent_sha],
    })
    client.api("PATCH", f"/repos/{owner}/{repo}/git/refs/heads/{branch}", {
        "sha": new_commit["sha"],
        "force": False,
    })
    return new_commit["sha"]


# ---------------------------------------------------------------------------
# Работа с репозиторием и GitHub Actions
# ---------------------------------------------------------------------------

REPO_DESCRIPTION = (
    "RecPlayJailbreak — джейлбрейк для iOS 27.0–27.2.1 (arm64e) от RecPlay Studio. "
    "Kernel R/W через ANE, нативный интерфейс Swift/UIKit, CI-сборка в Xcode 27 и подпись Apple ID с Linux."
)

REPO_TOPICS = [
    "recplay-studio", "jailbreak", "ios-jailbreak", "ios-27", "kernel-rw",
    "apple-neural-engine", "arm64e", "swift", "uikit", "objective-c",
    "github-actions", "terminus",
]


def sync_repo_metadata(client, owner, repo_name, description, extra_topics):
    # Описание репозитория
    client.api("PATCH", f"/repos/{owner}/{repo_name}", {"description": description}, allow_statuses=(403, 404, 422))
    # Темы (теги) — объединяем с уже существующими, ничего не стирая у владельца
    topics = list(extra_topics)
    try:
        st_t, cur = client.api("GET", f"/repos/{owner}/{repo_name}/topics", allow_statuses=(404,))
        if st_t == 200:
            for t in cur.get("names", []):
                if t not in topics:
                    topics.append(t)
    except Exception:
        pass
    st_p, _ = client.api("PUT", f"/repos/{owner}/{repo_name}/topics", {"names": topics}, allow_statuses=(403, 404, 422))
    if st_p in (200, 201):
        print("Описание репозитория и теги (jailbreak, ios-27, terminus и др.) установлены на GitHub.")
    else:
        print("Описание/теги GitHub не принял (не критично для сборки).")


def ensure_repo(client, owner, repo_name, private, user_login):
    st, info = client.api("GET", f"/repos/{owner}/{repo_name}", allow_statuses=(404,))
    if st == 200:
        perms = info.get("permissions") or {}
        if perms and not perms.get("push", True):
            die(f"У вашего токена нет прав записи (push) в репозиторий {owner}/{repo_name}.")
        print(f"Используется существующий репозиторий: {info['html_url']}")
        sync_repo_metadata(client, owner, repo_name, REPO_DESCRIPTION, REPO_TOPICS)
        return info

    print(f"Создаю репозиторий {owner}/{repo_name} ({'private' if private else 'public'})...")
    payload = {
        "name": repo_name,
        "private": private,
        "auto_init": False,
        "description": REPO_DESCRIPTION,
        "has_wiki": False,
    }
    if owner.lower() == user_login.lower():
        st, created = client.api("POST", "/user/repos", payload, allow_statuses=(422,))
    else:
        st, created = client.api("POST", f"/orgs/{owner}/repos", payload, allow_statuses=(422,))
    if st == 422:
        msg = json.dumps(created, ensure_ascii=False)
        if "already exists" in msg:
            _, created = client.api("GET", f"/repos/{owner}/{repo_name}")
        else:
            die("GitHub не создал репозиторий (ошибка 422): " + client.redact(msg[:600]))
    print(f"Репозиторий готов: {created['html_url']}")
    sync_repo_metadata(client, owner, repo_name, REPO_DESCRIPTION, REPO_TOPICS)
    return created


def detect_target_branch(client, owner, repo):
    for br in ("main", "master"):
        st, data = client.api("GET", f"/repos/{owner}/{repo}/git/ref/heads/{br}", allow_statuses=(404, 409))
        if st == 200 and data.get("object", {}).get("sha"):
            return br, data["object"]["sha"]
    return "main", None


def trigger_workflow_dispatch(client, owner, repo, branch, runner_label, run_tests):
    payload = {
        "ref": branch,
        "inputs": {
            "runner_label": runner_label,
            "run_tests": "true" if run_tests else "false",
        },
    }
    st, data = client.api(
        "POST",
        f"/repos/{owner}/{repo}/actions/workflows/{WORKFLOW_FILE}/dispatches",
        payload,
        allow_statuses=(404, 422),
    )
    return st in (204, 201)


def find_run_for_commit(client, owner, repo, commit_sha, branch):
    st, data = client.api(
        "GET",
        f"/repos/{owner}/{repo}/actions/runs?branch={urllib.parse.quote(branch)}&per_page=20",
        allow_statuses=(404,),
    )
    if st != 200:
        return None
    candidates = [
        r for r in data.get("workflow_runs", [])
        if r.get("head_sha") == commit_sha
    ]
    if not candidates:
        return None
    # Отдаём приоритет не-отменённому запуску и наиболее свежему по id
    candidates.sort(key=lambda r: (r.get("status") != "cancelled", r.get("id", 0)), reverse=True)
    return candidates[0]


def print_live_step(client, owner, repo, run_id):
    try:
        _, jobs = client.api("GET", f"/repos/{owner}/{repo}/actions/runs/{run_id}/jobs")
        for job in jobs.get("jobs", []):
            for step in job.get("steps", []):
                if step.get("status") == "in_progress":
                    print(f"    -> сейчас выполняется шаг: {step.get('name')}", flush=True)
                    return
    except Exception:
        pass


def download_failure_logs(client, owner, repo, run_id, out_dir):
    dest = Path(out_dir) / "RecPlayJailbreak-ci-failure-logs.zip"
    url = f"{client.api_url}/repos/{owner}/{repo}/actions/runs/{run_id}/logs"
    try:
        blob = client.download(url)
    except Exception as e:
        print(f"Не удалось скачать zip логов CI: {client.redact(str(e))}")
        return None
    dest.write_bytes(blob)
    print(f"\nПолный архив логов CI сохранён: {dest}")
    try:
        with zipfile.ZipFile(io.BytesIO(blob)) as zf:
            # Соберём хвост логов всех заданий (у GitHub logs zip пути вида "<job name>/N-step.txt")
            names = sorted(n for n in zf.namelist() if n.endswith(".txt"))
            for n in names:
                txt = zf.read(n).decode("utf-8", errors="replace")
                low = txt.lower()
                if "error:" not in low and "err:" not in low and "failed" not in low and "ошибка" not in low:
                    continue
                print(f"\n--- Подозрительные строки из {n} ---")
                err_lines = [
                    ln for ln in txt.splitlines()
                    if any(k in ln.lower() for k in ("error:", "##[error]", "err:", "failed", "fatal", "ошибка", "not found"))
                ]
                for ln in err_lines[-25:]:
                    print("  " + client.redact(ln)[-500:])
    except Exception as e:
        print(f"Не удалось распаковать текстовые логи из zip: {e}")
    return dest


def verify_and_save_ipa(artifact_zip_bytes, dest_ipa_path):
    with zipfile.ZipFile(io.BytesIO(artifact_zip_bytes)) as outer:
        inner_names = [n for n in outer.namelist() if n.endswith(".ipa")]
        if not inner_names:
            raise RuntimeError("В артефакте GitHub Actions не найдено файла .ipa (проверьте workflow).")
        inner_bytes = outer.read(inner_names[0])

    with zipfile.ZipFile(io.BytesIO(inner_bytes)) as ipa:
        names = ipa.namelist()
        app_roots = sorted({
            n[:n.index(".app") + 4] for n in names if n.startswith("Payload/") and ".app/" in n
        })
        if not app_roots:
            raise RuntimeError("Внутри скачанного .ipa нет каталога Payload/*.app!")
        app_root = app_roots[0]
        plist_path = f"{app_root}/Info.plist"
        if plist_path not in names:
            raise RuntimeError("Внутри .ipa отсутствует Info.plist")
        info_plist = plistlib.loads(ipa.read(plist_path))
        exe_name = info_plist.get("CFBundleExecutable")
        bundle_id = info_plist.get("CFBundleIdentifier")
        if not exe_name or f"{app_root}/{exe_name}" not in names:
            raise RuntimeError("В Info.plist неверный CFBundleExecutable или бинарь отсутствует в .ipa")

        macho = ipa.read(f"{app_root}/{exe_name}")
        if len(macho) < 32:
            raise RuntimeError("Исполняемый файл внутри .ipa подозрительно маленький (не Mach-O).")
        magic, cputype, cpusubtype = struct.unpack("<III", macho[:12])
        if magic != 0xFEEDFACF:
            raise RuntimeError(f"Бинарь внутри .ipa не Mach-O 64-bit (magic=0x{magic:08x}).")
        if cputype != 0x0100000C:
            raise RuntimeError(f"Неверная архитектура Mach-O cputype=0x{cputype:x} (ожидался ARM64 0x100000c).")

        hwx_count = sum(1 for n in names if n.startswith(f"{app_root}/") and n.count("/") == 2 and n.endswith(".hwx"))
        if hwx_count != 12:
            raise RuntimeError(f"Внутри .app найдено {hwx_count} .hwx вместо 12.")

        extra_info = {
            "bundle_id": bundle_id,
            "exe": exe_name,
            "cpusubtype": cpusubtype,
            "hwx_count": hwx_count,
            "macho_size": len(macho),
            "app_root": app_root,
        }

    dest_ipa_path = Path(dest_ipa_path).expanduser()
    dest_ipa_path.parent.mkdir(parents=True, exist_ok=True)
    if dest_ipa_path.exists():
        backup = dest_ipa_path.with_suffix(".ipa.bak")
        dest_ipa_path.replace(backup)
        print(f"Предыдущий файл {dest_ipa_path.name} сохранён как резервная копия {backup.name}")
    dest_ipa_path.write_bytes(inner_bytes)
    return dest_ipa_path, extra_info, inner_bytes


# ---------------------------------------------------------------------------
# Основной сценарий
# ---------------------------------------------------------------------------

def main():
    desktop_default = Path.home() / "Рабочий стол"
    parser = argparse.ArgumentParser(
        description="Собрать RecPlayJailbreak IPA через GitHub Actions и скачать его на Рабочий стол (без git на ПК)."
    )
    parser.add_argument("--zip", default=str(desktop_default / "RecPlayJailbreak-iOS-source-v2.zip"),
                        help="Путь к RecPlayJailbreak-iOS-source-v2.zip")
    parser.add_argument("--repo", help="OWNER/REPO (по умолчанию <ваш логин>/RecPlayJailbreak)")
    parser.add_argument("--private", action="store_true",
                        help="Сделать новый репозиторий приватным (по умолчанию public: бесплатные минуты macOS без лимита)")
    parser.add_argument("--token", help="GitHub Personal Access Token (небезопасно в истории shell; лучше ввести скрыто)")
    parser.add_argument("--runner-label", default="xcode-27", help="Метка раннера GitHub (по умолчанию xcode-27: стандартный бесплатный для public repo с Xcode 27; на macos-26 стоит только Xcode 26.x)")
    parser.add_argument("--no-tests", action="store_true", help="Не запускать XCTest на Simulator в CI")
    parser.add_argument("--output", default=str(desktop_default / IPA_NAME),
                        help="Путь для сохранения итогового RecPlayJailbreak-unsigned.ipa")
    parser.add_argument("--output-dir", help="Папка для логов при падении (по умолчанию папка --output)")
    parser.add_argument("--timeout-minutes", type=int, default=50, help="Максимальное время ожидания сборки (мин)")
    parser.add_argument("--yes", action="store_true", help="Не задавать интерактивных вопросов (для автотестов)")
    parser.add_argument("--sign", action="store_true", help="После скачивания сразу вызвать sign-and-install")
    parser.add_argument("--no-install", action="store_true", help="С --sign: только подписать, без USB-установки")
    args = parser.parse_args()

    api_url = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    server_url = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
    token = args.token or os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")

    print("======================================================================")
    print(" RecPlayJailbreak — автоматическая сборка и скачивание настоящего IPA")
    print("======================================================================")
    print("Требование к токену GitHub:")
    print("  • Classic token: галочки repo и workflow.")
    print("    Быстрая ссылка (scopes уже отмечены): ")
    print("    https://github.com/settings/tokens/new?scopes=repo,workflow&description=RecPlay-IPA")
    print("  • Fine-grained token: доступ к репозиторию, права Contents: Read/Write,")
    print("    Workflows: Read/Write, Actions: Read (или Read/Write), Metadata: Read.")

    if not token:
        if args.yes:
            die("Токен не передан (нужен --token или GITHUB_TOKEN).")
        token = getpass.getpass("\nВставьте GitHub токен сюда (символы при вводе скрыты) и нажмите Enter: ").strip()
    token = token.strip()
    if not token:
        die("Пустой токен — продолжение невозможно.")

    client = GitHubClient(token, api_url=api_url, server_url=server_url)
    try:
        st, user_info = client.api("GET", "/user")
    except ApiError as e:
        die(f"GitHub отклонил токен (HTTP {e.status}). Проверьте, не истёк ли срок токена и правильно ли он скопирован.")
    client.user_login = user_info.get("login")
    if not client.user_login:
        die("Не удалось получить логин пользователя GitHub (возможно, недостаточно прав у токена).")

    # Для classic PAT проверяем заголовок scopes заранее, чтобы не упасть на .github после заливки
    st_u, _, hdrs_u = (200, None, None)
    try:
        _, hdrs_u, _ = client.request("GET", api_url.rstrip("/") + "/user", raw=True)
    except Exception:
        hdrs_u = {}
    scopes_hdr = next(
        (v for k, v in (hdrs_u or {}).items() if k.lower() == "x-oauth-scopes"),
        "",
    )
    if scopes_hdr:
        scopes = {s.strip() for s in scopes_hdr.split(",")}
        missing = []
        if "repo" not in scopes and "public_repo" not in scopes:
            missing.append("repo")
        if "workflow" not in scopes:
            missing.append("workflow")
        if missing:
            die(
                "У вашего токена не хватает прав (scopes): " + ", ".join(missing) +
                "\nСоздайте новый токен по этой ссылке (нужные галочки уже отмечены — просто нажмите Generate token):\n"
                "https://github.com/settings/tokens/new?scopes=repo,workflow&description=RecPlay-IPA"
            )

    print(f"\n[1/5] Токен принят. Аккаунт GitHub: {client.user_login}")

    files = load_files_from_zip(args.zip)
    print(f"Загружено из архива исходников: {len(files)} файлов (включая .github и права +x).")

    repo_arg = args.repo
    if not repo_arg:
        if args.yes:
            repo_arg = f"{client.user_login}/RecPlayJailbreak"
        else:
            ans = input(f"\nИмя репозитория [OWNER/REPO] (Enter = {client.user_login}/RecPlayJailbreak): ").strip()
            repo_arg = ans or f"{client.user_login}/RecPlayJailbreak"
    if "/" not in repo_arg:
        repo_arg = f"{client.user_login}/{repo_arg}"
    owner, repo_name = repo_arg.split("/", 1)
    if not owner or not repo_name:
        die("Неверный формат --repo. Ожидается OWNER/REPO.")

    private = args.private
    if not args.private and not args.yes and repo_arg.lower() != "":
        # Спрашиваем про публичность только если репозитория ещё нет
        st_ex, _ = client.api("GET", f"/repos/{owner}/{repo_name}", allow_statuses=(404,))
        if st_ex == 404:
            ans = input(
                "Новый репозиторий сделать публичным? (бесплатные минуты macOS без лимита; "
                "в коде нет паролей) [Y/n]: "
            ).strip().lower()
            private = ans in ("n", "no", "н", "нет")

    print(f"\n[2/5] Подготовка репозитория {owner}/{repo_name}...")
    try:
        repo_info = ensure_repo(client, owner, repo_name, private, client.user_login)
        branch, parent_sha = detect_target_branch(client, owner, repo_name)

        if parent_sha is None or parent_sha == ZERO_SHA:
            # Ветка пустая — отправляем настоящий git pack (быстро, 2 запроса, без лимита размера blob)
            author_name = client.user_login
            author_email = f"{user_info.get('id', '0')}+{client.user_login}@users.noreply.github.com"
            commit_sha, pack_bytes = build_pack_and_commit(
                files, branch, author_name, author_email,
                "RecPlayJailbreak Step 2: Terminus kernel R/W + Xcode project + CI build",
            )
            print(f"Отправка git-пакета ({len(pack_bytes) / 1024:.0f} КБ, {len(files)} файлов) в {branch}...")
            push_pack_to_github(client, owner, repo_name, branch, commit_sha, pack_bytes)
            print("Код успешно загружен в GitHub (включая .github/workflows/build-ipa.yml и права +x).")
        else:
            print(f"Ветка {branch} не пустая (HEAD={parent_sha[:8]}) — делаю аккуратный коммит поверх, ничего не удаляя.")
            commit_sha = push_via_git_data_api(client, owner, repo_name, branch, files, parent_sha)

        # Проверяем через API, что GitHub видит файл workflow
        st_wf, _ = client.api(
            "GET",
            f"/repos/{owner}/{repo_name}/contents/.github/workflows/{WORKFLOW_FILE}?ref={branch}",
            allow_statuses=(404,),
        )
        if st_wf == 404:
            die("Файл .github/workflows/build-ipa.yml не найден в репозитории после загрузки — сообщите разработчику.")
    except ApiError as e:
        die("Ошибка GitHub API при загрузке проекта:\n" + client.redact(f"HTTP {e.status}: {e.body[:1200]}") +
            "\nПодсказка: если здесь упоминается 'workflow' scope — пересоздайте classic токен с галочками repo и workflow.")
    except Exception as e:
        die("Не удалось загрузить проект в репозиторий:\n" + client.redact(str(e)))

    print(f"\n[3/5] Ожидание запуска сборки Build iOS IPA для коммита {commit_sha[:8]}...")
    run = None
    deadline = time.time() + args.timeout_minutes * 60

    # Небольшое окно, чтобы сработал триггер push (если запускаем в непустую ветку через REST API — push-событие тоже приходит)
    for _ in range(6):
        run = find_run_for_commit(client, owner, repo_name, commit_sha, branch)
        if run:
            break
        time.sleep(5)

    if not run:
        print("Автоматический запуск по push не появился — запускаю workflow вручную через API (workflow_dispatch)...")
        ok = trigger_workflow_dispatch(client, owner, repo_name, branch, args.runner_label, not args.no_tests)
        if not ok:
            print("  (прямой workflow_dispatch по имени файла не прошёл — ищу ID workflow в списке Actions)")
            _, wfs = client.api("GET", f"/repos/{owner}/{repo_name}/actions/workflows")
            wf_id = None
            for w in wfs.get("workflows", []):
                if w.get("path", "").endswith(WORKFLOW_FILE) or w.get("name") == "Build iOS IPA":
                    wf_id = w.get("id")
                    break
            if not wf_id:
                die(
                    "GitHub Actions не видит workflow 'Build iOS IPA' в репозитории. "
                    f"Откройте https://github.com/{owner}/{repo_name}/actions в браузере и включите workflows, "
                    "либо проверьте, что ваш токен имеет право Workflows: Write."
                )
            client.api("POST", f"/repos/{owner}/{repo_name}/actions/workflows/{wf_id}/dispatches", {
                "ref": branch,
                "inputs": {"runner_label": args.runner_label, "run_tests": "true" if not args.no_tests else "false"},
            })
        for _ in range(12):
            run = find_run_for_commit(client, owner, repo_name, commit_sha, branch)
            if run:
                break
            time.sleep(5)

    if not run:
        die(
            "Запуск workflow не появился в списке Actions. Откройте вручную:\n"
            f"  https://github.com/{owner}/{repo_name}/actions\n"
            "Выберите 'Build iOS IPA' -> Run workflow и дождитесь завершения, затем скачайте артефакт скриптом "
            "fetch-recplay-ipa.sh."
        )

    run_id = run["id"]
    run_url = run.get("html_url", f"https://github.com/{owner}/{repo_name}/actions/runs/{run_id}")
    print(f"Сборка идёт! Страница запуска: {run_url}")

    last_status = None
    last_step_print = 0
    while time.time() < deadline:
        _, r = client.api("GET", f"/repos/{owner}/{repo_name}/actions/runs/{run_id}")
        status = r.get("status")
        conclusion = r.get("conclusion")
        state_key = (status, conclusion)
        if state_key != last_status:
            print(f"  Статус сборки: {status}" + (f" ({conclusion})" if conclusion else ""), flush=True)
            last_status = state_key

        if status == "in_progress" and time.time() - last_step_print >= 45:
            print_live_step(client, owner, repo_name, run_id)
            last_step_print = time.time()

        if status == "completed":
            break
        time.sleep(20)
    else:
        die(
            f"Сборка длится дольше {args.timeout_minutes} минут и ещё не завершена.\n"
            f"Страница сборки: {run_url}\n"
            f"Когда она завершится, скачать IPA можно скриптом fetch-recplay-ipa.sh --run-id {run_id} --repo {owner}/{repo_name}."
        )

    if conclusion != "success":
        print(f"\n[ОШИБКА CI] Сборка завершилась со статусом: {conclusion}")
        print(f"Страница запуска: {run_url}")
        out_dir = Path(args.output_dir or Path(args.output).expanduser().parent)
        out_dir.mkdir(parents=True, exist_ok=True)
        try:
            _, jobs = client.api("GET", f"/repos/{owner}/{repo_name}/actions/runs/{run_id}/jobs")
            for job in jobs.get("jobs", []):
                for step in job.get("steps", []):
                    if step.get("conclusion") not in (None, "success", "skipped"):
                        print(f"  Упавший шаг: {job.get('name')} -> {step.get('name')} ({step.get('conclusion')})")
        except Exception:
            pass
        download_failure_logs(client, owner, repo_name, run_id, out_dir)
        die("Сборка в CI не удалась. Пришлите файл RecPlayJailbreak-ci-failure-logs.zip (или строки выше) разработчику, чтобы исправить код под реальный Xcode.", code=10)

    print("\n[4/5] Сборка успешна! Скачиваю артефакт RecPlayJailbreak-unsigned...")
    _, arts = client.api("GET", f"/repos/{owner}/{repo_name}/actions/runs/{run_id}/artifacts")
    matching = [a for a in arts.get("artifacts", []) if a.get("name") == ARTIFACT_NAME and not a.get("expired")]
    if not matching:
        die(f"В успешном запуске не найден неистёкший артефакт {ARTIFACT_NAME}. Проверьте страницу: {run_url}")
    artifact_id = matching[0]["id"]
    art_bytes = client.download(f"{client.api_url}/actions/artifacts/{artifact_id}/zip")

    out_ipa_path = Path(args.output).expanduser()
    try:
        saved_path, meta, inner_bytes = verify_and_save_ipa(art_bytes, out_ipa_path)
    except Exception as e:
        die("Скачанный артефакт не прошёл проверку как настоящий .ipa: " + str(e))

    sha256 = hashlib.sha256(inner_bytes).hexdigest()
    print("\n======================================================================")
    print(" НАСТОЯЩИЙ НЕПОДПИСАННЫЙ IPA ПОЛУЧЕН И ПРОВЕРЕН!")
    print("======================================================================")
    print(f"  Файл:          {saved_path}")
    print(f"  Размер:        {len(inner_bytes)} байт")
    print(f"  SHA-256:       {sha256}")
    print(f"  Bundle ID:     {meta['bundle_id']}")
    print(f"  Mach-O:        arm64 (cpusubtype=0x{meta['cpusubtype']:x}), размер {meta['macho_size']} байт, .hwx: {meta['hwx_count']}/12")
    print("  Это результат реальной компиляции Xcode на macOS-раннере GitHub (не исходники).")

    print("\n[5/5] Подпись Apple ID и установка на iPhone.")
    sign_script = None
    candidates = [
        Path(__file__).resolve().parent / "sign-and-install.sh" if "__file__" in globals() else None,
        desktop_default / "sign-and-install-recplay.sh",
        Path.cwd() / "sign-and-install-recplay.sh",
    ]
    for c in candidates:
        if c and Path(c).is_file():
            sign_script = Path(c)
            break

    do_sign = args.sign
    if not args.yes and not do_sign:
        if Path(desktop_default / "sign-and-install-recplay.sh").is_file() or sign_script:
            ans = input(
                "\nПодключите iPhone по USB (и нажмите «Доверять» на экране телефона).\n"
                "Подписать IPA вашим Apple ID и установить на телефон ПРЯМО СЕЙЧАС? [y/N]: "
            ).strip().lower()
            do_sign = ans in ("y", "yes", "д", "да")

    if do_sign:
        if not sign_script:
            die("IPA сохранён, но скрипт подписи sign-and-install.sh / sign-and-install-recplay.sh не найден.", code=0)
        if Path("/.flatpak-info").exists() and os.environ.get("ALLOW_SANDBOX_SIGN") != "1":
            print(
                "\nВы запустили скрипт из песочницы Flatpak — внутри неё не видно USB-порта iPhone.\n"
                "Откройте ОБЫЧНЫЙ Терминал на рабочем столе и выполните одну команду:\n\n"
                f'bash "{sign_script}" -i "{saved_path}"\n'
            )
        else:
            cmd = ["bash", str(sign_script), "-i", str(saved_path)]
            if args.no_install:
                cmd.append("--no-install")
            rc = subprocess.call(cmd)
            if rc != 0:
                die(f"Подпись/установка завершилась с кодом {rc}. Готовый IPA лежит на месте: {saved_path}", code=rc)
    else:
        print(
            "\nЧтобы поставить IPA на телефон позже — откройте ОБЫЧНЫЙ Терминал рабочего стола и выполните:\n\n"
            f'bash "$HOME/Рабочий стол/sign-and-install-recplay.sh" -i "{saved_path}"\n'
        )


if __name__ == "__main__":
    main()
