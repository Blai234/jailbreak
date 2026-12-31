#!/usr/bin/env python3
"""
Детерминированный генератор RecPlayJailbreak.xcodeproj/project.pbxproj и shared scheme.

Все UUID выводятся из SHA-256 логического ключа объекта, поэтому повторный запуск
даёт байт-в-байт одинаковый проект.

Конфигурация соответствует upstream Terminus.xcodeproj / demo/Demo.xcodeproj:
- 17 исходников Terminus (.m/.c) + krw_bridge.m + 14 Swift-файлов приложения (включая SceneDelegate для iOS 27);
- krw_bulk.m компилируется с -DKRW_SETUP_ONLY=1;
- upstream src/main.m НЕ включается (в приложении свой @main AppDelegate);
- 12 шаблонов .hwx и 8 JSON device_profiles копируются плоско в Resources;
- OTHER_LDFLAGS: -lcompression, -lz; CLANG_ENABLE_OBJC_ARC = YES; C std gnu17;
- arm64e только для физических устройств (ARCHS[sdk=iphoneos*]), Simulator
  использует стандартные архитектуры — юнит-тесты реально запускаются на Simulator.

Запуск из корня проекта: python3 scripts/generate_xcodeproj.py
"""

from __future__ import annotations

import hashlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJ_DIR = ROOT / "RecPlayJailbreak.xcodeproj"
SCHEME_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"
T = "Terminus-Source/Terminus-main"

_COMMENTS: dict[str, str] = {}


def uid(key: str) -> str:
    return hashlib.sha256(("recplay-jb-v2:" + key).encode("utf-8")).hexdigest()[:24].upper()


class Ref(str):
    """UUID-ссылка на другой PBX-объект (с комментарием /* label */)."""

    def __new__(cls, value: str, label: str = "") -> "Ref":
        if label:
            _COMMENTS[value] = label
        return super().__new__(cls, value)


def ref(key: str, label: str = "") -> Ref:
    return Ref(uid(key), label)


_PLAIN_RE = re.compile(r"^[A-Za-z0-9_.]+$")


def _quote(s: str) -> str:
    if _PLAIN_RE.match(s):
        return s
    escaped = s.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def render_value(value, indent: int) -> str:
    """indent — уровень, на котором находится ключ, равный этому value."""
    pad = "\t" * indent
    child_pad = "\t" * (indent + 1)
    if isinstance(value, Ref):
        u = str(value)
        label = _COMMENTS.get(u)
        return f"{u} /* {label} */" if label else u
    if isinstance(value, bool):
        return "YES" if value else "NO"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, str):
        return _quote(value)
    if isinstance(value, list):
        if not value:
            return "(\n" + pad + ")"
        items = [f"{child_pad}{render_value(v, indent + 1)}," for v in value]
        return "(\n" + "\n".join(items) + "\n" + pad + ")"
    if isinstance(value, dict):
        if not value:
            return "{\n" + pad + "}"
        lines = ["{"]
        for k, v in value.items():
            key_str = k if _PLAIN_RE.match(k) else _quote(k)
            lines.append(f"{child_pad}{key_str} = {render_value(v, indent + 1)};")
        lines.append(pad + "}")
        return "\n".join(lines)
    raise TypeError(f"Unsupported pbxproj value: {type(value)!r} {value!r}")


def serialize_object(obj: dict) -> str:
    # Внутри объекта (вложенного на 2 таба) поля лежат на 3 табах
    lines = ["{"]
    for k, v in obj.items():
        key_str = k if _PLAIN_RE.match(k) else _quote(k)
        lines.append(f"\t\t\t{key_str} = {render_value(v, 3)};")
    lines.append("\t\t}")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Списки файлов проекта
# ---------------------------------------------------------------------------

