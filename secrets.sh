#!/bin/bash
# secrets.sh - Cross-platform secrets management library
#
# Supports macOS Keychain, Windows Credential Manager, Linux libsecret,
# and file-based fallback. Auto-detects the best available backend.
#
# Usage:
#   source /path/to/secrets.sh
#
#   secret <verb> ...       - Verb form of the commands below:
#                             get, set, list|ls, delete|rm, fz, unlock
#   secret KEY              - Get a secret from the current service (= secret get)
#   secret -a KEY           - Get a secret from any service (--all)
#   secret_set KEY [VALUE]  - Store a secret (no VALUE: read from stdin)
#   secret_list             - List secrets in current service
#   secret_list -a          - List ALL secrets across services (--all)
#   secret_delete KEY       - Remove a secret
#   secret_fz               - Interactive fzf selection
#   secret_fz -a            - Interactive fzf selection (all services)
#   secret_fz -p            - With preview pane showing values
#   secret_fz -c            - Select and copy to clipboard
#   secret_unlock           - Unlock a locked macOS login keychain (keychain backend)
#
# Aliases: sl (secret_list), sfz (secret_fz)
# Use -h or --help on any command for usage info
#
# Configuration:
#   SECRETS_SERVICE  - Namespace for secrets (default: "secrets")
#   SECRETS_FILE_PATH - Override file backend path (default: ~/.accessTokens)
#   SECRETS_KEYCHAIN  - Keychain file for lock checks/unlock (macOS,
#                       default: ~/Library/Keychains/login.keychain-db)
#   SECRETS_AUTO_UNLOCK - Set to 1 to prompt once on the TTY at source time
#                       when the keychain is locked (macOS, default: 0).
#                       Never prompts without a TTY (scripts, CI, MCP spawns).

# ─────────────────────────────────────────────────────────────────────────────
#   Initialization
# ─────────────────────────────────────────────────────────────────────────────

# Support both bash (BASH_SOURCE) and zsh (%x prompt expansion).
# In bash, `builtin cd` bypasses any user-defined cd function (e.g. one that
# auto-lists); its output is discarded so only `pwd -P` reaches this command
# substitution. The zsh branch resolves the path without cd, so needs no guard.
if [ -n "${ZSH_VERSION:-}" ]; then
    # shellcheck disable=SC2296,SC2298  # zsh-only expansion, never run by bash
    SECRETS_DIR="${${(%):-%x}:A:h}"
elif [ -n "${BASH_SOURCE[0]:-}" ]; then
    SECRETS_DIR="$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)"
else
    # Fallback to a known location
    SECRETS_DIR="${HOME}/.local/lib/secrets"
fi

# Default service namespace (callers can set this before sourcing)
: "${SECRETS_SERVICE:=secrets}"

# ─────────────────────────────────────────────────────────────────────────────
#   Backend Detection
# ─────────────────────────────────────────────────────────────────────────────

__secrets_backend() {
    if [[ "$OSTYPE" == darwin* ]] && command -v security &>/dev/null; then
        echo "keychain"
    # powershell.exe means Windows (Git Bash, or WSL interop); pwsh alone is
    # PowerShell Core, also common on Linux/macOS where there is no
    # Credential Manager, so it only counts on Windows itself.
    elif command -v powershell.exe &>/dev/null || \
         { [[ "$OSTYPE" == msys* || "$OSTYPE" == cygwin* ]] && command -v pwsh &>/dev/null; }; then
        echo "credmanager"
    elif command -v secret-tool &>/dev/null; then
        echo "libsecret"
    else
        echo "file"
    fi
}

# Detect once and cache the result
__SECRETS_BACKEND="$(__secrets_backend)"

# ─────────────────────────────────────────────────────────────────────────────
#   Backend Sourcing
# ─────────────────────────────────────────────────────────────────────────────

case "$__SECRETS_BACKEND" in
    keychain)    source "$SECRETS_DIR/backends/keychain.sh" ;;
    credmanager) source "$SECRETS_DIR/backends/credmanager.sh" ;;
    libsecret)   source "$SECRETS_DIR/backends/libsecret.sh" ;;
    file)        source "$SECRETS_DIR/backends/file.sh" ;;
esac

# File backend is always sourced for fallback lookups
if [[ "$__SECRETS_BACKEND" != "file" ]]; then
    source "$SECRETS_DIR/backends/file.sh"
fi

# ─────────────────────────────────────────────────────────────────────────────
#   Public API
# ─────────────────────────────────────────────────────────────────────────────

