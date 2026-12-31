---
name: recplay-jailbreak
description: Build, verify and troubleshoot RecPlayJailbreak 0.2.0 (UIKit Swift plus Objective-C and C bridge to Terminus, arm64e, iOS 27.0-27.2.1) in Xcode 27 on macOS without breaking project.pbxproj, Terminus integrity, or device-only execution.
---

# RecPlayJailbreak build and verification skill

Read and follow `AGENTS.md` in the project root first; it is the authoritative rulebook.

Quick procedure:
1. Verify integrity from the project root (do not modify Terminus-Source or verify_project.py):
   `python3 -B scripts/verify_project.py`
   It must print `Checks passed: 3441, errors: 0`.
2. Always target `RecPlayJailbreak.xcodeproj` in the root with scheme `RecPlayJailbreak` and application target `RecPlayJailbreak` (pass `project`, `scheme`, `target` explicitly to FreeMilk Xcode tools). Ignore upstream `Terminus-Source/**/*.xcodeproj`. Never use `.xcworkspace` and never build for `iphonesimulator` / iOS Simulator (`ARCHS` on `iphoneos` is `arm64e` only; Terminus requires real iPhone hardware).
3. Build on macOS with Xcode 27+ and iOS 27 SDK:
   - Unsigned device IPA: `bash scripts/build-ios.sh -o build/RecPlayJailbreak-unsigned.ipa`
   - Signed IPA: `bash scripts/build-ios.sh --team TEAM_ID --udid UDID -o build/RecPlayJailbreak-signed.ipa`
   - Non-interactive USB install: `bash scripts/build-on-mac.sh --mode install -y` (always include `--mode` and `-y`; optionally add `--team`, `--udid`, `--bundle-id`).
4. On compile errors, read `build/logs/xcodebuild-*.log` lines containing `error:` and apply the smallest fix to app sources or build settings without removing target sources, entitlements (`get-task-allow`), bridging headers or arm64e settings. Re-run `verify_project.py` after each fix.
5. Preserve universal iPhone compatibility for iOS 27.0-27.2.1 (statuses `supported` / `requiresVerification` / `unsupported`, blocking `24C5037*` for Terminus launch). Terminus provides kernel R/W and KASLR slide only (no `/var/jb` bootstrap or tweak injection). Remind the user to run on Wi-Fi without backgrounding and to tap `Stop` (`krw_deinit`) before exiting.