APP_SWIFT_FILES = [
    "Application/AppDelegate.swift",
    "Application/SceneDelegate.swift",
    "Application/Controllers/JailbreakManager.swift",
    "Application/Controllers/MainController.swift",
    "Application/Diagnostics/Diagnostics.swift",
    "Application/UI/DeviceInfoCard.swift",
    "Application/UI/JailbreakStatusView.swift",
    "Backend/SystemManager/SystemManager.swift",
    "Backend/TerminusBackend/TerminusBackend.swift",
    "Bootstrap/BootstrapManager/BootstrapManager.swift",
    "Compatibility/DeviceProfiles/DeviceProfile.swift",
    "Packages/PackageManager/PackageModel.swift",
    "Security/TrustManager/TrustManager.swift",
    "Tweaks/InjectionFramework/Tweak.swift",
]

TERMINUS_KRW_M = [
    "krw.m",
    "krw_ane_read.m",
    "krw_ane_write.m",
    "krw_socket.m",
    "krw_bulk.m",
    "krw_util.m",
    "hwx_layout.m",
    "krw_api.m",
    "transport.m",
    "target.m",
]
TERMINUS_KASLR_C = ["kaslr_slide.c", "kernel_layout.c", "leak.c"]
LIBGRABKERNEL_M = ["appledb.m", "grabkernel.m", "utils.m"]
PARTIAL_M = ["partial.m"]

TERMINUS_COMPILE_FILES = (
    [f"{T}/sources/krw/{n}" for n in TERMINUS_KRW_M]
    + [f"{T}/sources/kaslr/{n}" for n in TERMINUS_KASLR_C]
    + [f"{T}/third_party/libgrabkernel2/src/{n}" for n in LIBGRABKERNEL_M]
    + [f"{T}/third_party/partial/src/{n}" for n in PARTIAL_M]
)
assert len(TERMINUS_COMPILE_FILES) == 17

BRIDGING_AND_CONFIG = [
    "Bridging-Header.h",
    "krw_bridge.h",
    "krw_bridge.m",
    "Info.plist",
    "RecPlayJailbreak.entitlements",
]

TEST_SWIFT_FILES = ["Tests/UnitTests/JailbreakTests.swift"]
HWX_RESOURCES = sorted(f"{T}/resources/{p.name}" for p in (ROOT / T / "resources").glob("*.hwx"))
PROFILE_RESOURCES = sorted(f"{T}/device_profiles/{p.name}" for p in (ROOT / T / "device_profiles").glob("*.json"))
assert len(HWX_RESOURCES) == 12, f"Expected 12 .hwx, found {len(HWX_RESOURCES)}"
assert len(PROFILE_RESOURCES) == 8, f"Expected 8 profile JSONs, found {len(PROFILE_RESOURCES)}"

for rel in APP_SWIFT_FILES + TERMINUS_COMPILE_FILES + TEST_SWIFT_FILES + HWX_RESOURCES + PROFILE_RESOURCES + BRIDGING_AND_CONFIG + ["Assets.xcassets/Contents.json"]:
    assert (ROOT / rel).is_file(), f"Missing file referenced by Xcode project: {rel}"


# ---------------------------------------------------------------------------
# Хранилища PBX-объектов
# ---------------------------------------------------------------------------

bfiles: dict[str, dict] = {}
file_refs: dict[str, dict] = {}
groups: dict[str, dict] = {}
phases: list[tuple[str, dict, str]] = []


def file_ref_key(rel: str) -> str:
    return "fileref:" + rel


def file_ref_uuid(rel: str) -> str:
    return uid(file_ref_key(rel))


def ensure_file_ref(rel: str) -> str:
    key = file_ref_key(rel)
    if key not in file_refs:
        name = rel.rsplit("/", 1)[-1]
        kind = {
            ".swift": "sourcecode.swift",
            ".m": "sourcecode.c.objc",
            ".c": "sourcecode.c.c",
            ".h": "sourcecode.c.h",
            ".plist": "text.plist.xml",
            ".entitlements": "text.plist.entitlements",
            ".json": "text.json",
            ".xcassets": "folder.assetcatalog",
        }.get(rel[rel.rfind("."):], "file")
        if rel.endswith(".hwx"):
            kind = "file"
        file_refs[key] = {
            "isa": "PBXFileReference",
            "lastKnownFileType": kind,
            "path": name,
            "sourceTree": "<group>",
        }
    return uid(key)


def child_ref(rel: str) -> Ref:
    u = ensure_file_ref(rel)
    return Ref(u, rel.rsplit("/", 1)[-1])


