# Experimental iPhone 16e S9 carrier fix

## Status

- Target: iPhone 16e (`iPhone17,5`, board `V59AP`), iOS 27.2.1 (`24B156`).
- This is a source-only experimental candidate. The exact device/build pair has not been hardware-validated.
- No installation or exploit run has been performed on the phone.
- Local result: `python3 -B scripts/verify_project.py` passes 7,531 checks with zero errors; the Actions YAML parses successfully.
- The native Objective-C tests and arm64e IPA build still require the macOS Actions runner.

## What changed

- S9/H17 now selects the two-map `zero_h18_template` carrier for legacy and redirect geometry instead of using the one-map S9 zero carrier on legacy geometry.
- The existing `iPad17,3` / `24A5390f` generic-carrier exception is preserved.
- Legacy S9 initialization must observe a known `HOST_VM_INFO64` test write before continuing. A clean ANE model load alone is not accepted as proof. Four failed readback attempts stop initialization.
- Regression coverage checks the S9 plan, preservation of subtype 10 behavior, immediate store success, a cache-refresh retry, and fail-closed behavior when no store lands.
- Actions defaults to `run_tests=false` and `publish=false`. Public envs.sh upload and GitHub Release publishing require an explicit separate opt-in.

## Build in a private GitHub repository

Replace `OWNER/REPO` with the new private repository's full name, then run these commands locally in the repository checkout:

```bash
cd /path/to/RecPlayJailbreak-IPA
git remote set-url origin https://github.com/OWNER/REPO.git
git push -u origin iphone16e-s9-fix
```

On GitHub:

1. Open **Actions** → **Build iOS IPA** → **Run workflow**.
2. Select branch `iphone16e-s9-fix`.
3. Leave **run_tests** off and **publish** off.
4. Run the workflow and download the `RecPlayJailbreak-unsigned` artifact after all required build steps pass.
5. Compare the downloaded IPA's SHA-256 with the hash in the job summary.

This branch does not upload the IPA to envs.sh or create a GitHub Release with those settings.

## Signing and device risk

The Actions artifact is unsigned. Sign it locally with your own Apple ID and the iPhone's UDID using the same signing tool you used for the original IPA. Do not share your Apple ID password, 2FA code, signing certificate, or GitHub token in chat.

This candidate can still fail or cause a kernel panic. Back up the iPhone before any self-directed test. A successful build is not evidence of device support. During a self-directed run, `S9_STORE_PROOF ... landed=1` is required before initialization continues; repeated `landed=0` messages mean the candidate has failed closed. Kernel read/write and cleanup still need separate validation.
