#!/bin/bash
# test_api.sh - Tests for the secrets.sh public API
#
# Sources the main secrets.sh entry point and exercises all public functions.
# Uses a unique test namespace to avoid polluting real secrets.
# Automatically cleans up test entries on exit.

set -euo pipefail

# ─────────────────────────────────────────────────────────────────────────────
#   Test Setup
# ─────────────────────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Set test namespace BEFORE sourcing secrets.sh so it picks up our service
SECRETS_SERVICE="secrets-test-$$"
export SECRETS_SERVICE

# shellcheck source=../secrets.sh
source "$SCRIPT_DIR/../secrets.sh"

PASS_COUNT=0
FAIL_COUNT=0
TEST_KEYS=()
STUB_DIR=""

cleanup() {
    # Delete all test entries created during this run
    for key in ${TEST_KEYS+"${TEST_KEYS[@]}"}; do
        secret_delete "$key" &>/dev/null || true
    done
    [[ -n "${STUB_DIR:-}" ]] && rm -rf "$STUB_DIR"
}
trap cleanup EXIT

# ─────────────────────────────────────────────────────────────────────────────
#   Test Helpers
# ─────────────────────────────────────────────────────────────────────────────

assert_eq() {
    local test_name="$1"
    local expected="$2"
    local actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "  PASS: $test_name"
        (( PASS_COUNT++ )) || true
    else
        echo "  FAIL: $test_name (expected='$expected', actual='$actual')"
        (( FAIL_COUNT++ )) || true
    fi
}

assert_exit_code() {
    local test_name="$1"
    local expected_code="$2"
    shift 2
    local actual_code=0
    "$@" &>/dev/null || actual_code=$?
    if [[ "$actual_code" -eq "$expected_code" ]]; then
        echo "  PASS: $test_name"
        (( PASS_COUNT++ )) || true
    else
        echo "  FAIL: $test_name (expected exit $expected_code, got $actual_code)"
        (( FAIL_COUNT++ )) || true
    fi
}

assert_contains() {
    local test_name="$1"
    local needle="$2"
    local haystack="$3"
    if echo "$haystack" | grep -qF -- "$needle"; then
        echo "  PASS: $test_name"
        (( PASS_COUNT++ )) || true
    else
        echo "  FAIL: $test_name (expected to contain '$needle')"
        (( FAIL_COUNT++ )) || true
    fi
}

assert_stderr_not_empty() {
    local test_name="$1"
    shift
    local stderr_output
    stderr_output=$("$@" 2>&1 1>/dev/null || true)
    if [[ -n "$stderr_output" ]]; then
        echo "  PASS: $test_name"
        (( PASS_COUNT++ )) || true
    else
        echo "  FAIL: $test_name (expected stderr output, got none)"
        (( FAIL_COUNT++ )) || true
    fi
}

register_key() {
    TEST_KEYS+=("$1")
}

# ─────────────────────────────────────────────────────────────────────────────
#   Tests
# ─────────────────────────────────────────────────────────────────────────────

echo "=== Public API Tests ==="
echo "  Service namespace: $SECRETS_SERVICE"
echo "  Detected backend:  $__SECRETS_BACKEND"
echo ""

# ─────────────────────────────────────────────────────────────────────────────
#   Hermetic Keychain Tests (stubbed `security`, keychain backend forced)
# ─────────────────────────────────────────────────────────────────────────────

STUB_DIR="$(mktemp -d)"
cat > "$STUB_DIR/security" << 'EOF'
#!/bin/bash
[[ -n "${STUB_SECURITY_LOG:-}" ]] && echo "$*" >> "$STUB_SECURITY_LOG"
case "${1:-}" in
    find-generic-password) exit "${STUB_SECURITY_FIND_RC:-44}" ;;
    show-keychain-info)    exit "${STUB_SECURITY_INFO_RC:-0}" ;;
    unlock-keychain)       exit "${STUB_SECURITY_UNLOCK_RC:-0}" ;;
    *)                     exit 1 ;;
esac
EOF
chmod +x "$STUB_DIR/security"
REAL_PATH="$PATH"
PATH="$STUB_DIR:$PATH"
export STUB_SECURITY_LOG="$STUB_DIR/calls.log"
saved_backend="$__SECRETS_BACKEND"
__SECRETS_BACKEND="keychain"
# On non-macOS the keychain backend was never sourced
declare -f __secret_get_keychain >/dev/null || source "$SCRIPT_DIR/../backends/keychain.sh"
stub_key="stub-key-$$"     # unique so no file-backend fallback can match it