def make_group(gkey: str, label: str, path: str | None, child_refs: list[Ref],
               source_tree: str = "<group>") -> Ref:
    u = uid(gkey)
    _COMMENTS[u] = label
    entry: dict = {"isa": "PBXGroup", "children": child_refs}
    if path is not None:
        entry["path"] = path
    entry["sourceTree"] = source_tree
    groups[gkey] = entry
    return Ref(u)


def add_build_file(rel: str, label: str, settings: dict | None = None) -> Ref:
    bkey = "buildfile:" + rel
    buid = uid(bkey)
    _COMMENTS[buid] = label
    obj: dict = {"isa": "PBXBuildFile", "fileRef": ref(file_ref_key(rel), rel.rsplit("/", 1)[-1])}
    if settings:
        obj["settings"] = settings
    bfiles[bkey] = obj
    return Ref(buid)


def build_dir_tree(current: str, label: str) -> Ref:
    swift_in_dir = sorted(r for r in APP_SWIFT_FILES if r.rsplit("/", 1)[0] == current)
    children: list[Ref] = [child_ref(r) for r in swift_in_dir]
    prefix = current + "/"
    subdir_names = sorted({
        r[len(prefix):].split("/")[0]
        for r in APP_SWIFT_FILES
        if r.startswith(prefix) and r[len(prefix):].count("/") >= 1
    })
    for sd in subdir_names:
        child_path = prefix + sd
        children.append(build_dir_tree(child_path, sd))
    return make_group("groupdir:" + current, label, current.rsplit("/", 1)[-1], children)


# --- Собираем дерево групп ---
root_children: list[Ref] = []
top_dirs = sorted({r.split("/")[0] for r in APP_SWIFT_FILES})
for top in top_dirs:
    root_children.append(build_dir_tree(top, top))

for rel in BRIDGING_AND_CONFIG:
    root_children.append(child_ref(rel))
root_children.append(child_ref("Assets.xcassets"))

# Terminus группы: path подгрупп — относительно папки Terminus-Source/Terminus-main
krw_hdrs = sorted(f"sources/krw/{p.name}" for p in (ROOT / T / "sources/krw").glob("*.h"))
kas_hdrs = sorted(f"sources/kaslr/{p.name}" for p in (ROOT / T / "sources/kaslr").glob("*.h"))
krw_grp = make_group("term:krw", "krw", "sources/krw",
                     [child_ref(f"{T}/{r}") for r in sorted(f"sources/krw/{n}" for n in TERMINUS_KRW_M) + krw_hdrs])
kas_grp = make_group("term:kaslr", "kaslr", "sources/kaslr",
                     [child_ref(f"{T}/{r}") for r in sorted(f"sources/kaslr/{n}" for n in TERMINUS_KASLR_C) + kas_hdrs])
lgk_grp = make_group("term:lgk", "libgrabkernel2", "third_party/libgrabkernel2/src",
                     [child_ref(f"{T}/third_party/libgrabkernel2/src/{n}") for n in LIBGRABKERNEL_M])
part_grp = make_group("term:partial", "partial", "third_party/partial/src",
                      [child_ref(f"{T}/third_party/partial/src/{n}") for n in PARTIAL_M])
hwx_grp = make_group("term:hwx", "HWX Templates", "resources", [child_ref(r) for r in HWX_RESOURCES])
prof_grp = make_group("term:profiles", "device_profiles", "device_profiles", [child_ref(r) for r in PROFILE_RESOURCES])

term_group = make_group("group:term", "Terminus", T, [krw_grp, kas_grp, lgk_grp, part_grp, hwx_grp, prof_grp])
root_children.append(term_group)

test_unit_grp = make_group("tests:unit", "UnitTests", "UnitTests", [child_ref(r) for r in TEST_SWIFT_FILES])
tests_group = make_group("tests:root", "Tests", "Tests", [test_unit_grp])
root_children.append(tests_group)

