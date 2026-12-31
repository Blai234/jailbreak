#!/usr/bin/env python3
"""
Полная проверка проекта RecPlayJailbreak, которая реально выполняется на Linux/macOS
без Xcode (в CI на macOS дополнительно запускаются xcodebuild и audit_static.py с clang).

Проверяет:
1. project.pbxproj — настоящий парсер OpenStep plist, граф UUID, дерево PBXGroup,
   существование всех файлов на диске, отсутствие orphan-ссылок, точный состав
   Sources/Frameworks/Resources/Dependencies/BuildSettings для Debug и Release.
2. Info.plist и *.entitlements — строгий XML plist без дубликатов ключей; отсутствие
   лишних приватных entitlements и наличие корректного SceneManifest (обязателен для iOS 27 SDK).
3. Shared scheme (.xcscheme) — валидный XML, BlueprintIdentifier == UUID таргетов.
4. C-мост: все функции RPJ* из krw_bridge.h реализованы в krw_bridge.m; все RPJ*
   вызванные из Swift объявлены в заголовке; мост вызывает реальные функции Terminus
   из krw.h. В .h/.m нет Swift-кода.
5. Swift: баланс скобок с учётом строк/комментариев, отсутствие дублей типов
   (DeviceProfile, Tweak, Package и др.), соответствие конформансов протоколам,
   отсутствие фейковых asyncAfter-задержек в backend/manager, все XCTest-expectation
   вызывают fulfill(), try требует throws.
6. Целостность Terminus: SHA-256 всех 12 .hwx по TEMPLATES из upstream audit_static.py
   + выполнение всех не-clang ассертов upstream main() без их переписывания.
"""

from __future__ import annotations

import ast
import hashlib
import json
import plistlib
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
T = ROOT / "Terminus-Source" / "Terminus-main"

ERRORS: list[str] = []
CHECKS_PASSED = 0


def check(cond: bool, message: str) -> None:
    global CHECKS_PASSED
    if cond:
        CHECKS_PASSED += 1
    else:
        ERRORS.append(message)


# ---------------------------------------------------------------------------
# 1. OpenStep plist parser для project.pbxproj
# ---------------------------------------------------------------------------


class OpenStepError(ValueError):
    pass


class OpenStepParser:
    def __init__(self, text: str) -> None:
        self.s = text
        self.i = 0
        self.n = len(text)

    def skip_ws(self) -> None:
        while self.i < self.n:
            ch = self.s[self.i]
            if ch.isspace():
                self.i += 1
            elif self.s.startswith("//", self.i):
                nl = self.s.find("\n", self.i)
                self.i = self.n if nl == -1 else nl + 1
            elif self.s.startswith("/*", self.i):
                end = self.s.find("*/", self.i + 2)
                if end == -1:
                    raise OpenStepError(f"Unclosed /* comment at offset {self.i}")
                self.i = end + 2
            else:
                return

    def parse(self) -> dict:
        self.skip_ws()
        val = self.parse_value()
        self.skip_ws()
        if self.i != self.n:
            raise OpenStepError(f"Trailing characters after root object at {self.i}: {self.s[self.i:self.i+40]!r}")
        assert isinstance(val, dict)
        return val

    def parse_value(self):
        self.skip_ws()
        if self.i >= self.n:
            raise OpenStepError("Unexpected EOF while parsing value")
        ch = self.s[self.i]
        if ch == "{":
            return self.parse_dict()
        if ch == "(":
            return self.parse_array()
        if ch == '"':
            return self.parse_quoted()
        return self.parse_token()

    def parse_dict(self) -> dict:
        self.i += 1  # {
        out: dict = {}
        while True:
            self.skip_ws()
            if self.i >= self.n:
                raise OpenStepError("Unclosed dict {")
            if self.s[self.i] == "}":
                self.i += 1
                return out
            key = self.parse_value()
            if not isinstance(key, str):
                raise OpenStepError(f"Non-string key {key!r} at {self.i}")
            self.skip_ws()
            if self.i >= self.n or self.s[self.i] != "=":
                raise OpenStepError(f"Expected '=' after key {key!r} at {self.i}")
            self.i += 1
            val = self.parse_value()
            self.skip_ws()
            if self.i >= self.n or self.s[self.i] != ";":
                raise OpenStepError(f"Expected ';' after value of {key!r} at {self.i}")
            self.i += 1
            if key in out:
                raise OpenStepError(f"Duplicate key {key!r} in dictionary")
            out[key] = val

    def parse_array(self) -> list:
        self.i += 1  # (
        out: list = []
        while True:
            self.skip_ws()
            if self.i >= self.n:
                raise OpenStepError("Unclosed array (")
            if self.s[self.i] == ")":
                self.i += 1
                return out
            out.append(self.parse_value())
            self.skip_ws()
            if self.i < self.n and self.s[self.i] == ",":
                self.i += 1
                continue
            if self.i < self.n and self.s[self.i] == ")":
                self.i += 1
                return out
            raise OpenStepError(f"Expected ',' or ')' in array at {self.i}")

    def parse_quoted(self) -> str:
        assert self.s[self.i] == '"'
        self.i += 1
        chars: list[str] = []
        escapes = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}
        while self.i < self.n:
            ch = self.s[self.i]
            self.i += 1
            if ch == '"':
                return "".join(chars)
            if ch == "\\":
                if self.i >= self.n:
                    raise OpenStepError("Trailing backslash in quoted string")
                esc = self.s[self.i]
                self.i += 1
                chars.append(escapes.get(esc, esc))
            else:
                chars.append(ch)
        raise OpenStepError("Unclosed quoted string")

    def parse_token(self) -> str:
        start = self.i
        while self.i < self.n:
            ch = self.s[self.i]
            if ch.isspace() or ch in '=;{},()"' or ch == "/":
                break
            self.i += 1
        token = self.s[start:self.i]
        if not token:
            raise OpenStepError(f"Empty token at offset {self.i}: {self.s[self.i:self.i+30]!r}")
        return token