echo "-- secret: keychain locked (security exit 36) --"
export STUB_SECURITY_FIND_RC=36
rc=0
out=$(secret "$stub_key" 2>"$STUB_DIR/stderr") || rc=$?
assert_eq "locked keychain returns exit 2" "2" "$rc"
assert_eq "locked keychain prints nothing on stdout" "" "$out"
assert_contains "locked keychain stderr hints secret_unlock" "run: secret_unlock" "$(cat "$STUB_DIR/stderr")"
assert_contains "locked keychain stderr names the security exit code" "security exit 36" "$(cat "$STUB_DIR/stderr")"
rc=0
out=$(secret -a "$stub_key" 2>"$STUB_DIR/stderr") || rc=$?
assert_eq "locked keychain with -a returns exit 2" "2" "$rc"
assert_contains "locked keychain with -a hints secret_unlock" "run: secret_unlock" "$(cat "$STUB_DIR/stderr")"

echo "-- secret: item not found (security exit 44) --"
export STUB_SECURITY_FIND_RC=44
rc=0
out=$(secret "$stub_key" 2>"$STUB_DIR/stderr") || rc=$?
assert_eq "missing key still returns exit 1" "1" "$rc"
assert_contains "missing key still reports not found" "not found" "$(cat "$STUB_DIR/stderr")"

echo "-- secret_unlock --"
help_output=$(secret_unlock --help 2>&1)
assert_contains "secret_unlock --help contains Usage" "Usage:" "$help_output"

export STUB_SECURITY_INFO_RC=0
rc=0
err=$(secret_unlock 2>&1 >/dev/null) || rc=$?
assert_eq "already unlocked returns 0" "0" "$rc"
assert_contains "already unlocked says so" "already unlocked" "$err"

export STUB_SECURITY_INFO_RC=36
if { : </dev/tty; } 2>/dev/null; then
    # TTY available: the (stubbed) unlock prompt path runs
    export STUB_SECURITY_UNLOCK_RC=0
    : > "$STUB_SECURITY_LOG"
    rc=0
    err=$(secret_unlock 2>&1 >/dev/null) || rc=$?
    assert_eq "locked + TTY: successful unlock returns 0" "0" "$rc"
    assert_contains "locked + TTY: reports unlocked" "keychain unlocked" "$err"
    unlock_call="$(grep '^unlock-keychain' "$STUB_SECURITY_LOG")"
    assert_eq "locked + TTY: unlock targets the keychain path only, never -p" \
        "unlock-keychain $(__secret_keychain_path)" "$unlock_call"
    export STUB_SECURITY_UNLOCK_RC=51
    rc=0
    err=$(secret_unlock 2>&1 >/dev/null) || rc=$?
    assert_eq "locked + TTY: cancelled unlock returns security's exit code" "51" "$rc"
    assert_contains "locked + TTY: reports skipped/failed" "skipped/failed (security exit 51)" "$err"
else
    # No TTY (CI, agent shells): must not attempt to prompt
    rc=0
    err=$(secret_unlock 2>&1 >/dev/null) || rc=$?
    assert_eq "locked + no TTY returns 2" "2" "$rc"
    assert_contains "locked + no TTY explains" "no TTY" "$err"
fi

__SECRETS_BACKEND="file"
rc=0
err=$(secret_unlock 2>&1 >/dev/null) || rc=$?
assert_eq "non-keychain backend returns 0" "0" "$rc"
assert_contains "non-keychain backend explains" "only applicable to the keychain backend" "$err"

# Restore the real backend and `security`
__SECRETS_BACKEND="$saved_backend"
PATH="$REAL_PATH"
unset STUB_SECURITY_FIND_RC STUB_SECURITY_INFO_RC STUB_SECURITY_UNLOCK_RC STUB_SECURITY_LOG

# ─────────────────────────────────────────────────────────────────────────────
#   Live Store Tests
# ─────────────────────────────────────────────────────────────────────────────

# Mutation tests need a reachable store: a locked macOS keychain makes every
# write fail with security exit 36 (see secret_unlock).
store_rc=0
if [[ "$__SECRETS_BACKEND" != "file" ]]; then
    register_key "api-test-key-1"
    secret_set "api-test-key-1" "test-value-42" || store_rc=$?
fi

# Skip set/get/delete/list tests if backend is file-only (read-only)
if [[ "$__SECRETS_BACKEND" == "file" ]]; then
    echo "SKIP: File backend is read-only; skipping set/get/delete/list mutation tests"
    echo ""
elif [[ $store_rc -ne 0 ]]; then
    echo "SKIP: secret store not reachable from this process (secret_set exit $store_rc — keychain locked?); skipping mutation tests"
    echo ""
