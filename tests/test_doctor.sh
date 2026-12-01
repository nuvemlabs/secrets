#!/bin/bash
# test_doctor.sh - Tests for bin/secrets-doctor
#
# Uses a stub library and a stub exports file so no real secret store is
# ever touched and no cleanup is needed. Also asserts the leak-proof
# property: probed values must never appear on stdout, stderr, or in a
# bash -x trace.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCTOR="$SCRIPT_DIR/../bin/secrets-doctor"

PASS_COUNT=0
FAIL_COUNT=0

TMPDIR_TEST="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_TEST"' EXIT

# ─────────────────────────────────────────────────────────────────────────────
#   Test Helpers
# ─────────────────────────────────────────────────────────────────────────────

assert_eq() {
    local test_name="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "  PASS: $test_name"
        ((PASS_COUNT++)) || true
    else
        echo "  FAIL: $test_name (expected '$expected', got '$actual')"
        ((FAIL_COUNT++)) || true
    fi
}

assert_contains() {
    local test_name="$1" haystack="$2" needle="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        echo "  PASS: $test_name"
        ((PASS_COUNT++)) || true
    else
        echo "  FAIL: $test_name (output did not contain '$needle')"
        ((FAIL_COUNT++)) || true
    fi
}

assert_not_contains() {
    local test_name="$1" haystack="$2" needle="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        echo "  PASS: $test_name"
        ((PASS_COUNT++)) || true
    else
        echo "  FAIL: $test_name (output leaked '$needle')"
        ((FAIL_COUNT++)) || true
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
#   Stub library + exports file
# ─────────────────────────────────────────────────────────────────────────────

SECRET_VALUE="stub-value-abcdef-123456"

# Shaped like secrets.sh: __secret_get_native reads the store only, and
# secret() falls back to the flat file, which holds FILEKEY (a store entry
# with an empty value).
cat > "$TMPDIR_TEST/stub-lib.sh" << EOF
__secret_get_native() {
    case "\$1" in
        GOODKEY)  printf '%s' "$SECRET_VALUE" ;;
        CTRLKEY)  printf 'ab\ncd' ;;
        *)        return 1 ;;
    esac
}
secret() {
    __secret_get_native "\$1" && return 0
    case "\$1" in
        FILEKEY) printf '%s' "$SECRET_VALUE" ;;
        *)       return 1 ;;
    esac
}
secret_list() { printf 'GOODKEY\nEMPTYKEY\nCTRLKEY\nORPHANKEY\nkebab-key\nFILEKEY\n'; }
EOF

cat > "$TMPDIR_TEST/stub-exports.sh" << 'EOF'
export GOODKEY="$(secret GOODKEY 2>/dev/null)"
export EMPTYKEY="$(secret EMPTYKEY 2>/dev/null)"
export CTRLKEY="$(secret CTRLKEY 2>/dev/null)"
export ALIASKEY="$GOODKEY"
EOF

run_doctor() {
    SECRETS_LIB="$TMPDIR_TEST/stub-lib.sh" \
    SECRETS_EXPORTS_FILE="$TMPDIR_TEST/stub-exports.sh" \
    GOODKEY="$SECRET_VALUE" ALIASKEY="$SECRET_VALUE" \
        "$DOCTOR" "$@" 2>&1
}

# Locked-keychain stub: same keys, but the library reports the store locked.
# secret() leaves a marker so "never probed while locked" can be asserted,
# and the library records SECRETS_AUTO_UNLOCK as the doctor sourced it.
cat > "$TMPDIR_TEST/stub-lib-locked.sh" << EOF
__SECRETS_BACKEND=keychain
__secret_keychain_locked() { return 0; }
echo "\${SECRETS_AUTO_UNLOCK:-unset}" > "$TMPDIR_TEST/auto-unlock-seen"
secret() { touch "$TMPDIR_TEST/secret-called"; printf '%s' "$SECRET_VALUE"; }
__secret_get_native() { touch "$TMPDIR_TEST/secret-called"; printf '%s' "$SECRET_VALUE"; }
secret_list() { printf 'GOODKEY\nEMPTYKEY\nCTRLKEY\nORPHANKEY\n'; }
EOF