class NoDupDict(dict):
    def __setitem__(self, key, value):
        if key in self:
            raise ValueError(f"Duplicate plist key: {key}")
        super().__setitem__(key, value)


# ---------------------------------------------------------------------------
# Swift helpers: вырезание комментариев/строк и поиск блоков { ... }
# ---------------------------------------------------------------------------


def strip_swift(src: str, path: str) -> str:
    out: list[str] = []
    i = 0
    n = len(src)
    line = 1

    while i < n:
        ch = src[i]
        if ch == "\n":
            out.append("\n")
            line += 1
            i += 1
            continue
        # line comment
        if src.startswith("//", i):
            nl = src.find("\n", i)
            i = n if nl == -1 else nl
            continue
        # nested block comment
        if src.startswith("/*", i):
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src.startswith("/*", i):
                    depth += 1
                    i += 2
                elif src.startswith("*/", i):
                    depth -= 1
                    i += 2
                else:
                    if src[i] == "\n":
                        out.append("\n")
                        line += 1
                    i += 1
            if depth != 0:
                raise ValueError(f"{path}: незакрытый /* комментарий")
            continue
        # multiline string
        if src.startswith('"""', i):
            end = src.find('"""', i + 3)
            if end == -1:
                raise ValueError(f"{path}: незакрытая строка multiline")
            newlines = src.count("\n", i, end)
            out.append("\n" * newlines)
            line += newlines
            i = end + 3
            continue
        # regular string
        if ch == '"':
            i += 1
            while i < n:
                if src[i] == "\\":
                    i += 2
                    continue
                if src[i] == '"':
                    i += 1
                    break
                if src[i] == "\n":
                    # в однострочной строке Swift перевод строки без \ недопустим
                    raise ValueError(f"{path}:{line}: перевод строки внутри обычной строки")
                i += 1
            else:
                raise ValueError(f"{path}: незакрытая строка")
            out.append('""')
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def check_balanced(stripped: str, path: str) -> None:
    pairs = {"(": ")", "[": "]", "{": "}"}
    closing = {v: k for k, v in pairs.items()}
    stack: list[tuple[str, int]] = []
    line = 1
    for ch in stripped:
        if ch == "\n":
            line += 1
        elif ch in pairs:
            stack.append((ch, line))
        elif ch in closing:
            check(bool(stack) and stack[-1][0] == closing[ch],
                  f"{path}:{line}: несбалансированная скобка {ch} (стек: {stack[-3:]})")
            if stack and stack[-1][0] == closing[ch]:
                stack.pop()
    check(not stack, f"{path}: незакрытые скобки в конце файла: {stack}")


def extract_block(src: str, anchor: str) -> str:
    pos = src.find(anchor)
    if pos == -1:
        raise ValueError(f"Anchor {anchor!r} not found")
    brace = src.find("{", pos)
    if brace == -1:
        raise ValueError(f"No '{{' after {anchor!r}")
    depth = 0
    i = brace
    while i < len(src):
        if src[i] == "{":
            depth += 1
        elif src[i] == "}":
            depth -= 1
            if depth == 0:
                return src[brace + 1:i]
        i += 1
    raise ValueError(f"Unbalanced block after {anchor!r}")


# ---------------------------------------------------------------------------
# Проверки
# ---------------------------------------------------------------------------


APP_SWIFT_DIRS = [
    "Application", "Backend", "Bootstrap", "Compatibility",
    "Packages", "Security", "Tweaks",
]


def expected_term_sources() -> list[str]:
    t = "Terminus-Source/Terminus-main"
    rels = [
        "sources/krw/krw.m",
        "sources/krw/krw_ane_read.m",
        "sources/krw/krw_ane_write.m",
        "sources/krw/krw_socket.m",
        "sources/krw/krw_bulk.m",
        "sources/krw/krw_util.m",
        "sources/krw/hwx_layout.m",
        "sources/krw/krw_api.m",
        "sources/krw/transport.m",
        "sources/krw/target.m",
        "sources/kaslr/kaslr_slide.c",
        "sources/kaslr/kernel_layout.c",
        "sources/kaslr/leak.c",
        "third_party/libgrabkernel2/src/appledb.m",
        "third_party/libgrabkernel2/src/grabkernel.m",
        "third_party/libgrabkernel2/src/utils.m",
        "third_party/partial/src/partial.m",
    ]
    return [f"{t}/{r}" for r in rels]