else

    # Test: secret_set then secret returns value
    echo "-- secret_set + secret (get) --"
    result=$(secret "api-test-key-1")
    assert_eq "secret_set then secret returns correct value" "test-value-42" "$result"

    # Test: secret for nonexistent key returns exit 1 and stderr message
    echo "-- secret nonexistent key --"
    assert_exit_code "nonexistent key returns exit 1" 1 secret "nonexistent-key-$$"
    assert_stderr_not_empty "nonexistent key writes to stderr" secret "nonexistent-key-$$"

    # Test: secret_set with empty args returns exit 1
    echo "-- secret_set empty args --"
    assert_exit_code "secret_set with no args returns exit 1" 1 secret_set
    assert_exit_code "secret_set with key only and empty stdin returns exit 1" 1 secret_set "some-key" </dev/null
    assert_exit_code "secret_set with empty key returns exit 1" 1 secret_set "" "some-value"

    # Test: secret_set reads VALUE from stdin when it is omitted
    echo "-- secret_set value from stdin --"
    register_key "api-test-stdin"
    printf 'from-stdin\n' | secret_set "api-test-stdin"
    assert_eq "secret_set without VALUE stores the piped line" "from-stdin" "$(secret "api-test-stdin")"

    # Test: verb form dispatches to the same functions
    echo "-- secret <verb> --"
    register_key "api-test-verb"
    secret set "api-test-verb" "verb-value"
    assert_eq "secret set then secret get" "verb-value" "$(secret get "api-test-verb")"
    assert_eq "plain secret KEY still gets" "verb-value" "$(secret "api-test-verb")"
    assert_contains "secret list shows the key" "api-test-verb" "$(secret list)"
    assert_contains "secret ls shows the key" "api-test-verb" "$(secret ls)"
    secret rm "api-test-verb"
    assert_exit_code "secret rm removed the key" 1 secret get "api-test-verb"
    register_key "api-test-verb-del"
    secret set "api-test-verb-del" "x"
    secret delete "api-test-verb-del"
    assert_exit_code "secret delete removed the key" 1 secret get "api-test-verb-del"

    # Test: secret_delete removes the key
    echo "-- secret_delete --"
    register_key "api-test-delete"
    secret_set "api-test-delete" "delete-me"
    # Verify it exists first
    result=$(secret "api-test-delete")
    assert_eq "key exists before delete" "delete-me" "$result"
    # Delete it
    secret_delete "api-test-delete"
    # Verify it's gone
    assert_exit_code "deleted key returns exit 1" 1 secret "api-test-delete"

    # Test: secret_list includes stored keys
    echo "-- secret_list --"
    register_key "api-test-list-a"
    register_key "api-test-list-b"
    secret_set "api-test-list-a" "val-a"
    secret_set "api-test-list-b" "val-b"
    list_output=$(secret_list)
    assert_contains "list contains api-test-list-a" "api-test-list-a" "$list_output"
    assert_contains "list contains api-test-list-b" "api-test-list-b" "$list_output"

fi

# Test: secret service shows, switches, swaps back and picks (store stubbed)
echo "-- secret service --"
svc_out=$(
    secret_list() { printf 'alpha:K1\nbeta:K2\nalpha:K3\nbridge:proj:K4\n'; }
    SVC_STUB="$(mktemp -d)"
    printf '#!/bin/bash\ngrep -x bridge:proj\n' > "$SVC_STUB/fzf"
    chmod +x "$SVC_STUB/fzf"
    start="$SECRETS_SERVICE"
    echo "show=$(secret service)"
    secret service - >/dev/null 2>&1; echo "swap-without-previous=$?"
    secret service other >/dev/null; echo "switched=$SECRETS_SERVICE"
    echo "exported=$(bash -c 'echo "$SECRETS_SERVICE"')"
    secret service - >/dev/null; echo "swapped=$([[ "$SECRETS_SERVICE" == "$start" ]] && echo start)"
    secret service - >/dev/null; echo "swapped-again=$SECRETS_SERVICE"
    echo "list=$(secret service -l | tr '\n' ' ')"
    PATH="$SVC_STUB:$PATH" secret service -p >/dev/null; echo "picked=$SECRETS_SERVICE"
    rm -rf "$SVC_STUB"
)
assert_contains "secret service prints the current service" "show=$SECRETS_SERVICE" "$svc_out"
assert_contains "secret service - fails with no previous service" "swap-without-previous=1" "$svc_out"
assert_contains "secret service NAME switches" "switched=other" "$svc_out"
assert_contains "the switched service is exported to child processes" "exported=other" "$svc_out"
assert_contains "secret service - swaps back" "swapped=start" "$svc_out"
assert_contains "secret service - toggles like cd -" "swapped-again=other" "$svc_out"
assert_contains "secret service -l lists stored services once each" "alpha beta bridge:proj other" "$svc_out"
assert_contains "secret service -p switches to the picked service" "picked=bridge:proj" "$svc_out"
assert_eq "secret service in a subshell leaves this shell alone" "secrets-test-$$" "$SECRETS_SERVICE"