# `secret <verb> ...` dispatches to the secret_* functions. Anything that is
# not a verb is a key, so `secret KEY` and `secret -a KEY` keep working; a key
# literally named like a verb needs `secret get <name>`.
secret() {
    case "${1:-}" in
        get)            shift; secret_get "$@" ;;
        set)            shift; secret_set "$@" ;;
        list|ls)        shift; secret_list "$@" ;;
        delete|rm)      shift; secret_delete "$@" ;;
        fz)             shift; secret_fz "$@" ;;
        unlock)         shift; secret_unlock "$@" ;;
        service)        shift; secret_service "$@" ;;
        backup)         shift; __secret_backup push "$@" ;;
        restore)        shift; __secret_backup pull "$@" ;;
        help|-h|--help) __secret_usage ;;
        "")             __secret_usage >&2; return 1 ;;
        *)              secret_get "$@" ;;
    esac
}

__secret_usage() {
    cat <<EOF
Usage: secret <command> [args]

Commands:
  get [-a] KEY        Print a secret (also: secret KEY)
  set KEY [VALUE]     Store a secret; without VALUE it is read from stdin
                      (hidden prompt on a terminal), keeping it out of history
  list [-a]           List keys (alias: ls)
  delete KEY          Remove a secret (alias: rm)
  fz [-a|-p|-c]       Pick a secret with fzf
  unlock              Unlock a locked macOS login keychain
  service [NAME|-|-p] Show, switch, swap back to or pick the service
  backup [-a] [-n]    Copy secrets to Bitwarden, a folder per service
  restore [-a] [-n]   Copy them back from Bitwarden (--force overwrites)

  -a  every service, not just the current one
  -n  dry run: report what would change, change nothing

Service: $SECRETS_SERVICE. Run 'secret <command> -h' for a command's options.
EOF
}

# Switches SECRETS_SERVICE for the current shell only, which is why this has
# to be a function the shell sources, not a CLI. The previous name is kept so
# `secret service -` can swap back, like `cd -`.
secret_service() {
    local target=""
    case "${1:-}" in
        -h|--help)
            cat <<EOF
Usage: secret service [NAME|-|-p]

Show or change the service (namespace) secrets are read from and saved to.
The change lasts for this shell only; new shells start on their default.

  secret service          Print the current service
  secret service NAME     Switch to NAME (it need not exist yet)
  secret service -        Swap back to the previous service
  secret service -p       Pick from the services that hold secrets (fzf)
  secret service -l       List the services that hold secrets
EOF
            return 0 ;;
        "")
            echo "$SECRETS_SERVICE"
            return 0 ;;
        -l|--list)
            __secret_services
            return ;;
        -)
            [[ -z "${__SECRETS_PREV_SERVICE:-}" ]] && { echo "No previous service in this shell" >&2; return 1; }
            target="$__SECRETS_PREV_SERVICE" ;;
        -p|--pick)
            command -v fzf &>/dev/null || { echo "fzf is required for secret service -p" >&2; return 1; }
            target=$(__secret_services | fzf --height=40% --reverse \
                --prompt="service> " --header="current: $SECRETS_SERVICE") || return 130
            ;;
        -*)
            echo "Unknown option: $1. Use -h for help." >&2
            return 1 ;;
        *)
            target="$1" ;;
    esac

    if [[ "$target" != "$SECRETS_SERVICE" ]]; then
        __SECRETS_PREV_SERVICE="$SECRETS_SERVICE"
        export SECRETS_SERVICE="$target"
    fi
    echo "service: $SECRETS_SERVICE"
}

# The Bitwarden backup is a CLI (bin/secrets-backup): on PATH once installed,
# next to the library in a checkout.
__secret_backup() {
    local cli
    cli=$(command -v secrets-backup 2>/dev/null) || cli="$SECRETS_DIR/bin/secrets-backup"
    [[ -x "$cli" ]] || { echo "secrets-backup not found; run install.sh" >&2; return 1; }
    SECRETS_SERVICE="$SECRETS_SERVICE" "$cli" "$@"
}

# Services that hold at least one secret, plus the current one even if empty.
# `secret list -a` prints service:key and service names may themselves hold a
# colon (secrets-bridge uses secrets-bridge:<project>), so split at the last one.
__secret_services() {
    { echo "$SECRETS_SERVICE"; secret_list -a 2>/dev/null | sed 's/:[^:]*$//'; } | sort -u
}