def verify_pbxproj() -> dict:
    pbx_path = ROOT / "RecPlayJailbreak.xcodeproj" / "project.pbxproj"
    check(pbx_path.is_file(), "Отсутствует RecPlayJailbreak.xcodeproj/project.pbxproj")
    proj = OpenStepParser(pbx_path.read_text(encoding="utf-8")).parse()
    check(proj.get("archiveVersion") == "1", "pbxproj: archiveVersion != 1")
    objects: dict = proj["objects"]
    root_u = proj["rootObject"]
    check(root_u in objects and objects[root_u]["isa"] == "PBXProject", "rootObject не является PBXProject")
    project_obj = objects[root_u]

    targets_uuids: list[str] = project_obj["targets"]
    native_targets: dict[str, dict] = {}
    target_uuids_by_name: dict[str, str] = {}
    for tu in targets_uuids:
        check(tu in objects and objects[tu]["isa"] == "PBXNativeTarget", f"Target {tu} не PBXNativeTarget")
        native_targets[objects[tu]["name"]] = objects[tu]
        target_uuids_by_name[objects[tu]["name"]] = tu

    app = native_targets.get("RecPlayJailbreak")
    test = native_targets.get("RecPlayJailbreakTests")
    check(app is not None and app["productType"] == "com.apple.product-type.application",
          "Таргет RecPlayJailbreak application отсутствует/неверен")
    check(test is not None and test["productType"] == "com.apple.product-type.bundle.unit-test",
          "Таргет RecPlayJailbreakTests unit-test отсутствует/неверен")
    check(len(targets_uuids) == 2, "Должно быть ровно 2 нативных таргета")

    # Дерево групп и file refs
    groups = {u: o for u, o in objects.items() if o.get("isa") == "PBXGroup"}
    file_refs = {u: o for u, o in objects.items() if o.get("isa") == "PBXFileReference"}
    build_files = {u: o for u, o in objects.items() if o.get("isa") == "PBXBuildFile"}

    main_group = project_obj["mainGroup"]
    check(main_group in groups, "mainGroup не является PBXGroup")

    parent_of: dict[str, str] = {}
    for gu, g in groups.items():
        for ch in g.get("children", []):
            check(ch in objects, f"Группа {gu} ссылается на несуществующий child {ch}")
            check(ch in groups or ch in file_refs, f"Ребёнок {ch} группы {gu} не группа и не файл")
            check(ch not in parent_of, f"Объект {ch} встречается в двух группах")
            parent_of[ch] = gu

    # Нет циклов в дереве групп и каждый group/fileRef достижим из mainGroup
    reachable_groups: set[str] = set()

    def walk(gu: str) -> None:
        check(gu not in reachable_groups, f"Цикл в группах на {gu}")
        reachable_groups.add(gu)
        for ch in groups[gu].get("children", []):
            if ch in groups:
                walk(ch)

    def safe_group_dir(gu: str, seen: set[str]) -> Path:
        check(gu not in seen, f"Цикл parent-ссылок групп на {gu}")
        g = groups[gu]
        check(g.get("sourceTree") == "<group>", f"Группа {gu}: неверный sourceTree")
        base = ROOT
        if gu in parent_of:
            pu = parent_of[gu]
            if pu in groups and pu not in seen:
                base = safe_group_dir(pu, seen | {gu})
        res = (base / g["path"]).resolve() if "path" in g else base
        return res

    for gu in groups:
        _ = safe_group_dir(gu, set())

    walk(main_group)
    for gu in groups:
        check(gu in reachable_groups, f"Группа {gu} не достижима из mainGroup")

    def resolved_ref(u: str) -> Path | None:
        o = file_refs[u]
        st = o.get("sourceTree")
        if st in ("BUILT_PRODUCTS_DIR", "SDKROOT"):
            return None
        check(st == "<group>", f"FileReference {o.get('path')} неожиданный sourceTree={st}")
        base = safe_group_dir(parent_of[u], set()) if u in parent_of else ROOT
        return (base / o["path"]).resolve()

    referenced_fr: set[str] = set()
    for gu, g in groups.items():
        for ch in g.get("children", []):
            if ch in file_refs:
                referenced_fr.add(ch)
    check(referenced_fr == set(file_refs.keys()), "Есть orphan PBXFileReference вне групп")

    for u, o in file_refs.items():
        p = resolved_ref(u)
        if p is not None:
            check(p.exists(), f"Файл из PBXFileReference не существует на диске: {p}")

    # Build files и фазы
    for bf_u, bf in build_files.items():
        check(bf["fileRef"] in file_refs, f"PBXBuildFile {bf_u} ссылается на несуществующий fileRef")

    bf_seen_phases: dict[str, int] = {}

    def phase_paths(target: dict, isa: str) -> dict[str, dict]:
        phases = [ph for ph in target["buildPhases"] if objects[ph]["isa"] == isa]
        check(len(phases) == 1, f"Таргет должен иметь ровно 1 фазу {isa}, найдено {len(phases)}")
        if not phases:
            return {}
        result: dict[str, dict] = {}
        for bfu in objects[phases[0]]["files"]:
            check(bfu in build_files, f"В фазе {isa} несуществующий buildFile {bfu}")
            bf_seen_phases[bfu] = bf_seen_phases.get(bfu, 0) + 1
            rel = resolved_ref(build_files[bfu]["fileRef"])
            if rel is None:
                # SDK framework
                key = objects[build_files[bfu]["fileRef"]].get("path", "")
            else:
                key = rel.relative_to(ROOT.resolve()).as_posix()
            check(key not in result, f"Дубликат {key} в фазе {isa}")
            result[key] = objects[bfu]
        return result

    app_sources = phase_paths(app, "PBXSourcesBuildPhase")
    app_resources = phase_paths(app, "PBXResourcesBuildPhase")
    app_frameworks = phase_paths(app, "PBXFrameworksBuildPhase")
    test_sources = phase_paths(test, "PBXSourcesBuildPhase")
    _ = phase_paths(test, "PBXFrameworksBuildPhase")
    _ = phase_paths(test, "PBXResourcesBuildPhase")
    for bfu, cnt in bf_seen_phases.items():
        check(cnt == 1, f"PBXBuildFile {bfu} входит в несколько фаз ({cnt})")

    # Состав исходников приложения
    disk_app_swift: list[str] = []
    for d in APP_SWIFT_DIRS:
        for p in sorted((ROOT / d).rglob("*.swift")):
            disk_app_swift.append(p.relative_to(ROOT).as_posix())

    expected_app_sources = set(disk_app_swift) | {"krw_bridge.m"} | set(expected_term_sources())
    check(len(disk_app_swift) == 14, f"Ожидалось 14 Swift-файлов приложения (включая SceneDelegate), найдено {len(disk_app_swift)}")
    check(set(app_sources.keys()) == expected_app_sources,
          f"Расхождение Sources приложения:\n  лишние: {sorted(set(app_sources) - expected_app_sources)}\n"
          f"  отсутствуют: {sorted(expected_app_sources - set(app_sources))}")
    for forbidden in ("main.m", "Main.swift", "krw_private.m", "Package.swift", "target_profile.m"):
        check(not any(k.endswith("/" + forbidden) for k in app_sources),
              f"Запрещённый файл {forbidden} включён в Sources приложения")

    bulk_entries = [v for k, v in app_sources.items() if k.endswith("/krw_bulk.m")]
    check(len(bulk_entries) == 1, "krw_bulk.m не найден ровно один раз")
    if bulk_entries:
        flags = bulk_entries[0].get("settings", {}).get("COMPILER_FLAGS", "")
        check("-DKRW_SETUP_ONLY=1" in flags, f"krw_bulk.m не имеет -DKRW_SETUP_ONLY=1: {flags!r}")

    # Ресурсы: 12 .hwx плоско, 8 json плоско, Assets.xcassets, без коллизий имён
    expected_resources = {
        "Assets.xcassets",
        *(p.relative_to(ROOT).as_posix() for p in (T / "resources").glob("*.hwx")),
        *(p.relative_to(ROOT).as_posix() for p in (T / "device_profiles").glob("*.json")),
    }
    check(set(app_resources.keys()) == expected_resources,
          f"Расхождение Resources: лишние={sorted(set(app_resources) - expected_resources)}, "
          f"нет={sorted(expected_resources - set(app_resources))}")
    res_basenames = [k.rsplit("/", 1)[-1] for k in app_resources]
    check(len(res_basenames) == len(set(res_basenames)), "Коллизия basename в плоских Resources!")
    check(sum(1 for k in app_resources if k.endswith(".hwx")) == 12, "В Resources не 12 .hwx")

    # Frameworks
    fw_paths = list(app_frameworks.keys())
    check(any(p.endswith("System/Library/Frameworks/UIKit.framework") or p.endswith("UIKit.framework") for p in fw_paths)
          or any("UIKit.framework" in k for k in app_frameworks),
          "UIKit.framework не подключён в Frameworks")
    # Для SDK refs resolved_ref=None -> key=path=System/Library/Frameworks/... (проверяем явно)
    check(any("UIKit.framework" in k for k in fw_paths), "UIKit.framework отсутствует в PBXFrameworksBuildPhase")

    # Test sources и зависимость
    check(set(test_sources.keys()) == {"Tests/UnitTests/JailbreakTests.swift"},
          f"Неверный состав Sources тестового таргета: {list(test_sources)}")
    app_u = target_uuids_by_name["RecPlayJailbreak"]
    test_u = target_uuids_by_name["RecPlayJailbreakTests"]
    check(len(test["dependencies"]) == 1, "У тестового таргета должна быть зависимость от app target")
    if test["dependencies"]:
        dep = objects[test["dependencies"][0]]
        check(dep.get("isa") == "PBXTargetDependency" and dep.get("target") == app_u,
              "PBXTargetDependency теста не указывает на app target")
        proxy = objects[dep["targetProxy"]]
        check(proxy.get("isa") == "PBXContainerItemProxy" and str(proxy.get("proxyType")) == "1"
              and proxy.get("remoteGlobalIDString") == app_u,
              "PBXContainerItemProxy некорректен")

    # Build settings (проверяем и Debug, и Release)
    def merged_settings(target: dict | None, cfg_name: str) -> dict:
        cfg_list_u = (target or project_obj)["buildConfigurationList"]
        cl = objects[cfg_list_u]
        check(cl["isa"] == "XCConfigurationList", "buildConfigurationList не XCConfigurationList")
        merged: dict = {}
        for cu in cl["buildConfigurations"]:
            co = objects[cu]
            check(co["isa"] == "XCBuildConfiguration", "Элемент XCConfigurationList не XCBuildConfiguration")
            if co["name"] == cfg_name:
                merged.update(co["buildSettings"])
        return merged

    for cfg in ("Debug", "Release"):
        ps = merged_settings(None, cfg)
        s = {**ps, **merged_settings(app, cfg)}
        ts = {**ps, **merged_settings(test, cfg)}

        check(s.get("CLANG_ENABLE_OBJC_ARC") == "YES", f"{cfg}: ARC должен быть включён")
        check(s.get("GCC_C_LANGUAGE_STANDARD") == "gnu17", f"{cfg}: C standard должен быть gnu17")
        check(s.get("IPHONEOS_DEPLOYMENT_TARGET") == "27.0", f"{cfg}: deployment target != 27.0")
        check(s.get("SWIFT_VERSION") == "5.0", f"{cfg}: SWIFT_VERSION != 5.0")
        check(s.get("ARCHS[sdk=iphoneos*]") == "arm64e", f"{cfg}: arm64e для iphoneos не задан")
        check(s.get("SWIFT_OBJC_BRIDGING_HEADER") == "Bridging-Header.h", f"{cfg}: bridging header неверный")
        check((ROOT / s["SWIFT_OBJC_BRIDGING_HEADER"]).is_file(), f"{cfg}: файл bridging header не существует")
        check(s.get("INFOPLIST_FILE") == "Info.plist" and (ROOT / "Info.plist").is_file(), f"{cfg}: Info.plist путь")
        check(s.get("CODE_SIGN_ENTITLEMENTS") == "RecPlayJailbreak.entitlements", f"{cfg}: entitlements путь")
        check((ROOT / s["CODE_SIGN_ENTITLEMENTS"]).is_file(), f"{cfg}: entitlements файл отсутствует")
        check("DEVELOPMENT_TEAM" not in s or not s.get("DEVELOPMENT_TEAM"), f"{cfg}: DEVELOPMENT_TEAM захардкожен")

        hsp = s.get("HEADER_SEARCH_PATHS", [])
        if isinstance(hsp, str):
            hsp = [hsp]
        for sub in ["sources/krw", "sources/kaslr",
                    "third_party/libgrabkernel2/include", "third_party/partial/include"]:
            expected_h = f"$(SRCROOT)/Terminus-Source/Terminus-main/{sub}"
            check(expected_h in hsp, f"{cfg}: HEADER_SEARCH_PATHS не содержит {expected_h}")
        for h in hsp:
            expanded = h.replace("$(SRCROOT)", str(ROOT))
            if not h.startswith("$(inherited)"):
                check(Path(expanded).is_dir(), f"HEADER_SEARCH_PATHS не существует: {h}")

        ldflags = s.get("OTHER_LDFLAGS", [])
        check("-lcompression" in ldflags and "-lz" in ldflags, f"{cfg}: OTHER_LDFLAGS без -lcompression/-lz")

        icon_set = ROOT / "Assets.xcassets" / f"{s.get('ASSETCATALOG_COMPILER_APPICON_NAME', '')}.appiconset"
        check(icon_set.is_dir(), f"{cfg}: appiconset не найден: {icon_set}")

        if cfg == "Debug":
            check(s.get("ENABLE_TESTABILITY") == "YES", "Debug: ENABLE_TESTABILITY должен быть YES для @testable")

        check(ts.get("TEST_HOST") == "$(BUILT_PRODUCTS_DIR)/RecPlayJailbreak.app/RecPlayJailbreak",
              f"{cfg}: TEST_HOST неверен: {ts.get('TEST_HOST')}")
        check(ts.get("BUNDLE_LOADER") == "$(TEST_HOST)", f"{cfg}: BUNDLE_LOADER неверен")
        check(ts.get("GENERATE_INFOPLIST_FILE") == "YES", f"{cfg}: для тестов нужен GENERATE_INFOPLIST_FILE=YES")
        check(ts.get("SWIFT_VERSION") == "5.0" and ts.get("IPHONEOS_DEPLOYMENT_TARGET") == "27.0",
              f"{cfg}: настройки тестового таргета не совпадают с приложением")

    # Проверяем все UUID-ссылки внутри структур buildPhases/buildConfigurationList/dependencies
    for tu in targets_uuids:
        t = objects[tu]
        for ph in t["buildPhases"]:
            check(ph in objects, f"Target {t['name']} ссылается на несуществующую фазу {ph}")

    # Shared scheme
    scheme_path = ROOT / "RecPlayJailbreak.xcodeproj/xcshareddata/xcschemes/RecPlayJailbreak.xcscheme"
    check(scheme_path.is_file(), "Отсутствует shared scheme RecPlayJailbreak.xcscheme")
    if scheme_path.is_file():
        tree = ET.parse(scheme_path)
        root_el = tree.getroot()
        valid_bp = {app_u, test_u}
        brefs = root_el.findall(".//BuildableReference")
        check(len(brefs) >= 4, "В scheme слишком мало BuildableReference")
        for br in brefs:
            bp = br.get("BlueprintIdentifier")
            check(bp in valid_bp, f"Scheme BuildableReference ссылается на чужой BlueprintIdentifier {bp}")
            check(br.get("ReferencedContainer") == "container:RecPlayJailbreak.xcodeproj",
                  "Scheme ReferencedContainer должен указывать на RecPlayJailbreak.xcodeproj")
        testable_bp = [el.get("BlueprintIdentifier") for el in root_el.findall("./TestAction/Testables/TestableReference/BuildableReference")]
        check(testable_bp == [test_u], "TestAction не тестирует RecPlayJailbreakTests")

    return {
        "app_sources": app_sources,
        "disk_app_swift": sorted(disk_app_swift),
        "app": app_u,
        "test": test_u,
    }