# Test: secret_set without VALUE stores the first line of a pipe and warns on
# stderr when more lines came (store stubbed). The ignored text must never be
# printed.
echo "-- secret_set warns about ignored piped lines --"
SET_DIR="$(mktemp -d)"
# Runs secret_set KEY on the given stdin with backend $1 stubbed to write the
# value to $SET_DIR/stored and exit with $STUB_SET_RC; prints the exit code.
piped_set() {
    local backend="$1"
    : > "$SET_DIR/stored"
    (
        # shellcheck disable=SC2034  # read by secret_set
        __SECRETS_BACKEND="$backend"
        eval "__secret_set_${backend}() { printf '%s' \"\$2\" > \"$SET_DIR/stored\"; return \"\${STUB_SET_RC:-0}\"; }"
        rc=0
        secret_set "SET_KEY" >"$SET_DIR/stdout" 2>"$SET_DIR/stderr" || rc=$?
        echo "$rc"
    )
}
for input_case in "one line:a\n" "no trailing newline:a" "trailing blank lines:a\n\n  \n"; do
    label="${input_case%%:*}"
    # shellcheck disable=SC2059  # the case's escapes are the input
    rc=$(printf "${input_case#*:}" | piped_set libsecret)
    assert_eq "$label: exit 0" "0" "$rc"
    assert_eq "$label: stores the line" "a" "$(cat "$SET_DIR/stored")"
    assert_eq "$label: no stderr" "" "$(cat "$SET_DIR/stderr")"
done
rc=$(printf 'a\nIGNORED-SECRET-TAIL\n' | piped_set libsecret)
err="$(cat "$SET_DIR/stderr")"
assert_eq "two lines: exit 0 (pass show | secret set keeps working)" "0" "$rc"
assert_eq "two lines: stores the first line" "a" "$(cat "$SET_DIR/stored")"
assert_contains "two lines: stderr says 1 line was ignored" "stored the first line only; 1 more line(s) ignored." "$err"
assert_contains "two lines: stderr says how to store a multi-line value" "pass it as VALUE: secret set SET_KEY \"\$(cat file)\"" "$err"
assert_eq "two lines: nothing on stdout" "" "$(cat "$SET_DIR/stdout")"
if grep -q IGNORED-SECRET-TAIL "$SET_DIR/stdout" "$SET_DIR/stderr"; then
    echo "  FAIL: the ignored text was printed"
    (( FAIL_COUNT++ )) || true
else
    echo "  PASS: the ignored text is never printed"
    (( PASS_COUNT++ )) || true
fi
printf -- '-----BEGIN PRIVATE KEY-----\nMIIE\nabcd\n\n-----END PRIVATE KEY-----' | piped_set libsecret >/dev/null
assert_contains "PEM without a final newline: counts the 3 non-blank lines after the first" "3 more line(s) ignored" "$(cat "$SET_DIR/stderr")"
rc=$(printf 'a\nb\n' | piped_set keychain)
err="$(cat "$SET_DIR/stderr")"
assert_eq "keychain, two lines: exit 0" "0" "$rc"
assert_contains "keychain, two lines: says the backend cannot store multi-line values" "keychain backend cannot store a multi-line value" "$err"
rc=$(printf 'FAILED-STORE-VALUE\nb\n' | STUB_SET_RC=5 piped_set libsecret)
err="$(cat "$SET_DIR/stderr")"
assert_eq "failed store: the backend's exit code" "5" "$rc"
assert_eq "failed store: one line naming the key, store and exit code" \
    "secret set: could not store 'SET_KEY' in the libsecret store (exit 5)" "$err"
if [[ "$err" == *stored* ]]; then
    echo "  FAIL: failed store: says 'stored'"
    (( FAIL_COUNT++ )) || true
else
    echo "  PASS: failed store: never says 'stored'"
    (( PASS_COUNT++ )) || true
fi
if grep -q FAILED-STORE-VALUE "$SET_DIR/stdout" "$SET_DIR/stderr"; then
    echo "  FAIL: failed store: the value was printed"
    (( FAIL_COUNT++ )) || true
else
    echo "  PASS: failed store: the value is never printed"
    (( PASS_COUNT++ )) || true
fi
rc=$(printf 'a\n' | STUB_SET_RC=1 piped_set credmanager)
assert_eq "credmanager failed store: exit 1" "1" "$rc"
assert_eq "credmanager failed store: says so" \
    "secret set: could not store 'SET_KEY' in the credmanager store (exit 1)" "$(cat "$SET_DIR/stderr")"
rc=$(printf 'a\n' | STUB_SET_RC=36 piped_set keychain)
assert_eq "keychain failed store (locked, 36): exit 36" "36" "$rc"
assert_eq "keychain failed store (locked, 36): says so" \
    "secret set: could not store 'SET_KEY' in the keychain store (exit 36)" "$(cat "$SET_DIR/stderr")"
rc=$(printf 'a\n' | STUB_SET_RC=2 piped_set keychain)
assert_eq "keychain refusal (2): exit 2" "2" "$rc"
assert_eq "keychain refusal (2): no second line (the backend already said why)" "" "$(cat "$SET_DIR/stderr")"
# VALUE given as an argument (no pipe): the same message, and the value stays out of it
rc=0
(
    # shellcheck disable=SC2034  # read by secret_set
    __SECRETS_BACKEND=libsecret
    __secret_set_libsecret() { return 1; }
    secret_set ARG_KEY "ARG-VALUE-SECRET" </dev/null >"$SET_DIR/stdout" 2>"$SET_DIR/stderr"
) || rc=$?
assert_eq "failed store with VALUE: exit 1" "1" "$rc"
assert_eq "failed store with VALUE: says so" \
    "secret set: could not store 'ARG_KEY' in the libsecret store (exit 1)" "$(cat "$SET_DIR/stderr")"