# SDK frameworks
uikit_ref = ref("sdkref:UIKit.framework", "UIKit.framework")
foundation_ref = ref("sdkref:Foundation.framework", "Foundation.framework")
sdk_file_refs = {
    "sdkref:UIKit.framework": {
        "isa": "PBXFileReference",
        "lastKnownFileType": "wrapper.framework",
        "name": "UIKit.framework",
        "path": "System/Library/Frameworks/UIKit.framework",
        "sourceTree": "SDKROOT",
    },
    "sdkref:Foundation.framework": {
        "isa": "PBXFileReference",
        "lastKnownFileType": "wrapper.framework",
        "name": "Foundation.framework",
        "path": "System/Library/Frameworks/Foundation.framework",
        "sourceTree": "SDKROOT",
    },
}

fw_group = make_group("group:Frameworks", "Frameworks", None, [uikit_ref, foundation_ref])
root_children.append(fw_group)

app_product_ref = ref("product:app", "RecPlayJailbreak.app")
test_product_ref = ref("product:tests", "RecPlayJailbreakTests.xctest")
products_group = make_group("group:Products", "Products", None, [app_product_ref, test_product_ref])
root_children.append(products_group)
make_group("group:main", "Main Group", None, root_children)

product_refs_dict = {
    "product:app": {
        "isa": "PBXFileReference",
        "explicitFileType": "wrapper.application",
        "includeInIndex": 0,
        "path": "RecPlayJailbreak.app",
        "sourceTree": "BUILT_PRODUCTS_DIR",
    },
    "product:tests": {
        "isa": "PBXFileReference",
        "explicitFileType": "wrapper.cfbundle",
        "includeInIndex": 0,
        "path": "RecPlayJailbreakTests.xctest",
        "sourceTree": "BUILT_PRODUCTS_DIR",
    },
}

# --- Build files и phases ---
app_source_bfs: list[Ref] = []
for rel in APP_SWIFT_FILES:
    app_source_bfs.append(add_build_file(rel, f"{rel.rsplit('/', 1)[-1]} in Sources"))
app_source_bfs.append(add_build_file("krw_bridge.m", "krw_bridge.m in Sources"))

for rel in TERMINUS_COMPILE_FILES:
    name = rel.rsplit("/", 1)[-1]
    settings = {"COMPILER_FLAGS": "-DKRW_SETUP_ONLY=1"} if name == "krw_bulk.m" else None
    app_source_bfs.append(add_build_file(rel, f"{name} in Sources", settings=settings))

test_source_bfs = [add_build_file(r, f"{r.rsplit('/', 1)[-1]} in Sources") for r in TEST_SWIFT_FILES]

# build file для SDK framework вручную (файл не внутри дерева проекта)
app_fw_bfs: list[Ref] = []
for sdk_key, label in [("sdkref:UIKit.framework", "UIKit.framework in Frameworks"),
                       ("sdkref:Foundation.framework", "Foundation.framework in Frameworks")]:
    buid = uid("buildfile:" + sdk_key)
    _COMMENTS[buid] = label
    bfiles["buildfile:" + sdk_key] = {
        "isa": "PBXBuildFile",
        "fileRef": Ref(uid(sdk_key), label.split(" in ")[0]),
    }
    app_fw_bfs.append(Ref(buid))

resource_bfs = [
    add_build_file(r, f"{r.rsplit('/', 1)[-1]} in Resources")
    for r in ["Assets.xcassets"] + HWX_RESOURCES + PROFILE_RESOURCES
]


def phase(key: str, isa: str, files: list[Ref]) -> Ref:
    u = uid(key)
    label = {"PBXSourcesBuildPhase": "Sources",
             "PBXFrameworksBuildPhase": "Frameworks",
             "PBXResourcesBuildPhase": "Resources"}[isa]
    _COMMENTS[u] = label
    phases.append((key, {
        "isa": isa,
        "buildActionMask": 2147483647,
        "files": files,
        "runOnlyForDeploymentPostprocessing": 0,
    }, label))
    return Ref(u, label)