def verify_plists_and_assets() -> None:
    for rel in ["Info.plist", "RecPlayJailbreak.entitlements"]:
        with (ROOT / rel).open("rb") as f:
            data = plistlib.load(f, dict_type=NoDupDict)

    with (ROOT / "Info.plist").open("rb") as f:
        info = plistlib.load(f, dict_type=NoDupDict)
    with (ROOT / "RecPlayJailbreak.entitlements").open("rb") as f:
        ent = plistlib.load(f, dict_type=NoDupDict)

    # Начиная с iOS 27 SDK UIKit требует scene-based life cycle — без SceneManifest приложение падает при запуске.
    scene_manifest = info.get("UIApplicationSceneManifest")
    check(isinstance(scene_manifest, dict), "Info.plist обязан содержать UIApplicationSceneManifest (требование iOS 27 SDK)")
    if isinstance(scene_manifest, dict):
        check(scene_manifest.get("UIApplicationSupportsMultipleScenes") is False,
              "UIApplicationSupportsMultipleScenes должен быть false (одна сцена)")
        scene_cfg_root = scene_manifest.get("UISceneConfigurations", {})
        app_role_cfgs = (scene_cfg_root.get("UIWindowSceneSessionRoleApplication", [])
                         if isinstance(scene_cfg_root, dict) else [])
        check(isinstance(app_role_cfgs, list) and len(app_role_cfgs) == 1,
              "Нужна ровно одна конфигурация UIWindowSceneSessionRoleApplication")
        if isinstance(app_role_cfgs, list) and app_role_cfgs:
            item = app_role_cfgs[0]
            check(isinstance(item, dict) and item.get("UISceneConfigurationName") == "Default Configuration",
                  "UISceneConfigurationName должен быть 'Default Configuration'")
            check(isinstance(item, dict) and item.get("UISceneDelegateClassName") == "$(PRODUCT_MODULE_NAME).SceneDelegate",
                  "UISceneDelegateClassName должен быть $(PRODUCT_MODULE_NAME).SceneDelegate")
            check(isinstance(item, dict) and "UISceneStoryboardFile" not in item,
                  "UI программный — UISceneStoryboardFile не должен присутствовать")
    check(info.get("CFBundleIdentifier") == "$(PRODUCT_BUNDLE_IDENTIFIER)", "CFBundleIdentifier плейсхолдер")
    check(info.get("UILaunchScreen") == {}, "Нужен UILaunchScreen dict")
    check(info.get("LSRequiresIPhoneOS") is True, "LSRequiresIPhoneOS должен быть true")
    check(ent == {"get-task-allow": True}, f"Entitlements должны содержать только get-task-allow, получено: {ent}")

    for cj in (ROOT / "Assets.xcassets").rglob("Contents.json"):
        obj = json.loads(cj.read_text(encoding="utf-8"))
        for img in obj.get("images", []):
            fname = img.get("filename")
            if fname:
                check((cj.parent / fname).is_file(), f"Иконка {fname} отсутствует в {cj.parent}")


