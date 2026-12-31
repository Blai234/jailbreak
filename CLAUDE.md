# Agent Instructions for RecPlayJailbreak (FreeMilk, Claude Code, Codex compatible)

These instructions apply to the entire folder. Follow them on every turn.

## 1. What this project is (do NOT rewrite from scratch)
- RecPlayJailbreak 0.2.0 (build 2) is an existing hybrid UIKit iOS application: Swift (`AppDelegate` + `SceneDelegate`, 14 Swift files in app target), Objective-C (`.m`), and C (`.c`) bridged through `Bridging-Header.h` and `krw_bridge.h` / `krw_bridge.m` to the Terminus kernel R/W engine in `Terminus-Source/`.
- NEVER scaffold a new Xcode project over this folder, NEVER replace `RecPlayJailbreak.xcodeproj/project.pbxproj` with a template, NEVER convert the lifecycle to a SwiftUI `@main App`, NEVER add `Package.swift` or `main.m`/`Main.swift`.
- NEVER delete or omit Objective-C `.m` / C `.c` sources, bridging headers, entitlements, `.hwx` models or JSON device profiles from the build target.

## 2. Xcode project selection in FreeMilk (important)
- The ONLY project to build or modify is `RecPlayJailbreak.xcodeproj` located directly in this folder's root (the chat project root).
- Two other `.xcodeproj` bundles exist only as upstream Terminus reference files: `Terminus-Source/Terminus-main/Terminus.xcodeproj` and `Terminus-Source/Terminus-main/demo/Demo.xcodeproj`. NEVER open, build, edit or select them.
- When calling FreeMilk Xcode tools (`xcode_build`, `xcode_project_file`, `xcode_run_command`, `create_device_install_link` or similar), ALWAYS pass these explicitly so auto-detection never picks the wrong project or fails on multiple `.xcodeproj` files:
  - `project`: `"RecPlayJailbreak.xcodeproj"`
  - `scheme`: `"RecPlayJailbreak"`
  - `target`: `"RecPlayJailbreak"`
  - `configuration`: `"Release"` (or `"Debug"` if the user asks for Debug)