app_src_ph = phase("phase:app:sources", "PBXSourcesBuildPhase", app_source_bfs)
app_fw_ph = phase("phase:app:frameworks", "PBXFrameworksBuildPhase", app_fw_bfs)
app_res_ph = phase("phase:app:resources", "PBXResourcesBuildPhase", resource_bfs)
test_src_ph = phase("phase:test:sources", "PBXSourcesBuildPhase", test_source_bfs)
test_fw_ph = phase("phase:test:frameworks", "PBXFrameworksBuildPhase", [])
test_res_ph = phase("phase:test:resources", "PBXResourcesBuildPhase", [])

# --- Конфигурации сборки ---
common_debug = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "ARCHS": "$(ARCHS_STANDARD)",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "COPY_PHASE_STRIP": "NO",
    "DEBUG_INFORMATION_FORMAT": "dwarf",
    "ENABLE_TESTABILITY": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "GCC_OPTIMIZATION_LEVEL": "0",
    "IPHONEOS_DEPLOYMENT_TARGET": "27.0",
    "ONLY_ACTIVE_ARCH": "YES",
    "SDKROOT": "iphoneos",
}
common_release = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "ARCHS": "$(ARCHS_STANDARD)",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "COPY_PHASE_STRIP": "YES",
    "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "IPHONEOS_DEPLOYMENT_TARGET": "27.0",
    "SDKROOT": "iphoneos",
    "VALIDATE_PRODUCT": "YES",
}

header_paths = [
    "$(SRCROOT)",
    f"$(SRCROOT)/{T}/sources/krw",
    f"$(SRCROOT)/{T}/sources/kaslr",
    f"$(SRCROOT)/{T}/third_party/libgrabkernel2/include",
    f"$(SRCROOT)/{T}/third_party/partial/include",
]

app_settings = {
    "ARCHS[sdk=iphoneos*]": "arm64e",
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "CODE_SIGN_ENTITLEMENTS": "RecPlayJailbreak.entitlements",
    "CODE_SIGN_IDENTITY": "Apple Development",
    "CODE_SIGN_IDENTITY[sdk=iphonesimulator*]": "-",
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": "2",
    "GENERATE_INFOPLIST_FILE": "NO",
    "HEADER_SEARCH_PATHS": header_paths,
    "INFOPLIST_FILE": "Info.plist",
    "IPHONEOS_DEPLOYMENT_TARGET": "27.0",
    "MARKETING_VERSION": "0.2.0",
    "OTHER_LDFLAGS": ["$(inherited)", "-lcompression", "-lz"],
    "PRODUCT_BUNDLE_IDENTIFIER": "com.recplay.jailbreak",
    "PRODUCT_NAME": "RecPlayJailbreak",
    "PROVISIONING_PROFILE_SPECIFIER": "",
    "SUPPORTS_MACCATALYST": "NO",
    "SWIFT_OBJC_BRIDGING_HEADER": "Bridging-Header.h",
    "SWIFT_STRICT_CONCURRENCY": "minimal",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": "1,2",
}

test_settings = {
    "BUNDLE_LOADER": "$(TEST_HOST)",
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": "1",
    "GENERATE_INFOPLIST_FILE": "YES",
    "IPHONEOS_DEPLOYMENT_TARGET": "27.0",
    "MARKETING_VERSION": "1.0",
    "PRODUCT_BUNDLE_IDENTIFIER": "com.recplay.jailbreak.tests",
    "PRODUCT_NAME": "RecPlayJailbreakTests",
    "SWIFT_STRICT_CONCURRENCY": "minimal",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": "1,2",
    "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/RecPlayJailbreak.app/RecPlayJailbreak",
}

xc_configs: dict[str, tuple[dict, str]] = {}
xc_lists: dict[str, tuple[dict, str]] = {}


def add_config_list(lkey: str, label: str, dsettings: dict, rsettings: dict) -> Ref:
    dk, rk = lkey + ":Debug", lkey + ":Release"
    xc_configs[dk] = ({"isa": "XCBuildConfiguration", "buildSettings": dsettings, "name": "Debug"}, label)
    xc_configs[rk] = ({"isa": "XCBuildConfiguration", "buildSettings": rsettings, "name": "Release"}, label)
    xc_lists[lkey] = ({
        "isa": "XCConfigurationList",
        "buildConfigurations": [ref(dk), ref(rk)],
        "defaultConfigurationIsVisible": 0,
        "defaultConfigurationName": "Release",
    }, label)
    return ref(lkey, label)