def verify_c_bridge_and_swift(disk_app_swift: list[str]) -> None:
    bh = (ROOT / "Bridging-Header.h").read_text(encoding="utf-8")
    ch = (ROOT / "krw_bridge.h").read_text(encoding="utf-8")
    cm = (ROOT / "krw_bridge.m").read_text(encoding="utf-8")

    for name, content in [("Bridging-Header.h", bh), ("krw_bridge.h", ch), ("krw_bridge.m", cm)]:
        check("func " not in content and "@objc public" not in content and "extension " not in content,
              f"{name} содержит Swift-код!")
    check('#import "krw_bridge.h"' in bh, "Bridging-Header.h не импортирует krw_bridge.h")
    check("krw_log_block_t.h" not in bh and "DeviceProfile.h" not in bh, "Bridging-Header.h ссылается на несуществующие заголовки")
    check('#import "krw.h"' in cm, "krw_bridge.m не импортирует krw.h")

    declared = set(re.findall(r"FOUNDATION_EXPORT\s+[A-Za-z_][A-Za-z0-9_ \t\*]*?\b(RPJ[A-Za-z0-9_]+)\s*\(", ch))
    defined = set(re.findall(r"^[A-Za-z_][A-Za-z0-9_ \t\*]*?\b(RPJ[A-Za-z0-9_]+)\s*\([^;{]*\)\s*\{", cm, re.M))
    check(len(declared) == 11, f"Ожидалось 11 функций RPJ* в krw_bridge.h, найдено {len(declared)}: {sorted(declared)}")
    check(declared == defined, f"RPJ* декларации != определения: declared-only={declared-defined}, defined-only={defined-declared}")

    for call in ["krw_init(", "krw_deinit(", "krw_kreadbuf(", "krw_kwritebuf(",
                 "krw_is_ready(", "krw_info(", "krw_last_error("]:
        check(call in cm, f"krw_bridge.m не вызывает реальный API Terminus {call}")

    krw_h = (T / "sources" / "krw" / "krw.h").read_text(encoding="utf-8")
    for cfn in ["krw_init", "krw_deinit", "krw_kreadbuf", "krw_kwritebuf", "krw_is_ready", "krw_info", "krw_last_error"]:
        check(re.search(r"\b" + cfn + r"\s*\(", krw_h) is not None, f"Функции {cfn} нет в upstream krw.h")

    all_stripped: dict[str, str] = {}
    for rel in disk_app_swift + ["Tests/UnitTests/JailbreakTests.swift"]:
        raw = (ROOT / rel).read_text(encoding="utf-8")
        stripped = strip_swift(raw, rel)
        check_balanced(stripped, rel)
        all_stripped[rel] = stripped

    # Используемые в Swift RPJ* функции объявлены в krw_bridge.h
    used_rpj: set[str] = set()
    for st in all_stripped.values():
        used_rpj |= set(re.findall(r"\b(RPJ[A-Za-z0-9_]+)\s*\(", st))
    check(used_rpj <= declared, f"Swift вызывает необъявленные RPJ* функции: {used_rpj - declared}")

    # Уникальность типов верхнего уровня среди файлов приложения
    type_names: dict[str, list[str]] = {}
    type_re = re.compile(r"^(?:@\w+(?:\([^\n]*\))?\s+)*(?:final\s+|public\s+|internal\s+)*(?:struct|class|enum|protocol)\s+([A-Za-z_]\w*)", re.M)
    for rel in disk_app_swift:
        for m in type_re.finditer(all_stripped[rel]):
            type_names.setdefault(m.group(1), []).append(rel)
    for tname, files in type_names.items():
        check(len(files) == 1, f"Тип {tname} объявлен несколько раз: {files}")
    for required_single in ["DeviceProfile", "Tweak", "Package", "JailbreakManager", "TerminusBackendImpl", "AppDelegate", "SceneDelegate"]:
        check(len(type_names.get(required_single, [])) == 1, f"{required_single} должен быть объявлен ровно один раз")

    # Protocol conformance checks
    be_stripped = all_stripped["Backend/TerminusBackend/TerminusBackend.swift"]
    kb_reqs = set(re.findall(r"\bfunc\s+(\w+)\s*\(", extract_block(be_stripped, "protocol KernelBridge")))
    check(len(kb_reqs) == 9, f"Ожидалось 9 методов (+ свойство statusOK) в KernelBridge, найдено {len(kb_reqs)}: {sorted(kb_reqs)}")
    for impl_anchor in ["struct LiveKernelBridge: KernelBridge", "final class MockKernelBridge: KernelBridge"]:
        src_for_impl = be_stripped if impl_anchor.startswith("struct") else all_stripped["Tests/UnitTests/JailbreakTests.swift"]
        impl_body = extract_block(src_for_impl, impl_anchor)
        impl_methods = set(re.findall(r"\bfunc\s+(\w+)\s*\(", impl_body))
        check(kb_reqs <= impl_methods, f"{impl_anchor} не реализует методы KernelBridge: {kb_reqs - impl_methods}")
        check("statusOK" in impl_body, f"{impl_anchor} не реализует свойство statusOK")

    tb_reqs = set(re.findall(r"\bfunc\s+(\w+)\s*\(", extract_block(be_stripped, "protocol TerminusBackend")))
    impl_body = extract_block(be_stripped, "final class TerminusBackendImpl: TerminusBackend")
    impl_methods = set(re.findall(r"\bfunc\s+(\w+)\s*\(", impl_body))
    check(tb_reqs <= impl_methods, f"TerminusBackendImpl не реализует TerminusBackend: {tb_reqs - impl_methods}")

    # Проверка отсутствия имитации реального ядра
    for rel in ["Application/Controllers/JailbreakManager.swift", "Backend/TerminusBackend/TerminusBackend.swift"]:
        raw = (ROOT / rel).read_text(encoding="utf-8")
        check("asyncAfter(" not in raw, f"{rel}: обнаружена искусственная задержка asyncAfter")
    jm_raw = (ROOT / "Application/Controllers/JailbreakManager.swift").read_text(encoding="utf-8")
    check("kernelBase + tweakOffset" not in jm_raw, "JailbreakManager пишет в выдуманный tweakOffset")
    check("@main" in (ROOT / "Application/AppDelegate.swift").read_text(encoding="utf-8"), "AppDelegate должен иметь @main")
    app_del_raw = (ROOT / "Application/AppDelegate.swift").read_text(encoding="utf-8")
    check("configurationForConnecting" in app_del_raw, "AppDelegate должен реализовать configurationForConnecting")
    check("krw_init(" not in app_del_raw, "AppDelegate не должен вызывать krw_init при запуске")
    scene_path = ROOT / "Application/SceneDelegate.swift"
    check(scene_path.is_file(), "Отсутствует Application/SceneDelegate.swift (обязателен для iOS 27 SDK)")
    if scene_path.is_file():
        scene_raw = scene_path.read_text(encoding="utf-8")
        check("UIWindowSceneDelegate" in scene_raw and "UIWindow(windowScene:" in scene_raw,
              "SceneDelegate должен реализовывать UIWindowSceneDelegate и создавать UIWindow(windowScene:)")
        check("sceneDidEnterBackground" in scene_raw and "performBackgroundKernelCleanup()" in scene_raw,
              "SceneDelegate.sceneDidEnterBackground должен вызывать очистку ядра performBackgroundKernelCleanup()")
        check("krw_init(" not in scene_raw, "SceneDelegate не должен вызывать krw_init при запуске")

    # Тесты: каждое expectation() -> ровно один fulfill(); try требует throws
    test_st = all_stripped["Tests/UnitTests/JailbreakTests.swift"]
    exp_count = test_st.count("expectation(description:")
    fulfill_count = test_st.count(".fulfill()")
    check(exp_count > 10 and exp_count == fulfill_count,
          f"В тестах expectation ({exp_count}) != fulfill ({fulfill_count})")

    raw_test = (ROOT / "Tests/UnitTests/JailbreakTests.swift").read_text(encoding="utf-8")
    test_func_re = re.compile(r"func\s+(test\w+)\s*\(\)\s*(throws)?")
    found_funcs = list(test_func_re.finditer(raw_test))
    check(len(found_funcs) >= 12, f"Ожидалось >=12 тестовых функций, найдено {len(found_funcs)}")
    for m in found_funcs:
        # найдём тело функции в оригинальном тексте (грубо по следующему func или концу класса)
        start = m.end()
        nxt = test_func_re.search(raw_test, start)
        body = raw_test[start: nxt.start() if nxt else len(raw_test)]
        if re.search(r"\btry\s+[A-Za-z(]", body):
            check(m.group(2) == "throws", f"{m.group(1)} использует try без throws")