run_doctor_locked() {
    SECRETS_LIB="$TMPDIR_TEST/stub-lib-locked.sh" \
    SECRETS_EXPORTS_FILE="$TMPDIR_TEST/stub-exports.sh" \
    GOODKEY="$SECRET_VALUE" ALIASKEY="$SECRET_VALUE" \
        "$DOCTOR" "$@" 2>&1
}

# ─────────────────────────────────────────────────────────────────────────────
#   Tests
# ─────────────────────────────────────────────────────────────────────────────

echo "Running secrets-doctor tests..."

# Presence mode: healthy key
out="$(run_doctor GOODKEY)"; rc=$?
assert_eq "healthy key exits 0" "0" "$rc"
assert_contains "healthy key STORE ok" "$out" "ok"
assert_contains "healthy key ENV set" "$out" "set"

# Presence mode: broken env
out="$(run_doctor EMPTYKEY)" && rc=0 || rc=$?
assert_eq "empty env exits 1" "1" "$rc"
assert_contains "empty env reported MISSING" "$out" "MISSING"

# Derived alias: store n/a, not a failure
out="$(run_doctor ALIASKEY)"; rc=$?
assert_eq "derived alias exits 0" "0" "$rc"
assert_contains "derived alias STORE n/a" "$out" "n/a"
assert_contains "derived alias marked derived" "$out" "(derived)"

# Prefix expansion
out="$(run_doctor GOOD)"; rc=$?
assert_contains "prefix expands to GOODKEY" "$out" "GOODKEY"

# Unknown key
out="$(run_doctor NOSUCHKEY)" && rc=0 || rc=$?
assert_eq "unknown key exits 1" "1" "$rc"

# Probe mode: empty and ctrl-char detection
out="$(run_doctor --probe EMPTYKEY CTRLKEY GOODKEY)" && rc=0 || rc=$?
assert_eq "probe with broken keys exits 1" "1" "$rc"
assert_contains "probe flags EMPTY" "$out" "EMPTY"
assert_contains "probe flags ctrl-chars" "$out" "ctrl-chars"
assert_contains "probe passes good key" "$out" "ok*"

# Probe reads the store itself: an empty store entry that only the flat file
# (~/.accessTokens) fills is EMPTY, not ok*
out="$(run_doctor --store-only --probe FILEKEY)" && rc=0 || rc=$?
assert_eq "probe of a file-only value exits 1" "1" "$rc"
assert_eq "probe of a file-only value reports STORE EMPTY" "EMPTY" "$(awk '$1 == "FILEKEY" { print $2 }' <<<"$out")"

# Match mode: pass and fail
out="$(run_doctor --match '^stub-value-' GOODKEY)"; rc=$?
assert_eq "match pass exits 0" "0" "$rc"
out="$(run_doctor --match '^NEVER' GOODKEY)" && rc=0 || rc=$?
assert_eq "match fail exits 1" "1" "$rc"
assert_contains "match fail reported" "$out" "no-match"

# Leak-proofing: value never on stdout/stderr, even probed
out="$(run_doctor --probe --match '^stub' GOODKEY EMPTYKEY CTRLKEY)" || true
assert_not_contains "no value leak in probe output" "$out" "$SECRET_VALUE"

# Leak-proofing: value never in a bash -x trace
trace="$(SECRETS_LIB="$TMPDIR_TEST/stub-lib.sh" \
    SECRETS_EXPORTS_FILE="$TMPDIR_TEST/stub-exports.sh" \
    bash -x "$DOCTOR" --probe GOODKEY 2>&1 >/dev/null)" || true
assert_not_contains "no value leak in bash -x trace" "$trace" "$SECRET_VALUE"

