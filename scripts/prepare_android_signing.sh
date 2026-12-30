# Sourced by the protected signing step. Keep the EXIT trap in the build shell.
set +x
set -euo pipefail
umask 077
export -n STORE_B64 STORE_PASSWORD KEY_PASSWORD KEY_ALIAS
fail_signing() {
  printf '::error::%s\n' "$1" >&2
  exit 1
}

check_inputs() {
  local LC_ALL=C
  [[ -n "${STORE_B64:-}" ]] || fail_signing MISSING_KEYSTORE_B64
  [[ -n "${STORE_PASSWORD:-}" ]] || fail_signing MISSING_STORE_PASSWORD
  [[ -n "${KEY_PASSWORD:-}" ]] || fail_signing MISSING_KEY_PASSWORD
  [[ "${KEY_ALIAS:-}" =~ ^[A-Za-z0-9_-]+$ ]] || fail_signing INVALID_ALIAS
  [[ "${CERT_SHA256:-}" =~ ^[a-f0-9]{64}$ ]] || fail_signing INVALID_CERT_PIN
  [[ "$STORE_PASSWORD" =~ ^[A-Za-z0-9_-]{24,}$ ]] || fail_signing INVALID_STORE_PASSWORD
  [[ "$KEY_PASSWORD" =~ ^[A-Za-z0-9_-]{24,}$ ]] || fail_signing INVALID_KEY_PASSWORD
}

preflight_signing() {
  local code
  if ! code="$(java android/buildSrc/src/main/java/hiraukan/ProductionSigning.java 2>/dev/null)"; then
    case "$code" in
      STORE_FORMAT|STORE_AUTH|ALIAS_NOT_FOUND|NOT_PRIVATE_KEY|KEY_AUTH|CERT_REJECTED|CERT_MISMATCH|SIGNING_CONFIG)
        fail_signing "$code" ;;
      *) fail_signing PREFLIGHT_FAILED ;;
    esac
  fi
}

# Drain both streams without logging or saving them. pipefail keeps a failed
# Flutter process fatal even when the classifier exits successfully.
private_build() {
  local code
  if ! code="$("$@" 2>&1 | awk '
    /Execution failed for task .*:validateSigningProdRelease/ { signing = 1 }
    /Execution failed for task .*:packageProdRelease/ { packaging = 1 }
    /Execution failed for task .*:(compile|merge.*Resources|process.*Resources|minify)/ { compile = 1 }
    /Could not resolve all (files|dependencies)|Could not download / { dependencies = 1 }
    /No space left on device/ { disk = 1 }
    END {
      if (disk) print "BUILD_DISK"
      else if (dependencies) print "BUILD_DEPENDENCIES"
      else if (signing) print "BUILD_SIGNING"
      else if (packaging) print "BUILD_PACKAGING"
      else if (compile) print "BUILD_COMPILE"
      else print "BUILD_UNKNOWN"
    }' 2>/dev/null)"; then
    fail_signing "${code:-BUILD_UNKNOWN}"
  fi
}

check_inputs
temp_root="$(realpath -e "${RUNNER_TEMP:?}")"
[[ "$temp_root/" != "$(pwd -P)/"* ]] || exit 1
private="$(mktemp -d "$temp_root/signing.XXXXXXXX")"
trap 'rm -f "$private/key.p12" "$private/signing.properties"; rmdir "$private"' EXIT
printf %s "$STORE_B64" | base64 -d > "$private/key.p12" 2>/dev/null || fail_signing INVALID_BASE64
[[ -s "$private/key.p12" ]] || fail_signing INVALID_BASE64
export HIRAUKAN_PROD_SIGNING_FILE="$private/signing.properties"
printf 'storeFile=%s\nstorePassword=%s\nkeyAlias=%s\nkeyPassword=%s\ncertificateSha256=%s\n' \
  "$private/key.p12" "$STORE_PASSWORD" "$KEY_ALIAS" "$KEY_PASSWORD" "$CERT_SHA256" > "$HIRAUKAN_PROD_SIGNING_FILE"
unset STORE_PASSWORD KEY_PASSWORD STORE_B64 KEY_ALIAS