secret_get() {
    local all_services=false
    local key=""

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                cat <<EOF
Usage: secret get [-a|--all] KEY   (or: secret [-a|--all] KEY)

Get a secret value from the secret store.

Options:
  -a, --all    Search across ALL services, not just $SECRETS_SERVICE
  -h, --help   Show this help message

Examples:
  secret OPENAI_API_KEY                    # From $SECRETS_SERVICE service
  secret -a "service:account"              # From any service (use format from sl -a)
EOF
                return 0 ;;
            -a|--all) all_services=true; shift ;;
            -*) echo "Unknown option: $1. Use -h for help." >&2; return 1 ;;
            *) key="$1"; shift ;;
        esac
    done

    [[ -z "$key" ]] && { echo "Usage: secret get [-a|--all] KEY (use -h for help)" >&2; return 1; }

    # Native store first. Called directly, not in $(...), so it prints the
    # value itself and __SECRETS_LAST_RC lands in this shell. A locked
    # keychain (2) is not a missing secret: falling through to the file here
    # would mask the real cause behind "not found".
    local rc=0
    if [[ "$all_services" == true ]]; then
        __secret_get_native -a "$key" || rc=$?
    else
        __secret_get_native "$key" || rc=$?
    fi
    case "$rc" in
        0) return 0 ;;
        2) return 2 ;;
    esac

    # Fallback to file if native store returned empty (on the file backend
    # the native read already was the file)
    local value=""
    if [[ "$__SECRETS_BACKEND" != "file" ]]; then
        value=$(__secret_get_file "$key")
    fi

    if [[ -n "$value" ]]; then
        printf '%s\n' "$value"
    else
        echo "Secret '$key' not found" >&2
        return 1
    fi
}

# __secret_get_native [-a] KEY: the value from the detected backend only,
# without secret_get's fallback to ~/.accessTokens ($SECRETS_FILE_PATH). It
# reads the store secret_list lists and secret_set writes, so tools that
# compare or copy that store (secrets-backup, secrets-doctor --probe) see what
# is really in it. On a machine with no OS store (file backend) that store is
# the file itself. -a searches every service, as in secret_get.
# Returns 0 and prints the value; 1 when the store has no value for KEY;
# 2 when the keychain is locked or access was denied (said on stderr).
# On the keychain backend __SECRETS_LAST_RC keeps security's raw exit code.
__secret_get_native() {
    local all_services=false key value=""
    [[ "${1:-}" == "-a" ]] && { all_services=true; shift; }
    key="${1:-}"
    [[ -z "$key" ]] && return 1

    case "$__SECRETS_BACKEND:$all_services" in
        keychain:true)
            # $(...) runs in a subshell: re-record the exit code here so
            # __SECRETS_LAST_RC is meaningful in this shell too.
            value=$(__secret_get_keychain_any "$key")
            __SECRETS_LAST_RC=$?
            ;;
        keychain:false)
            value=$(__secret_get_keychain "$key")
            __SECRETS_LAST_RC=$?
            ;;
        credmanager:*)
            # credmanager has no cross-service search; try current service
            value=$(__secret_get_credmanager "$key")
            ;;
        libsecret:true)
            value=$(__secret_get_libsecret_any "$key")
            ;;
        libsecret:false)
            value=$(__secret_get_libsecret "$key")
            ;;
        file:*)
            value=$(__secret_get_file "$key")
            ;;
    esac

    # 36 = locked with no UI to prompt, 51 = prompt denied/cancelled
    if [[ "$__SECRETS_BACKEND" == "keychain" ]]; then
        case "${__SECRETS_LAST_RC:-0}" in
            36|51)
                echo "[secrets] keychain is locked or access was denied (security exit $__SECRETS_LAST_RC) — run: secret_unlock" >&2
                return 2
                ;;
        esac
    fi

    [[ -n "$value" ]] || return 1
    printf '%s\n' "$value"
}