proj_cfg_list = add_config_list("cfglist:project", 'Build configuration list for PBXProject "RecPlayJailbreak"',
                               common_debug, common_release)
app_cfg_list = add_config_list("cfglist:app", 'Build configuration list for PBXNativeTarget "RecPlayJailbreak"',
                               app_settings, app_settings)
test_cfg_list = add_config_list("cfglist:test", 'Build configuration list for PBXNativeTarget "RecPlayJailbreakTests"',
                                test_settings, test_settings)

app_target_ref = ref("target:app", "RecPlayJailbreak")
test_target_ref = ref("target:test", "RecPlayJailbreakTests")
proxy_ref = ref("proxy:test->app", "PBXContainerItemProxy")

targets = {
    "target:app": ({
        "isa": "PBXNativeTarget",
        "buildConfigurationList": app_cfg_list,
        "buildPhases": [app_src_ph, app_fw_ph, app_res_ph],
        "buildRules": [],
        "dependencies": [],
        "name": "RecPlayJailbreak",
        "productName": "RecPlayJailbreak",
        "productReference": app_product_ref,
        "productType": "com.apple.product-type.application",
    }, "RecPlayJailbreak"),
    "target:test": ({
        "isa": "PBXNativeTarget",
        "buildConfigurationList": test_cfg_list,
        "buildPhases": [test_src_ph, test_fw_ph, test_res_ph],
        "buildRules": [],
        "dependencies": [ref("targetdep:test->app", "PBXTargetDependency")],
        "name": "RecPlayJailbreakTests",
        "productName": "RecPlayJailbreakTests",
        "productReference": test_product_ref,
        "productType": "com.apple.product-type.bundle.unit-test",
    }, "RecPlayJailbreakTests"),
}

app_target_uuid = str(app_target_ref)
test_target_uuid = str(test_target_ref)
project_uuid = uid("project")
_COMMENTS[project_uuid] = "Project object"
project_obj = {
    "isa": "PBXProject",
    "attributes": {
        "BuildIndependentTargetsInParallel": "1",
        "LastSwiftUpdateCheck": "2720",
        "LastUpgradeCheck": "2720",
        "TargetAttributes": {
            app_target_uuid: {"CreatedOnToolsVersion": "27.0"},
            test_target_uuid: {"CreatedOnToolsVersion": "27.0", "TestTargetID": app_target_uuid},
        },
    },
    "buildConfigurationList": proj_cfg_list,
    "compatibilityVersion": "Xcode 16.0",
    "developmentRegion": "en",
    "hasScannedForEncodings": 0,
    "knownRegions": ["en", "Base"],
    "mainGroup": ref("group:main", "Main Group"),
    "productRefGroup": ref("group:Products", "Products"),
    "projectDirPath": "",
    "projectRoot": "",
    "targets": [app_target_ref, test_target_ref],
}