assert_eq "failed store with VALUE: nothing on stdout" "" "$(cat "$SET_DIR/stdout")"
if command -v zsh &>/dev/null; then
    zsh_out=$(printf 'a\nb\nc\n' | SECRETS_SERVICE="$SECRETS_SERVICE" SET_DIR="$SET_DIR" zsh -c '
        source "$1"
        __SECRETS_BACKEND=libsecret
        __secret_set_libsecret() { printf "%s" "$2" > "$SET_DIR/stored"; }
        secret_set SET_KEY 2>&1; echo "rc=$? stored=$(cat "$SET_DIR/stored")"' _ "$SCRIPT_DIR/../secrets.sh")
    assert_contains "zsh: two ignored lines reported" "2 more line(s) ignored" "$zsh_out"
    assert_contains "zsh: first line stored, exit 0" "rc=0 stored=a" "$zsh_out"
    zsh_out=$(printf 'a\n' | SECRETS_SERVICE="$SECRETS_SERVICE" zsh -c '
        source "$1"
        __SECRETS_BACKEND=libsecret
        __secret_set_libsecret() { return 1; }
        secret_set SET_KEY 2>&1; echo "rc=$?"' _ "$SCRIPT_DIR/../secrets.sh")
    assert_contains "zsh: failed store says so" "could not store 'SET_KEY' in the libsecret store (exit 1)" "$zsh_out"
    assert_contains "zsh: failed store keeps exit 1" "rc=1" "$zsh_out"
else
    echo "  SKIP: zsh not installed"
fi
rm -rf "$SET_DIR"

# Test: secret --help prints usage (works on all backends)
echo "-- secret --help --"
help_output=$(secret --help 2>&1)
assert_contains "secret --help contains Usage" "Usage:" "$help_output"
for verb in get set list delete fz unlock service; do
    assert_contains "secret --help lists $verb" "  $verb" "$help_output"
done
assert_exit_code "secret with no args returns exit 1" 1 secret
help_output=$(secret get --help 2>&1)
assert_contains "secret get --help mentions --all" "--all" "$help_output"
assert_exit_code "secret get with no key returns exit 1" 1 secret get

# Test: secret_set --help prints usage
echo "-- secret_set --help --"
help_output=$(secret_set --help 2>&1)
assert_contains "secret_set --help contains Usage" "Usage:" "$help_output"

# Test: secret_delete --help prints usage
echo "-- secret_delete --help --"
help_output=$(secret_delete --help 2>&1)
assert_contains "secret_delete --help contains Usage" "Usage:" "$help_output"

# Test: secret_list --help prints usage
echo "-- secret_list --help --"
help_output=$(secret_list --help 2>&1)
assert_contains "secret_list --help contains Usage" "Usage:" "$help_output"

# Test: backend detection returns a valid backend name
echo "-- backend detection --"
detected=$(__secrets_backend)
case "$detected" in
    keychain|credmanager|libsecret|file)
        echo "  PASS: backend detection returned valid name ($detected)"
        (( PASS_COUNT++ )) || true
        ;;
    *)
        echo "  FAIL: backend detection returned unknown name ($detected)"
        (( FAIL_COUNT++ )) || true
        ;;
esac

# Test: cached backend matches detection function
echo "-- cached backend consistency --"
assert_eq "cached backend matches detection" "$detected" "$__SECRETS_BACKEND"

# Test: SECRETS_DIR is set and valid
echo "-- SECRETS_DIR --"
if [[ -d "$SECRETS_DIR" && -f "$SECRETS_DIR/secrets.sh" ]]; then
    echo "  PASS: SECRETS_DIR points to valid directory with secrets.sh"
    (( PASS_COUNT++ )) || true
else
    echo "  FAIL: SECRETS_DIR='$SECRETS_DIR' is not valid"
    (( FAIL_COUNT++ )) || true
fi

# Test: SECRETS_SERVICE was preserved from our pre-source setting
echo "-- SECRETS_SERVICE preserved --"
assert_eq "SECRETS_SERVICE preserved from caller" "secrets-test-$$" "$SECRETS_SERVICE"

# Test: aliases exist
echo "-- aliases --"
if type sl &>/dev/null; then
    echo "  PASS: sl alias exists"
    (( PASS_COUNT++ )) || true
else
    echo "  FAIL: sl alias not defined"
    (( FAIL_COUNT++ )) || true
fi

if type sfz &>/dev/null; then
    echo "  PASS: sfz alias exists"
    (( PASS_COUNT++ )) || true
else
    echo "  FAIL: sfz alias not defined"
    (( FAIL_COUNT++ )) || true
fi

# Test: secret_delete with empty key returns exit 1
echo "-- secret_delete empty args --"
assert_exit_code "secret_delete with no args returns exit 1" 1 secret_delete