secret_set() {
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        cat <<EOF
Usage: secret set KEY [VALUE]   (or: secret_set KEY [VALUE])

Store a secret in the native secret store ($SECRETS_SERVICE service).
Without VALUE it is read from stdin: a hidden prompt on a terminal, the
first line of a pipe otherwise (it warns on stderr when the pipe had more
lines). Either way it stays out of shell history.

Examples:
  secret set OPENAI_API_KEY               # prompts, input hidden
  pass show openai | secret set OPENAI_API_KEY
  secret set MY_TOKEN "abc123"
EOF
        return 0
    fi

    local key="${1:-}"
    local value="${2:-}"
    local ignored_lines=0
    if [[ -n "$key" && $# -lt 2 ]]; then
        if [[ -t 0 ]]; then
            printf 'Value for %s: ' "$key" >&2
            IFS= read -rs value
            printf '\n' >&2
        else
            IFS= read -r value || true
            # Only the first line is stored (`pass show` puts metadata after
            # the password), but say so when more came: a multi-line
            # credential piped in would otherwise be cut to its first line
            # silently. Builtins only, so the rest never reaches a child
            # process or a temp file.
            local rest="" rest_line
            IFS= read -r -d '' rest || true
            while [[ -n "$rest" ]]; do
                rest_line="${rest%%$'\n'*}"
                if [[ "$rest" == *$'\n'* ]]; then rest="${rest#*$'\n'}"; else rest=""; fi
                if [[ "$rest_line" == *[![:space:]]* ]]; then ignored_lines=$((ignored_lines + 1)); fi
            done
            unset rest rest_line
        fi
    fi
    [[ -z "$key" || -z "$value" ]] && { echo "Usage: secret_set KEY VALUE (use -h for help)" >&2; return 1; }

    local backend="$__SECRETS_BACKEND"
    local rc=0

    case "$backend" in
        keychain)
            __secret_set_keychain "$key" "$value" || rc=$?
            ;;
        credmanager)
            __secret_set_credmanager "$key" "$value" || rc=$?
            ;;
        libsecret)
            __secret_set_libsecret "$key" "$value" || rc=$?
            ;;
        file)
            echo "No native secret store available. Cannot store secrets with file backend." >&2
            return 1
            ;;
    esac

    # A failed store must not look like a saved one: the prompt comes back
    # either way. The keychain's own refusals (newline, too long: rc 2) have
    # already said why; every other failure gets one line here.
    if (( rc != 0 )) && ! [[ "$backend" == "keychain" && $rc -eq 2 ]]; then
        echo "secret set: could not store '$key' in the $backend store (exit $rc)" >&2
    fi

    if (( rc == 0 && ignored_lines > 0 )); then
        if [[ "$backend" == "keychain" ]]; then
            echo "secret set: stored the first line only; $ignored_lines more line(s) ignored. The keychain backend cannot store a multi-line value." >&2
        else
            # shellcheck disable=SC2016  # the $(cat file) is advice to print, not to run
            echo "secret set: stored the first line only; $ignored_lines more line(s) ignored. For a multi-line value pass it as VALUE: secret set $key \"\$(cat file)\"" >&2
        fi
    fi
    return "$rc"
}

secret_delete() {
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        cat <<EOF
Usage: secret_delete KEY

Remove a secret from the native secret store ($SECRETS_SERVICE service).

Examples:
  secret_delete OLD_API_KEY
EOF
        return 0
    fi

    local key="${1:-}"
    [[ -z "$key" ]] && { echo "Usage: secret_delete KEY (use -h for help)" >&2; return 1; }

    local backend="$__SECRETS_BACKEND"

    case "$backend" in
        keychain)
            __secret_delete_keychain "$key"
            ;;
        credmanager)
            __secret_delete_credmanager "$key"
            ;;
        libsecret)
            __secret_delete_libsecret "$key"
            ;;
        file)
            echo "No native secret store available." >&2
            return 1
            ;;
    esac
}

secret_unlock() {
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        cat <<EOF
Usage: secret_unlock

Unlock the macOS login keychain from this terminal (keychain backend only).
'security' prompts for your macOS login password on the TTY; the password is
never passed as an argument or stored by this library.

Use it when 'secret' reports "keychain is locked" (security exit 36), which
happens when no GUI prompt can be shown — e.g. inside a tmux server started
outside the graphical login session.

Set SECRETS_AUTO_UNLOCK=1 before sourcing to run this automatically at shell
start (interactive TTY only).
EOF
        return 0
    fi

    local backend="$__SECRETS_BACKEND"

    if [[ "$backend" != "keychain" ]]; then
        echo "secret_unlock: only applicable to the keychain backend (current: $backend)" >&2
        return 0
    fi

    __secret_unlock_keychain
}

secret_list() {
    local all_services=false

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                cat <<EOF
Usage: secret_list [-a|--all]

List secrets from the secret store.

Options:
  -a, --all    List ALL entries across services (format: service:account)
  -h, --help   Show this help message

Alias: sl

Examples:
  secret_list              # List $SECRETS_SERVICE secrets only
  sl -a                    # List all entries
  sl -a | grep github      # Search all entries
EOF
                return 0 ;;
            -a|--all) all_services=true; shift ;;
            -*) echo "Unknown option: $1. Use -h for help." >&2; return 1 ;;
            *) shift ;;
        esac
    done

    local backend="$__SECRETS_BACKEND"

    if [[ "$all_services" == true ]]; then
        case "$backend" in
            keychain)
                __secret_list_keychain_all
                ;;
            credmanager)
                __secret_list_credmanager_all
                ;;
            libsecret)
                __secret_list_libsecret_all
                ;;
            file)
                __secret_list_file
                ;;
        esac
    else
        case "$backend" in
            keychain)
                __secret_list_keychain
                ;;
            credmanager)
                __secret_list_credmanager
                ;;
            libsecret)
                __secret_list_libsecret
                ;;
            file)
                __secret_list_file
                ;;
        esac
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
#   Interactive Selection
# ─────────────────────────────────────────────────────────────────────────────

