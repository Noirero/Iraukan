# Hiraukan test signing

`hiraukan-test-key.jks.b64` is a **test-only** signing key for the Android package
`com.noirero.hiraukan.beta` (Hiraukan Beta).

It is intentionally committed so GitHub Actions test APKs keep the same signing
certificate across runs and can update one another without uninstalling.

Do **not** use this key for `com.noirero.hiraukan` production releases. Production
requires a separate permanent private keystore. See the
[Android distribution guide](../../docs/ANDROID_DISTRIBUTION.md).