# Test: PowerShell Core on Linux/macOS is not Windows: pwsh alone must not
# select the Windows Credential Manager backend
echo "-- pwsh outside Windows --"
case "$OSTYPE" in
    msys*|cygwin*) echo "  SKIP: on Windows, pwsh does mean Credential Manager" ;;
    *)
        PWSH_STUB="$(mktemp -d)"
        printf '#!/bin/bash\nexit 0\n' > "$PWSH_STUB/pwsh"
        chmod +x "$PWSH_STUB/pwsh"
        detected=$(PATH="$PWSH_STUB:$PATH" bash -c 'source "$1"; echo "$__SECRETS_BACKEND"' _ "$SCRIPT_DIR/../secrets.sh")
        if [[ "$detected" != "credmanager" ]]; then
            echo "  PASS: pwsh on $OSTYPE keeps the native backend ($detected)"
            (( PASS_COUNT++ )) || true
        else
            echo "  FAIL: pwsh on $OSTYPE selected credmanager"
            (( FAIL_COUNT++ )) || true
        fi
        rm -rf "$PWSH_STUB"
        ;;
esac

# Test: secret_fz -c copies via wl-copy on Wayland (stubbed fzf/wl-copy and a
# stubbed store, so neither the real clipboard nor real secrets are touched).
# Skipped where pbcopy exists: it takes precedence on macOS.
echo "-- secret_fz -c on Wayland --"
if command -v pbcopy &>/dev/null; then
    echo "  SKIP: pbcopy present (macOS clipboard wins)"
else
    FZ_STUB="$(mktemp -d)"
    printf '#!/bin/bash\nhead -n1\n' > "$FZ_STUB/fzf"
    printf '#!/bin/bash\ncat > "%s/clipboard"\n' "$FZ_STUB" > "$FZ_STUB/wl-copy"
    chmod +x "$FZ_STUB/fzf" "$FZ_STUB/wl-copy"
    fz_out=$(
        # shellcheck disable=SC2034  # read by secret_fz
        PATH="$FZ_STUB:$PATH" WAYLAND_DISPLAY=wayland-test
        secret_list() { echo "FZ_KEY"; }
        secret_get() { printf 'fz-value'; }
        secret_fz -c
    )
    assert_contains "secret_fz -c reports the copy" "Copied to clipboard: FZ_KEY" "$fz_out"
    assert_eq "secret_fz -c puts the value on the Wayland clipboard" "fz-value" "$(cat "$FZ_STUB/clipboard" 2>/dev/null)"
    rm -rf "$FZ_STUB"
fi

# Test: values that look like echo options (-n, -e, -E, -neE) come back as-is.
# `echo "$value"` treats them as flags and prints nothing, so a secret whose
# whole value is "-n" read back blank.
echo "-- option-like values survive secret_get --"
OPT_DIR="$(mktemp -d)"
printf 'OPT_N=-n\nOPT_E=-e\nOPT_CAP_E=-E\nOPT_NEE=-neE\n' > "$OPT_DIR/tokens"
for pair in "OPT_N:-n" "OPT_E:-e" "OPT_CAP_E:-E" "OPT_NEE:-neE"; do
    opt_key="${pair%%:*}"
    opt_value="${pair#*:}"
    # shellcheck disable=SC2034  # read by secret_get / the file backend
    result=$(
        __SECRETS_BACKEND="file"
        SECRETS_FILE_PATH="$OPT_DIR/tokens"
        secret_get "$opt_key" || true
    )
    assert_eq "file fallback returns '$opt_value' exactly" "$opt_value" "$result"
    result=$(
        __SECRETS_BACKEND="libsecret"
        __secret_get_libsecret() { printf '%s' "$opt_value"; }
        secret_get "$opt_key" || true
    )
    assert_eq "native backend value '$opt_value' printed exactly" "$opt_value" "$result"
done

# Test: __secret_get_native reads the store only. secret_get fills a missing
# value from SECRETS_FILE_PATH (~/.accessTokens); secrets-backup and
# secrets-doctor --probe compare the store itself and must not see that file.
echo "-- __secret_get_native skips the file fallback --"
NATIVE_DIR="$(mktemp -d)"
printf 'FILE_ONLY_KEY=from-file\n' > "$NATIVE_DIR/tokens"
for native_backend in libsecret credmanager; do
    # shellcheck disable=SC2034  # read by secret_get / the file backend
    result=$(
        __SECRETS_BACKEND="$native_backend"
        SECRETS_FILE_PATH="$NATIVE_DIR/tokens"
        __secret_get_libsecret() { return 1; }
        __secret_get_credmanager() { return 1; }
        rc=0; out=$(__secret_get_native FILE_ONLY_KEY 2>&1) || rc=$?
        echo "native=[$out] rc=$rc"
        rc=0; out=$(__secret_get_native -a FILE_ONLY_KEY 2>&1) || rc=$?
        echo "native-a=[$out] rc=$rc"
        echo "get=[$(secret_get FILE_ONLY_KEY 2>/dev/null)]"
    )
    assert_contains "$native_backend: native read of a file-only key is empty, exit 1" "native=[] rc=1" "$result"
    assert_contains "$native_backend: native -a read of a file-only key is empty, exit 1" "native-a=[] rc=1" "$result"
    assert_contains "$native_backend: secret_get still falls back to the file" "get=[from-file]" "$result"
