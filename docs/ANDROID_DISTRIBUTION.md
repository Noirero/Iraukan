# Hiraukan on Android

| App | Package | GitHub releases |
| --- | --- | --- |
| Hiraukan | `com.noirero.hiraukan` | Stable only |
| Hiraukan Beta | `com.noirero.hiraukan.beta` | Prereleases only |

Android gives each package its own data directory. Both package names differ
from the upstream package. The Kotlin namespace and historical database and
Hive paths stay unchanged. Keep the original installation and all its files.

## Transfer portable data

In the source app, open **Settings → Library & Data → Backup & Restore**.
Export the JSON and keep a private copy. In the destination, back up existing
data first, then select the exported file, review the import preview and
confirm only the changes you want. Check the reported counts and reopen the
app to check the results. Cancel if an existing entry would be replaced
unexpectedly.

Schema v1 covers history, collections, listening moments and, where present,
local favorites, marks and ratings. It does not move downloads, app settings,
accounts, PINs, cookies or VPN profiles. Treat listening history as private.
Only use this procedure with an installation that supports Hiraukan JSON.
Do not copy live databases or point both apps at a shared writable download
directory. A verified cross-package media transfer is still pending.

## Signing

Beta uses a public test key. Obtain APKs only from a trusted build and check
their SHA-256 against the build record. Anyone with the public test key can
sign a Beta APK.

`prodRelease` is disabled unless `HIRAUKAN_PROD_SIGNING_FILE` points to an
absolute path outside the checkout. On a trusted signing host only, use a
private Java properties file containing `storeFile` (absolute path to an
external permanent keystore), `storePassword`, `keyAlias`, `keyPassword` and
`certificateSha256` (64 hex digits without separators, checked against an
independently recorded certificate). Restrict both files to the signing user
and keep an encrypted offline recovery copy. Never send keys or passwords in
issues, build output or pull requests. The historical, Beta and standard
Android debug certificates are rejected. Do not set this variable for PRs.

## Build and release boundaries

- `beta_validation.yml` runs checks. Manual PR acceptance can build one
  test-signed ARM64 candidate after the PR and Audio checks pass. Debug
  fixtures for coexistence stay on the disposable emulator.
- `build_test_only.yml` builds a Beta artifact on `beta` without publishing.
- `build.yml` publishes a Beta prerelease on manual dispatch from `beta`.
  Running this workflow requires a separate publication decision.
- Stable publication is unavailable here. Reconcile the historical `main`
  branch and verify the permanent certificate before enabling stable releases.

**About → Check for Updates** requests public GitHub release metadata from
`Noirero/Iraukan` only when tapped. It never fetches an APK. A valid release
uses `vX.Y.Z-beta` or `vX.Y.Z`, with one uploaded Android APK named
`Hiraukan-Beta-android-arm64-v8a_XYZ.apk` or `Hiraukan-android-arm64-v8a_XYZ.apk`
(remove the dots). Stable describes the reader contract for future releases.
The asset label is `package:arm64-v8a:versionCode:sha256`, with the actual
split APK version code and lowercase SHA-256. GitHub's `digest` must agree.
The check trusts release metadata; it cannot inspect a remote APK signature.
Only a higher Android version code with an equal or higher version is offered.
Missing metadata, an incomplete listing or an API error fails the check.