- Use `.xcodeproj` only. NEVER create, convert to, or pass a `.xcworkspace` (FreeMilk's signing/install service does not accept `.xcworkspace`).

## 3. Device-only architecture — NO iOS Simulator
- `ARCHS[sdk=iphoneos*] = arm64e` and `IPHONEOS_DEPLOYMENT_TARGET = 27.0` are required. Never relax them to make a simulator build link, and never switch to `arm64` simulator slices.
- NEVER build for, run on, or stream `iphonesimulator` / iOS Simulator for this app. Terminus performs kernel read/write against a physical iPhone kernel and cannot work in a simulator. Simulator preview failures are expected and are NOT bugs to fix by rewriting the engine.
- Compile-only checks must use `iphoneos` SDK and a device destination (`generic/platform=iOS` or `platform=iOS,id=<UDID>`).

## 4. Settings and signing invariants
- Keep `MARKETING_VERSION = 0.2.0` and `CURRENT_PROJECT_VERSION = 2` (valid version and build number are required for install links).
- `PRODUCT_BUNDLE_IDENTIFIER` defaults to `com.recplay.jailbreak`. If Apple reports that this Bundle ID is already registered by another Team, override it with `--bundle-id com.<user-chosen-unique>.recplay` (or `PRODUCT_BUNDLE_IDENTIFIER=<unique>` via `xcodebuild` overrides) — do not hardcode an unrelated ID into `project.pbxproj` permanently unless the user asks.
- `RecPlayJailbreak.entitlements` contains only `get-task-allow = true`. Keep it; it is compatible with free Personal Teams and paid Apple Developer Program teams.
- Signing uses standard Apple Development (`CODE_SIGN_STYLE = Automatic`). Never ask the user for their Apple ID password, 2FA codes, private keys or `.p12` passwords in chat. Let Xcode or macOS Keychain prompt natively on the Mac. Never commit `.mobileprovision`, `.p12`, `.ipa` or certificates into git. Do not push to GitHub or make repositories public without explicit user permission.

## 5. Integrity and compatibility rules
- Before and after any source fix, run from this folder root:
  `python3 -B scripts/verify_project.py`
  Expected result: `Checks passed: 3441, errors: 0` and `ALL STATIC CHECKS PASSED`.
- NEVER edit or delete files under `Terminus-Source/` (its SHA-256 hashes and upstream static audit are verified) and NEVER weaken or edit `scripts/verify_project.py` to hide a failure. Fix real compile errors with minimal targeted edits to our app sources/bridge/settings instead.
- Compatibility policy in `Compatibility/DeviceProfiles/DeviceProfile.swift` is universal for all arm64e iPhones running iOS 27.0–27.2.1 (not only iPhone 14), excludes `24C5037*` builds from Terminus launch, and uses three statuses: `supported`, `requiresVerification`, `unsupported`. Keep `supported` / `requiresVerification` / `unsupported` semantics and universal wording intact.
- Terminus capabilities are honestly limited to kernel R/W and KASLR slide (no `/var/jb` bootstrap, no AMFI bypass/tweak injection; the `/var/jb` check button is diagnostics only). Preserve this wording.

## 6. Non-interactive commands (run on macOS with Xcode 27+ and iOS 27 SDK)
Run these from the opened folder root on the user's Mac terminal (never on Linux):
- Static verification:
  `python3 -B scripts/verify_project.py`
- Show Xcode schemes/targets:
  `xcodebuild -project RecPlayJailbreak.xcodeproj -list -json`
- Check Xcode, iPhoneOS SDK, signing certificates and connected devices:
  `xcodebuild -version && xcodebuild -sdk iphoneos -version`
  `security find-identity -v -p codesigning`
  `xcrun xctrace list devices`
- Unsigned build (`arm64e`, iphoneos SDK, no Apple ID needed):
  `bash scripts/build-ios.sh -o build/RecPlayJailbreak-unsigned.ipa`
- Signed IPA build for a specific iPhone (`--team` and `--udid` optional if unambiguous, recommended when set):
  `bash scripts/build-ios.sh --team <TEAM_ID> --udid <UDID> -o build/RecPlayJailbreak-signed.ipa`
  Add `--bundle-id <UNIQUE_BUNDLE_ID>` if `com.recplay.jailbreak` is already taken by another Apple ID.
- Build and install directly to a USB-connected iPhone (NON-INTERACTIVE — always pass `--mode` and `-y` when running from an agent so it never blocks on stdin):
  `bash scripts/build-on-mac.sh --mode install -y`
  Optional flags: `--team <TEAM_ID>`, `--udid <UDID>`, `--bundle-id <BUNDLE_ID>`, `--configuration Release`.
  Use `--mode signed` instead of `install` to produce `RecPlayJailbreak-signed.ipa` on the Mac's Desktop, or `--mode unsigned` for `RecPlayJailbreak-unsigned.ipa`.
- Logs of scripted builds are written under `build/logs/xcodebuild-*.log` and `build/Build.xcresult`.
- If Xcode asks to accept its license or run first-launch setup requiring `sudo`, do NOT type passwords: print the exact command (`sudo xcodebuild -license accept` and `sudo xcodebuild -runFirstLaunch`) and ask the user to run it in Terminal themselves.

## 7. About FreeMilk cloud install links (`create_device_install_link`)
- Prefer local compilation on the user's Mac via `scripts/build-on-mac.sh` / `scripts/build-ios.sh` when Xcode 27 is installed there: it uses the user's own Apple ID and Keychain and keeps the UDID/profile handling transparent.
- If the user explicitly wants FreeMilk's remote build/sign/install link tool (`create_device_install_link`), call it only with `project: "RecPlayJailbreak.xcodeproj"`, `scheme: "RecPlayJailbreak"`, `target: "RecPlayJailbreak"` (never `.xcworkspace`). Explain to the user beforehand that this path uploads the project to FreeMilk's build/signing infrastructure, requires FreeMilk account sign-in, Apple ID verification on FreeMilk's portal and device registration, and may rename the Bundle ID into FreeMilk's namespace; it has not been verified with this kernel-exploit app.

## 8. Post-build guidance to give the user
- On iPhone with a free Personal Team: Settings → General → VPN & Device Management → trust the Apple ID certificate; enable Developer Mode if prompted; apps expire after 7 days (re-run the build to refresh).
- First Terminus cold start needs Wi-Fi (downloads kernelcache, up to ~4–5 minutes). Do not background or close the app during a run. Before leaving the app, always tap "Stop и восстановить ядро (krw_deinit)" (`Stop`). Only run on supported iOS 27.0–27.2.1 builds (not `24C5037*`) on a supported arm64e iPhone.