done
# shellcheck disable=SC2034  # read by secret_get / the file backend
result=$(
    __SECRETS_BACKEND="libsecret"
    SECRETS_FILE_PATH="$NATIVE_DIR/tokens"
    __secret_get_libsecret() { printf '%s' "from-store"; }
    rc=0; out=$(__secret_get_native FILE_ONLY_KEY) || rc=$?
    echo "native=[$out] rc=$rc"
)
assert_eq "native read returns the store's value, not the file's" "native=[from-store] rc=0" "$result"
# shellcheck disable=SC2034  # read by the file backend
result=$(
    __SECRETS_BACKEND="file"
    SECRETS_FILE_PATH="$NATIVE_DIR/tokens"
    rc=0; out=$(__secret_get_native FILE_ONLY_KEY) || rc=$?
    echo "native=[$out] rc=$rc"
)
assert_eq "file backend: the file is the store secret_list lists" "native=[from-file] rc=0" "$result"
# Locked keychain: exit 2 from the native read, and secret_get still records
# security's raw code in this shell
result=$(
    PATH="$STUB_DIR:$PATH"
    __SECRETS_BACKEND="keychain"
    export STUB_SECURITY_FIND_RC=36
    rc=0; __secret_get_native "$stub_key" >/dev/null 2>&1 || rc=$?
    echo "native rc=$rc"
    __SECRETS_LAST_RC=0
    secret_get "$stub_key" >/dev/null 2>&1 || true
    echo "last-rc=$__SECRETS_LAST_RC"
)
assert_contains "locked keychain: native read exits 2" "native rc=2" "$result"
assert_contains "locked keychain: secret_get keeps __SECRETS_LAST_RC in the caller's shell" "last-rc=36" "$result"
rm -rf "$NATIVE_DIR"

# Test: secret_fz prints and copies an option-like value unchanged. xclip is
# stubbed and Wayland unset so the xclip branch runs; skipped where pbcopy
# exists (it takes precedence on macOS).
echo "-- secret_fz with an option-like value --"
if command -v pbcopy &>/dev/null; then
    echo "  SKIP: pbcopy present (macOS clipboard wins)"
else
    printf '#!/bin/bash\nhead -n1\n' > "$OPT_DIR/fzf"
    printf '#!/bin/bash\ncat > "%s/clipboard"\n' "$OPT_DIR" > "$OPT_DIR/xclip"
    chmod +x "$OPT_DIR/fzf" "$OPT_DIR/xclip"
    fz_out=$(
        # shellcheck disable=SC2034  # read by secret_fz
        PATH="$OPT_DIR:$PATH"
        unset WAYLAND_DISPLAY
        secret_list() { echo "FZ_KEY"; }
        secret_get() { printf '%s' '-n'; }
        secret_fz -c || true
    )
    assert_contains "secret_fz -c via xclip reports the copy" "Copied to clipboard: FZ_KEY" "$fz_out"
    assert_eq "secret_fz -c puts '-n' on the xclip clipboard" "-n" "$(cat "$OPT_DIR/clipboard" 2>/dev/null)"
    fz_out=$(
        # shellcheck disable=SC2034  # read by secret_fz
        PATH="$OPT_DIR:$PATH"
        secret_list() { echo "FZ_KEY"; }
        secret_get() { printf '%s' '-e'; }
        secret_fz || true
    )
    assert_eq "secret_fz without -c prints '-e' exactly" "-e" "$fz_out"
fi
rm -rf "$OPT_DIR"

# Test: secret_fz -p previews names with spaces, quotes and $(...) as data.
# fzf replaces {} with the single-quoted line and runs --preview with
# `$SHELL -c`; the stub fzf below does the same for the first line it reads.
# The library sits in a directory whose name holds a space and a quote, and
# its wrapper forces the file backend (SECRETS_FILE_PATH) so the preview
# shell never reaches a real store; it also records the service it sees.
echo "-- secret_fz -p preview --"
FZP_DIR="$(mktemp -d)"
# shellcheck disable=SC2089  # the quote is part of the directory name
FZP_LIB_DIR="$FZP_DIR/lib dir 'q'"
mkdir -p "$FZP_LIB_DIR" "$FZP_DIR/bin"
FZP_MARK="$FZP_DIR/mark"
FZP_DOLLAR_KEY="x\$(touch $FZP_MARK)"
printf '%s\n' "a b=space-value" "it's=quote-value" "$FZP_DOLLAR_KEY=dollar-value" > "$FZP_DIR/tokens"
cat > "$FZP_LIB_DIR/secrets.sh" << 'EOF'
source "$FZP_REAL_LIB"
__SECRETS_BACKEND=file
printf '%s\n' "$SECRETS_SERVICE" > "$FZP_DIR/service"
EOF
cat > "$FZP_DIR/bin/fzf" << 'EOF'
#!/bin/bash
IFS= read -r line
preview=""
for arg in "$@"; do
    case "$arg" in --preview=*) preview="${arg#--preview=}" ;; esac