def main() -> None:
    # Проверяем отсутствие висячих ключей group/file_refs (убедимся, что все ключи dict корректны)
    all_fr = {**file_refs}
    for k, v in sdk_file_refs.items():
        all_fr[k] = v
    for k, v in product_refs_dict.items():
        all_fr[k] = v

    # Группы с явным label — сохраняем label для комментария в дампе
    group_list = [(k, obj, _COMMENTS.get(uid(k), "")) for k, obj in groups.items()]
    file_ref_list = []
    for k, obj in all_fr.items():
        u = uid(k)
        label = _COMMENTS.get(u, obj.get("path") or obj.get("name") or "")
        file_ref_list.append((k, obj, label))
    bfile_list = [(k, obj, _COMMENTS.get(uid(k), "")) for k, obj in bfiles.items()]

    dependency = {
        "targetdep:test->app": ({
            "isa": "PBXTargetDependency",
            "target": app_target_ref,
            "targetProxy": proxy_ref,
        }, None),
        "proxy:test->app": ({
            "isa": "PBXContainerItemProxy",
            "containerPortal": Ref(project_uuid, "Project object"),
            "proxyType": 1,
            "remoteGlobalIDString": app_target_uuid,
            "remoteInfo": "RecPlayJailbreak",
        }, "PBXContainerItemProxy"),
    }

    by_isa: dict[str, list[tuple[str, dict, str | None]]] = {s: [] for s in [
        "PBXBuildFile",
        "PBXContainerItemProxy",
        "PBXFileReference",
        "PBXFrameworksBuildPhase",
        "PBXGroup",
        "PBXNativeTarget",
        "PBXProject",
        "PBXResourcesBuildPhase",
        "PBXSourcesBuildPhase",
        "PBXTargetDependency",
        "XCBuildConfiguration",
        "XCConfigurationList",
    ]}

    for k, obj, label in bfile_list + file_ref_list + group_list + phases:
        by_isa[obj["isa"]].append((k, obj, label))
    for k, (obj, label) in {**targets, **xc_configs, **xc_lists, **dependency}.items():
        by_isa[obj["isa"]].append((k, obj, label))
    by_isa["PBXProject"].append(("project", project_obj, "Project object"))

    # Комментарии к uuid объектов в массивах ссылок должны совпадать с label
    for sec_entries in by_isa.values():
        for k, _, label in sec_entries:
            if label:
                _COMMENTS[uid(k)] = label

    lines = [
        "// !$*UTF8*$!",
        "{",
        "\tarchiveVersion = 1;",
        "\tclasses = {",
        "\t};",
        "\tobjectVersion = 71;",
        "\tobjects = {",
    ]
    for sec, entries in by_isa.items():
        lines.append("")
        lines.append(f"/* Begin {sec} section */")
        for k, obj, label in entries:
            comment = f" /* {label} */" if label else ""
            lines.append(f"\t\t{uid(k)}{comment} = {serialize_object(obj)};")
        lines.append(f"/* End {sec} section */")
    lines += [
        "\t};",
        f"\trootObject = {project_uuid} /* Project object */;",
        "}",
        "",
    ]

    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    SCHEME_DIR.mkdir(parents=True, exist_ok=True)
    (PROJ_DIR / "project.pbxproj").write_text("\n".join(lines), encoding="utf-8")

    (SCHEME_DIR / "RecPlayJailbreak.xcscheme").write_text(build_scheme_xml(), encoding="utf-8")
    print(f"OK: {PROJ_DIR.relative_to(ROOT) / 'project.pbxproj'}")
    print(f"OK: {(SCHEME_DIR / 'RecPlayJailbreak.xcscheme').relative_to(ROOT)}")


def build_scheme_xml() -> str:
    def buildable(buuid: str, bname: str, pname: str, indent: str) -> str:
        return (
            f"{indent}<BuildableReference\n"
            f'{indent}   BuildableIdentifier = "primary"\n'
            f'{indent}   BlueprintIdentifier = "{buuid}"\n'
            f'{indent}   BuildableName = "{bname}"\n'
            f'{indent}   BlueprintName = "{pname}"\n'
            f'{indent}   ReferencedContainer = "container:RecPlayJailbreak.xcodeproj">\n'
            f"{indent}</BuildableReference>"
        )

    app_ref_deep = buildable(app_target_uuid, "RecPlayJailbreak.app", "RecPlayJailbreak", "            ")
    test_ref_deep = buildable(test_target_uuid, "RecPlayJailbreakTests.xctest", "RecPlayJailbreakTests", "            ")
    app_ref_deep8 = buildable(app_target_uuid, "RecPlayJailbreak.app", "RecPlayJailbreak", "         ")

    return f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "2720"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES"
      buildArchitectures = "Automatic">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
{app_ref_deep}
         </BuildActionEntry>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "NO"
            buildForProfiling = "NO"
            buildForArchiving = "NO"
            buildForAnalyzing = "NO">
{test_ref_deep}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES"
      shouldAutocreateTestPlan = "YES">
      <Testables>
         <TestableReference
            skipped = "NO"
            parallelizable = "NO">
{test_ref_deep}
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
{app_ref_deep8}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
{app_ref_deep8}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""


if __name__ == "__main__":
    main()