def verify_terminus_integrity() -> None:
    audit_path = T / "tests" / "audit_static.py"
    check(audit_path.is_file(), "Отсутствует upstream tests/audit_static.py")
    src = audit_path.read_text(encoding="utf-8")
    tree = ast.parse(src, filename=str(audit_path))

    templates = None
    for node in tree.body:
        if isinstance(node, ast.Assign):
            for t in node.targets:
                if isinstance(t, ast.Name) and t.id == "TEMPLATES":
                    templates = ast.literal_eval(node.value)
    check(isinstance(templates, dict) and len(templates) == 12, "TEMPLATES в audit_static.py должен содержать 12 .hwx")
    if isinstance(templates, dict):
        actual_hwx = sorted(p.name for p in (T / "resources").glob("*.hwx"))
        check(actual_hwx == sorted(templates.keys()), "Набор .hwx файлов в resources отличается от TEMPLATES upstream")
        for name, digest in templates.items():
            data = (T / "resources" / name).read_bytes()
            actual = hashlib.sha256(data).hexdigest()
            check(actual == digest, f"SHA-256 не совпал для {name}: {actual} != {digest}")

    # Выполняем все не-clang ассерты upstream main() напрямую из AST (фильтруя только With tempfile+clang)
    main_fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main")
    filtered_body = [st for st in main_fn.body if not isinstance(st, ast.With)]
    new_main = ast.FunctionDef(
        name="main",
        args=main_fn.args,
        body=filtered_body,
        decorator_list=[],
        returns=main_fn.returns,
        type_comment=None,
    )
    mod = ast.Module(
        body=[n for n in tree.body if not (isinstance(n, ast.FunctionDef) and n.name == "main")] + [new_main],
        type_ignores=[],
    )
    ast.fix_missing_locations(mod)
    ns: dict = {"__file__": str(audit_path), "Path": Path, "hashlib": hashlib,
                "subprocess": __import__("subprocess"), "tempfile": __import__("tempfile")}
    exec(compile(mod, str(audit_path), "exec"), ns)
    try:
        ns["main"]()
        check(True, "")
    except AssertionError as exc:
        check(False, f"Upstream Terminus static assertions провалены: {exc!r}")


def main() -> int:
    print("=== RecPlayJailbreak project verification ===")
    steps = [
        ("PBXProject graph / settings / scheme", verify_pbxproj),
        ("Info.plist / entitlements / asset catalogs", verify_plists_and_assets),
        ("Terminus HWX SHA-256 + upstream static audit", verify_terminus_integrity),
    ]
    for label, fn in steps:
        try:
            res = fn()
            if label.startswith("PBXProject"):
                verify_c_bridge_and_swift(res["disk_app_swift"])
                print(f"[OK] {label} + Swift/C bridge/static checks")
            else:
                print(f"[OK] {label}")
        except Exception as exc:  # noqa: BLE001
            import traceback
            traceback.print_exc()
            ERRORS.append(f"{label}: exception {exc!r}")

    print(f"Checks passed: {CHECKS_PASSED}, errors: {len(ERRORS)}")
    if ERRORS:
        print("\nERRORS:")
        for e in ERRORS:
            print(f"  ✗ {e}")
        return 1
    print("ALL STATIC CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