done
sq="'"
esc="'\\''"
quoted="'${line//$sq/$esc}'"
"$SHELL" -c "${preview//\{\}/"$quoted"}" > "$FZP_DIR/preview" 2>&1
EOF
chmod +x "$FZP_DIR/bin/fzf"
# fz_preview SHELL KEY [secret_fz flags...]: prints what the preview showed
fz_preview() {
    local preview_shell="$1" key="$2"
    shift 2
    : > "$FZP_DIR/preview"
    (
        PATH="$FZP_DIR/bin:$PATH"
        # shellcheck disable=SC2030  # the override stays in this subshell
        SHELL="$preview_shell"
        SECRETS_DIR="$FZP_LIB_DIR"
        export FZP_DIR FZP_REAL_LIB="$SCRIPT_DIR/../secrets.sh" SECRETS_FILE_PATH="$FZP_DIR/tokens"
        secret_list() { printf '%s\n' "$FZP_KEY"; }
        FZP_KEY="$key" secret_fz "$@" >/dev/null 2>&1 || true
    )
    cat "$FZP_DIR/preview"
}
fz_shells=("$(command -v bash)")
if command -v zsh &>/dev/null; then
    fz_shells+=("$(command -v zsh)")
else
    echo "  SKIP: zsh not installed (preview under SHELL=zsh)"
fi
for fz_shell in "${fz_shells[@]}"; do
    label="SHELL=${fz_shell##*/}"
    assert_eq "$label: a name with a space previews its value" "space-value" "$(fz_preview "$fz_shell" "a b" -p)"
    assert_eq "$label: -a: a name with a space previews its value" "space-value" "$(fz_preview "$fz_shell" "a b" -a -p)"
    assert_eq "$label: a name with a quote previews its value" "quote-value" "$(fz_preview "$fz_shell" "it's" -p)"
    rm -f "$FZP_MARK"
    assert_eq "$label: a name with \$(...) previews its value" "dollar-value" "$(fz_preview "$fz_shell" "$FZP_DOLLAR_KEY" -p)"
    if [[ -e "$FZP_MARK" ]]; then
        echo "  FAIL: $label: the \$(...) in a name ran as a command"
        (( FAIL_COUNT++ )) || true
    else
        echo "  PASS: $label: the \$(...) in a name never runs"
        (( PASS_COUNT++ )) || true
    fi
done
fz_svc=$(
    # shellcheck disable=SC2031  # set apart from the export in this subshell
    export -n SECRETS_SERVICE
    SECRETS_SERVICE="fz-unexported-$$"
    fz_preview "$(command -v bash)" "a b" -p >/dev/null
    cat "$FZP_DIR/service" 2>/dev/null || true
)
assert_eq "the preview uses the caller's unexported SECRETS_SERVICE" "fz-unexported-$$" "$fz_svc"
# sfz is mostly called from an interactive zsh: the library sourced there
# builds the same preview
if command -v zsh &>/dev/null; then
    : > "$FZP_DIR/preview"
    rm -f "$FZP_MARK"
    (
        PATH="$FZP_DIR/bin:$PATH"
        SHELL="$(command -v zsh)"
        # shellcheck disable=SC2090  # the quote is part of the directory name
        export FZP_DIR FZP_LIB_DIR FZP_KEY="$FZP_DOLLAR_KEY"
        export FZP_REAL_LIB="$SCRIPT_DIR/../secrets.sh" SECRETS_FILE_PATH="$FZP_DIR/tokens"
        # shellcheck disable=SC2016  # expanded by zsh
        zsh -c '
            source "$FZP_REAL_LIB"
            SECRETS_DIR="$FZP_LIB_DIR"
            secret_list() { printf "%s\n" "$FZP_KEY"; }
            secret_fz -a -p >/dev/null 2>&1' || true
    )
    assert_eq "zsh caller: a name with \$(...) previews its value" "dollar-value" "$(cat "$FZP_DIR/preview")"
    assert_eq "zsh caller: the \$(...) in a name never runs" "no-mark" "$([[ -e "$FZP_MARK" ]] && echo mark || echo no-mark)"
fi
rm -rf "$FZP_DIR"

# ─────────────────────────────────────────────────────────────────────────────
#   Results
# ─────────────────────────────────────────────────────────────────────────────

echo ""
echo "=== Results: $PASS_COUNT passed, $FAIL_COUNT failed ==="

if [[ "$FAIL_COUNT" -gt 0 ]]; then
    exit 1
fi
