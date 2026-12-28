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

## Who can sign an APK?

Beta uses a public test key. Obtain APKs only from a trusted build and check
their SHA-256 against the build record. Anyone with the public test key can
sign a Beta APK.

The owner controls one permanent **production** key. Losing that key or either
password means existing production installations cannot be updated with a
different key. Preserve the original installation and its data. Stop if the
recorded fingerprint changes. Never generate a replacement to unblock a build.

### Owner setup (once, on a trusted Linux computer)

1. Keep the existing PKCS12 file and alias `hiraukan`. Use JDK 17 and a private,
   encrypted directory outside any repository or shared folder. The store
   password opens the file. The key password unlocks the private signing entry.
   Keep both in a password manager. They may be different or identical. Each
   must have at least 24 characters, using only ASCII letters, digits, `_` or
   `-`. Never change an existing key to accommodate the workflow.
2. From that private directory run the following, substituting the existing
   filename for `production.p12`. Enter the store password at the hidden prompt:
   `keytool -list -v -storetype PKCS12 -keystore production.p12 -alias hiraukan`.
   Check `PrivateKeyEntry`, validity and the owner record. Listing the certificate
   does not test the key password. Record the certificate **SHA256** separately:
   remove colons and use 64 lowercase hexadecimal characters. This fingerprint
   identifies the signer; the APK file hash changes with each build. Keep an
   encrypted offline backup of the store and a separate recovery method for both
   passwords. Check the backup with the same command before relying on it.
3. Wait for a separate review reconciling the historical `main` branch.
   Protect `main` and review the entire signing workflow, build scripts,
   actions and dependencies at the intended SHA. On GitHub, open
   **Noirero/Iraukan → Settings → Environments → hiraukan-production**.
   Confirm deployments are restricted to the **branch** `main` only
   (no tags), owner review is required and administrator bypass is disabled. Use a
   separate authorized dispatcher if self-review is disabled. Stop if these
   controls cannot be enforced. Never put signing secrets in repository-wide
   or organization-wide settings.
4. In **Environment variables**, set `HIRAUKAN_PROD_ALIAS` to `hiraukan` and
   `HIRAUKAN_PROD_CERT_SHA256` to the independently recorded fingerprint.
   Under **Environment secrets**, choose **Add environment secret** separately
   for each password (or update the named entry). Enter each value only in
   GitHub's private secret field, then save:

   - `HIRAUKAN_PROD_STORE_PASSWORD` → the PKCS12 file password.
   - `HIRAUKAN_PROD_KEY_PASSWORD` → the password of the `hiraukan` key.

   Both entries are required, even if their values match. There is no fallback
   to a shared secret. For `HIRAUKAN_PROD_KEYSTORE_B64`, use authenticated
   GitHub CLI from the private directory, piping directly into the secret:

   ```sh
   set -o pipefail
   base64 -w 0 production.p12 | gh secret set HIRAUKAN_PROD_KEYSTORE_B64 \
     --repo Noirero/Iraukan --env hiraukan-production
   ```

   Base64 offers **no secrecy**. Never print or paste it into chat, an issue,
   a PR, a log or a report. Do not put passwords in commands. If the existing
   key does not fit the PKCS12, password or GitHub secret limits, stop for
   a secure provisioning review. Keep the existing key.

`prodRelease` is disabled unless `HIRAUKAN_PROD_SIGNING_FILE` points to a
private Java properties file. The protected signing step writes `storeFile`,
`storePassword`, `keyAlias`, `keyPassword` and `certificateSha256` outside
the checkout with owner-only permissions. Gradle checks both absolute paths,
private key access, certificate validity and the pin. It rejects the Beta,
historical KikoFlu and standard Android debug certificates. Never provide
these inputs to a PR, Beta build or shared runner. Production uses a fresh
GitHub-hosted Linux runner and no Flutter cache. The helper clears both password
variables before the build and registers an exit trap to remove both temporary
files on success or failure. Forced runner termination can interrupt cleanup.
A missing or invalid input blocks the build.

## Build and release boundaries

- `beta_validation.yml` runs checks. Manual PR acceptance can build one
  test-signed ARM64 candidate after the PR and Audio checks pass. Debug
  fixtures for coexistence stay on the disposable emulator.
- `build_test_only.yml` builds a Beta artifact on `beta` without publishing.
- `build.yml` **publishes** a Beta prerelease on explicit manual dispatch
  from `beta`. This requires a separate publication decision. It downloads
  the build artifact again and checks the APK against the original manifest.
- `stable_draft.yml` becomes dispatchable only once present on the default
  branch. The older `main` workflows have different identities. **Do not run
  them as Hiraukan releases.** After reconciliation, exact-commit validation
  and authorization to sign, select **Actions → Hiraukan Stable Android Draft
  → Run workflow**, choose `main`, enter the reviewed 40-character SHA, new
  version and release notes. Check the SHA again before approving the protected
  job. Only approve that workflow at the reviewed commit. It creates a GitHub
  **draft only**. No public Actions artifact, automatic publication or tag step.

Both release paths check the live tip, commit, channel, version history,
application ID, label, ARM64-only ABI, signature, size (1 byte through 95 MiB)
and SHA-256. Each draft receives one APK and a same-stem JSON file recording
the commit, channel, filename, package, version name and code, ABI, certificate
SHA-256, byte size and APK SHA-256. Both uploaded names, sizes, labels, states
and GitHub digests must match. A failure can leave an incomplete draft.
**Do not publish it** or overwrite assets. Investigate and review it separately.

Before any later stable publication decision, recheck the unchanged main SHA,
tag availability, draft target and both files against the verified job summary.
Download privately, compare `sha256sum` and `apksigner verify --print-certs`
with the recorded values, and inspect `aapt dump badging`. Require physical
acceptance, including coexistence with Beta and KikoFlu and an in-place update
without clearing data. Any change invalidates the previous checks. Only the
owner may authorize publication.

## Versions and update checks

Use `X.Y.Z` (X 1–999; Y and Z 0–999; no leading zeroes). Each release must
exceed every previous version and code on its own channel, including drafts.
The ARM64 split adds **2000** to the Flutter build number on both channels.

| Channel | versionName | Installed versionCode |
| --- | --- | --- |
| Stable | `X.Y.Z` | `X × 1000000 + Y × 1000 + Z + 2000` |
| Beta | `X.Y.Z-beta` | UTC epoch seconds + 2000, from 1700002000 through 2099999999 |

For example, stable `3.8.3` installs as `3010003`. Beta keeps its existing
timestamp sequence. Test APKs use the source version and can repeat its name;
avoid simultaneous test builds and reject equal or lower codes before install.
Review the Beta scheme before its upper limit. The code ranges never overlap.

**About → Check for Updates** requests public GitHub release metadata from
`Noirero/Iraukan` only when tapped. It never fetches an APK. A valid release
uses `vX.Y.Z-beta` or `vX.Y.Z`, with one uploaded Android APK named
`Hiraukan-Beta-android-arm64-v8a_XYZ.apk` or `Hiraukan-android-arm64-v8a_XYZ.apk`
(remove the dots).
The asset label is `package:arm64-v8a:versionCode:sha256`, with the actual
split APK version code and lowercase SHA-256. GitHub's `digest` must agree.
The check trusts release metadata; it cannot inspect a remote APK signature.
Only a higher Android version code with an equal or higher version is offered.
The screen distinguishes no published release, up to date, update available
and check failed. Missing APK metadata, inconsistent versions, an incomplete
listing or an API error fails the check. It never downloads or installs an APK.