secret_fz() {
    local all_flag=""
    local copy=false
    local preview=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                cat <<'EOF'
Usage: secret_fz [-a|--all] [-p|--preview] [-c|--copy]

Interactive secret selection using fzf.

Options:
  -a, --all      Browse ALL entries, not just current service
  -p, --preview  Show secret value in preview pane
  -c, --copy     Copy selected secret to clipboard (instead of printing)
  -h, --help     Show this help message

Alias: sfz

Examples:
  sfz                # Browse current service secrets
  sfz -a -p          # Browse all with preview
  sfz -c             # Select and copy to clipboard
  sfz -a -p -c       # All options combined
EOF
                return 0 ;;
            -a|--all) all_flag="-a"; shift ;;
            -c|--copy) copy=true; shift ;;
            -p|--preview) preview=true; shift ;;
            -*) echo "Unknown option: $1. Use -h for help." >&2; return 1 ;;
            *) shift ;;
        esac
    done

    if ! command -v fzf &>/dev/null; then
        echo "fzf is required for secret_fz" >&2
        return 1
    fi

    # The preview runs in a new `$SHELL -c` (bash or zsh). fzf replaces a bare
    # {} with the single-quoted line, so it must stay unquoted here: quoting
    # it again would hand names with spaces, quotes or $(...) to that shell
    # unquoted. The library path and service reach it through the
    # environment, so a path with a quote, or a service set but not
    # exported, still works.
    local fzf_opts=(--header="Select secret (Enter=print, Ctrl-C=cancel)")
    if [[ "$preview" == true ]]; then
        # shellcheck disable=SC2016  # expanded by the preview shell
        fzf_opts+=(
            --preview='source "$SECRETS_FZ_LIB" 2>/dev/null; secret_get '"$all_flag"' {} 2>/dev/null || echo "[Access denied or not found]"'
            --preview-window=down:3:wrap
        )
    fi

    local selected
    selected=$(secret_list $all_flag | SECRETS_FZ_LIB="$SECRETS_DIR/secrets.sh" SECRETS_SERVICE="$SECRETS_SERVICE" fzf "${fzf_opts[@]}")

    [[ -z "$selected" ]] && return 0

    local value
    value=$(secret_get $all_flag "$selected" 2>/dev/null)

    if [[ -n "$value" ]]; then
        if [[ "$copy" == true ]] && command -v pbcopy &>/dev/null; then
            printf '%s' "$value" | pbcopy
            echo "Copied to clipboard: $selected"
        elif [[ "$copy" == true && -n "${WAYLAND_DISPLAY:-}" ]] && command -v wl-copy &>/dev/null; then
            printf '%s' "$value" | wl-copy
            echo "Copied to clipboard: $selected"
        elif [[ "$copy" == true ]] && command -v xclip &>/dev/null; then
            printf '%s' "$value" | xclip -selection clipboard
            echo "Copied to clipboard: $selected"
        elif [[ "$copy" == true ]] && command -v clip.exe &>/dev/null; then
            printf '%s' "$value" | clip.exe
            echo "Copied to clipboard: $selected"
        else
            printf '%s\n' "$value"
        fi
    else
        echo "Could not retrieve secret" >&2
        return 1
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
#   Aliases
# ─────────────────────────────────────────────────────────────────────────────

sl() { secret_list "$@"; }
sfz() { secret_fz "$@"; }

# ─────────────────────────────────────────────────────────────────────────────
#   Auto-Unlock (opt-in)
# ─────────────────────────────────────────────────────────────────────────────

# With SECRETS_AUTO_UNLOCK=1, prompt once on the TTY when the keychain is
# locked, before the caller's `secret` calls silently return empty. Runs only
# with a controlling TTY (never in scripts, CI or MCP server spawns), is a
# no-op once unlocked, and never aborts sourcing.
if [[ "${SECRETS_AUTO_UNLOCK:-0}" == "1" && "$__SECRETS_BACKEND" == "keychain" ]]; then
    if { : </dev/tty; } 2>/dev/null && __secret_keychain_locked; then
        __secret_unlock_keychain || true
    fi
fi
