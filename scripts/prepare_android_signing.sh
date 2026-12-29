# Sourced by the protected signing step. Keep the EXIT trap in the build shell.
set +x
set -euo pipefail
umask 077
export -n STORE_B64 STORE_PASSWORD KEY_PASSWORD
valid_inputs() {
  local LC_ALL=C
  [[ -n "${STORE_B64:-}" && "${KEY_ALIAS:-}" =~ ^[A-Za-z0-9_-]+$ &&
     "${CERT_SHA256:-}" =~ ^[a-f0-9]{64}$ &&
     "${STORE_PASSWORD:-}" =~ ^[A-Za-z0-9_-]{24,}$ &&
     "${KEY_PASSWORD:-}" =~ ^[A-Za-z0-9_-]{24,}$ ]]
}
valid_inputs || {
  echo "::error::Missing or invalid signing inputs." >&2
  exit 1
}
temp_root="$(realpath -e "${RUNNER_TEMP:?}")"
[[ "$temp_root/" != "$(pwd -P)/"* ]] || exit 1
private="$(mktemp -d "$temp_root/signing.XXXXXXXX")"
trap 'rm -f "$private/key.p12" "$private/signing.properties"; rmdir "$private"' EXIT
printf %s "$STORE_B64" | base64 -d > "$private/key.p12"
export HIRAUKAN_PROD_SIGNING_FILE="$private/signing.properties"
printf 'storeFile=%s\nstorePassword=%s\nkeyAlias=%s\nkeyPassword=%s\ncertificateSha256=%s\n' \
  "$private/key.p12" "$STORE_PASSWORD" "$KEY_ALIAS" "$KEY_PASSWORD" "$CERT_SHA256" > "$HIRAUKAN_PROD_SIGNING_FILE"
unset STORE_PASSWORD KEY_PASSWORD STORE_B64 KEY_ALIAS