# Unknown option
run_doctor --bogus >/dev/null 2>&1 && rc=0 || rc=$?
assert_eq "unknown option exits 2" "2" "$rc"

# Locked keychain: STORE reports locked, footer hints the fix, exit 1
out="$(run_doctor_locked GOODKEY)" && rc=0 || rc=$?
assert_eq "locked keychain exits 1" "1" "$rc"
assert_contains "locked keychain STORE locked" "$out" "locked"
assert_contains "locked keychain footer hints secret_unlock" "$out" "secret_unlock"
assert_not_contains "locked keychain does not report MISSING" "$out" "MISSING"

# Locked keychain: derived alias is still n/a (lock only affects store reads)
out="$(run_doctor_locked ALIASKEY)" || true
assert_contains "locked keychain derived alias STORE n/a" "$out" "n/a"

# Locked keychain + --probe: never reads a value, never leaks one
rm -f "$TMPDIR_TEST/secret-called"
out="$(run_doctor_locked --probe GOODKEY EMPTYKEY)" && rc=0 || rc=$?
assert_eq "locked keychain --probe exits 1" "1" "$rc"
assert_contains "locked keychain --probe still reports locked" "$out" "locked"
assert_not_contains "locked keychain --probe never reads a value" "$out" "$SECRET_VALUE"
assert_eq "locked keychain --probe never calls secret" "absent" "$([[ -e "$TMPDIR_TEST/secret-called" ]] && echo present || echo absent)"

# --store-only: store presence decides, ENV/EXPORTS are n/a
out="$(run_doctor --store-only ORPHANKEY)"; rc=$?
assert_eq "store-only present key exits 0" "0" "$rc"
assert_not_contains "store-only never reports ENV MISSING" "$out" "MISSING"
out="$(run_doctor --store-only NOSUCHKEY)" && rc=0 || rc=$?
assert_eq "store-only missing key exits 1" "1" "$rc"
assert_contains "store-only missing key reported" "$out" "MISSING"

# Keys that cannot be shell variables (kebab-case wallet keys) do not crash
out="$(run_doctor kebab-key)" && rc=0 || rc=$?
assert_not_contains "kebab key: no bash indirection error" "$out" "invalid variable name"
assert_contains "kebab key STORE ok" "$out" "ok"

# The doctor never lets the library prompt, whatever the caller's shell set
SECRETS_AUTO_UNLOCK=1 run_doctor_locked GOODKEY >/dev/null 2>&1 || true
assert_eq "doctor sources the library with auto-unlock off" "0" "$(cat "$TMPDIR_TEST/auto-unlock-seen")"

# A packaged install (<prefix>/bin + <prefix>/lib/secrets, as in /usr or a
# Homebrew prefix) finds its library without SECRETS_LIB or a ~/.local copy
PREFIX_TEST="$TMPDIR_TEST/prefix"
mkdir -p "$PREFIX_TEST/bin" "$PREFIX_TEST/lib/secrets"
cp "$DOCTOR" "$PREFIX_TEST/bin/secrets-doctor"
cp "$TMPDIR_TEST/stub-lib.sh" "$PREFIX_TEST/lib/secrets/secrets.sh"
out="$(HOME="$TMPDIR_TEST/empty-home" SECRETS_EXPORTS_FILE="$TMPDIR_TEST/stub-exports.sh" \
    GOODKEY="$SECRET_VALUE" "$PREFIX_TEST/bin/secrets-doctor" GOODKEY 2>&1)" && rc=0 || rc=$?
assert_not_contains "packaged layout: library found" "$out" "library not found"
assert_eq "packaged layout: GOODKEY chain intact" "0" "$rc"
assert_not_contains "packaged layout: store checked" "$out" "unknown"

# ─────────────────────────────────────────────────────────────────────────────
#   Summary
# ─────────────────────────────────────────────────────────────────────────────

echo ""
echo "Results: $PASS_COUNT passed, $FAIL_COUNT failed"
[[ $FAIL_COUNT -eq 0 ]]
