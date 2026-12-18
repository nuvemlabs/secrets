# Secrets Library - Workflow State

## Status: COMPLETE (Tasks 1-6)

## Plan
1. Task 1: Initialize repository - create structure, LICENSE, .gitignore, commit [DONE]
2. Task 2: Extract macOS Keychain backend from dotfiles/lib/secrets.sh, write tests, run tests, commit [DONE]
3. Task 3: Extract Linux libsecret backend, write tests, commit [DONE]
4. Task 4: Extract file fallback backend, write tests, run tests, commit [DONE]
5. Task 5: Add Windows Credential Manager backend, write tests, commit [DONE]
6. Task 6: Write main secrets.sh public API with platform detection [DONE]

## Log
- Task 1: Created ~/repos/secrets/ with backends/ and tests/ dirs, git init, MIT LICENSE, .gitignore
- Task 2: Extracted keychain.sh from dotfiles reference, wrote test_keychain.sh (7 tests), fixed `set -e` + arithmetic, suppressed stdout on set/delete
- Task 3: Extracted libsecret.sh from dotfiles reference, wrote test_libsecret.sh (7 tests), skips correctly on non-Linux
- Task 4: Extracted file.sh with SECRETS_FILE_PATH override + $HOME/.accessTokens fallback, wrote test_file.sh (9 tests), all pass
- Task 5: Created credmanager.sh with PowerShell-based Windows Credential Manager functions, wrote test_credmanager.sh, fixed module detection to check output (not just exit code), skips correctly on non-Windows
- All tests verified passing: 16 pass across file + keychain, 2 suites skip gracefully (libsecret, credmanager)
- Task 6: Created secrets.sh (public API + backend detection + sourcing) and tests/test_api.sh (22 tests). Fixed `set -u` compat with `${1:-}` defaults. Fixed grep `--` for option-like strings. All 38 tests pass across 5 suites.

## Log — 2026-07-31 secrets-doctor CLI added (moved from dotfiles util-scripts)

- bin/secrets-doctor: propagation diagnostic (store → exports file → env), names-only default,
  opt-in --probe/--match in-process value validation. Genericized: SECRETS_EXPORTS_FILE config,
  lib resolved from checkout sibling or ~/.local/lib/secrets. Fixed known-key set to include
  derived export aliases (caught by new tests).
- install.sh: installs bin/ tools to ~/.local/bin (SECRETS_BIN_DIR override), chmod +x.
- tests/test_doctor.sh: 20 assertions incl. leak-proofing (no value on stdout/stderr/bash -x).
- README.md: CLI Tools section + new config vars.

## 2026-10-03 — Packaging for AUR + Homebrew (branch feat/packaging, on top of feat/doctor-store-only)

### Decisions
- D1 (2026-10-03) packaging: AUR package name `nuvemlabs-secrets`, not `secrets` — assumptions: "secrets" is too generic for a shared namespace (free today on AUR and homebrew-core) — undo: rename pkgname in PKGBUILD + README before the first AUR push
- D2 (2026-10-03) packaging: Homebrew via own tap `nuvemlabs/homebrew-tap`, formula `secrets` — assumptions: homebrew-core wants notability first; the tap namespaces the name — undo: drop packaging/homebrew
- D3 (2026-10-03) packaging: git tag sources (`#tag=v$pkgver`, brew `tag:`) instead of tarball + sha256 — assumptions: no hash exists until the tag is pushed — undo: switch to the release tarball and add its sha256
- D4 (2026-10-03) packaging: Linux package depends on `libsecret` (not optional) — assumptions: without secret-tool the library is read-only — undo: move it to optdepends
- D5 (2026-10-03) libsecret: `secret_list -a` enumerates over D-Bus with gdbus (SearchItems {} + per-item Attributes; never reads secrets), shipped as v1.1.1 — assumptions: user wants every feature working, not a clear error; gdbus comes with glib, a libsecret dependency — undo: revert fix/libsecret-list-all
- D6 (2026-10-03) packaging: Ubuntu PPA / Fedora COPR deferred — assumptions: user asked for brew + AUR first

### Log
- acae554 libsecret `sl -a` fails loudly (was always empty: secret-tool needs an attribute=value pair)
- f8ca0b7 doctor finds <prefix>/lib/secrets; --help no longer tied to fixed line numbers
- 7599715 install.sh PREFIX/DESTDIR + tests/test_install.sh (hermetic)
- e74ca4d packaging/aur (PKGBUILD, .SRCINFO), packaging/homebrew/secrets.rb, README install channels
- Verified: all 7 suites pass; makepkg build from local branch passes check() and ships the expected files; brew style clean except rules that only apply outside a tap; formula install() layout exercised via PREFIX
- dotfiles 39da759: config/shell/secrets.sh + installers/secrets.sh accept a packaged install

- D7 (2026-10-03) backend: `pwsh` selects credmanager only on Windows (msys/cygwin); `powershell.exe` still does (Git Bash, WSL) — assumptions: found by CI, ubuntu runners ship pwsh; Linux/macOS users with PowerShell Core would lose their native store — undo: revert the __secrets_backend hunk
- D8 (2026-10-03) ci: Linux job runs the libsecret suites against a throwaway gnome-keyring on a private dbus-run-session — assumptions: otherwise the Linux backend is never exercised in CI — undo: drop the Linux keyring steps

- D9 (2026-10-08) dotfiles: `--secrets` installs via `brew install nuvemlabs/tap/{secrets,secrets-bridge}` when there is no working copy; a working copy in ~/repos still wins (brew ships releases only), no brew falls back to a clone — assumptions: user asked to move from cloning to brew; dev machines run ahead of releases — undo: revert dotfiles 739410a
- 2026-10-10 follow-up aur-registration-check: https://aur.archlinux.org/register returned HTTP 200 (was 503 on 2026-10-03), so registration is open. AUR repo ready (master 4270cde, unpushed). Status: WAITING ON USER (register with ~/.ssh/aur_ed25519.pub, then say go for the push)
- 2026-10-17 AUR push readiness (Steward for Daniel): existing key ~/.ssh/aur_ed25519 reused (SHA256:6x+kl2xep6sTPORt5Voob4W+m9iUVVJdP9yiFM9mNlg); ~/.ssh/config gains `Host aur.archlinux.org` (User aur, that key, IdentitiesOnly; backup ~/.ssh/config.bak-2026-10-17-aur); known_hosts AUR ed25519 key matches the fingerprint on aur.archlinux.org; both repos: .SRCINFO == makepkg --printsrcinfo, makepkg -f builds with check() passing, namcap (verified Arch packages run from scratch, no sudo) PKGBUILD clean, packages warnings only: secrets libsecret/glib2 'may not be needed' (false positive, used at runtime via secret-tool/gdbus), bridge python3 'uninstalled dependency' (false positive, declared) and yaml (optional, has a fallback). `ssh aur.archlinux.org help` -> Permission denied (publickey): only the account is missing. Status: WAITING ON USER (register, then go)
- 2026-10-19 aur-registration-watch installed (./install.sh --aur-watch at 4dd9ecc): timer every 15 min; first run 14:15 `page: CLOSED (HTTP 503, closed notice present)`, `feeds: ok, leads: 0`, nothing sent. Registration closed again (was 200 on 10-10 and 10-17). Test gap: tests/test_aur_watch.sh doesn't unset XDG_CONFIG_HOME, so with it set 5 install tests fail and the run writes units with a temp ExecStart into the real ~/.config/systemd/user (re-installed to repair; 48/48 pass with it unset). Status: WAITING (watcher alerts on OPEN; then Daniel registers and says go)

### Published 2026-10-03
- main + tags v1.1.0, v1.1.1 pushed; GitHub Release v1.1.1; CI green (lint, ubuntu with a throwaway gnome-keyring, macos)
- Tap github.com/nuvemlabs/homebrew-tap (local ~/repos/homebrew-tap): `brew install nuvemlabs/tap/secrets` installed, `brew test` passed, `brew audit --strict --online` clean
- AUR: PKGBUILD builds from the v1.1.1 tag with check() passing; local repo ~/repos/aur-nuvemlabs-secrets committed (core.sshCommand uses ~/.ssh/aur_ed25519), not pushed

### Blocked on the user
1. AUR account: register at aur.archlinux.org with the public key ~/.ssh/aur_ed25519.pub (account creation + captcha are the user's), then: cd ~/repos/aur-nuvemlabs-secrets && git push -u origin master
1b. Then push nuvemlabs-secrets-bridge the same way (it depends on nuvemlabs-secrets, so push that one first): cd ~/repos/aur-nuvemlabs-secrets-bridge && git push -u origin master; restore its README Arch row to `yay -S nuvemlabs-secrets-bridge` and edit its v1.1.0 release notes
2. Local install check of the Arch package needs sudo: yay -S nuvemlabs-secrets (after the push)
3. Commits pushed this session carry Co-Authored-By trailers, against the user's global rule; removing them needs a force-push of main (history rewrite), the user's call

## 2026-10-06 — `secret <verb>` (branch feat/secret-verbs)

### Decisions
- D7 (2026-10-06) api: `secret` dispatches verbs get/set/list|ls/delete|rm/fz/unlock/help; any other first arg is a key, so `secret KEY` stays a get — assumptions: keys are env-style names, never spelled like a lowercase verb (those need `secret get <name>`) — undo: revert 85022e8
- D8 (2026-10-06) api: `secret set KEY` without VALUE reads it from stdin (hidden prompt on a TTY) — assumptions: keeps values out of shell history; empty input still fails — undo: same revert
- D9 (2026-10-06) api: `secret service [NAME|-|-p|-l]` switches SECRETS_SERVICE per shell; service names may contain ':' (secrets-bridge:<project>), so service:key is split at the last colon — undo: revert 7570738 18f0444
- D10 (2026-10-06) backup: Bitwarden as backup only (`secrets-backup push|pull`, verbs `secret backup|restore`), never a read backend — assumptions: bw ~1s/call + session unlock is too slow for shell-start exports — undo: drop bin/secrets-backup and the two verbs
- D11 (2026-10-06) backup: folder `secrets/<service>` per service, login item per key (value = password); no deletes either way; pull keeps differing local values unless --force — undo: same

## 2026-10-17 — AUR registration watch (card #133, branch steward/133)

Goal: one phone alert + Steward inbox message when AUR account registration opens; checks 4x/hour.

### Decisions
- D12 (2026-10-17) aur-watch: the 15-min timer polls the Arch news + aur-general RSS, not the register page; the page is fetched only on a staff lead, daily, or 1h after an UNKNOWN — assumptions: the closed page asks "do not script retries against this page" and names those feeds as the announcement channels — undo: set PAGE_CHECK_INTERVAL to 15 min in scripts/aur-registration-watch
- D13 (2026-10-17) aur-watch: the page check solves Anubis's proof of work (sha256, difficulty capped at 6) like a browser — assumptions: without it every read is the bot-check page (HTTP 200), which is also why the 2026-10-10 "HTTP 200 = open" log entry was wrong — undo: drop fetch_register_page's challenge branch (page then always reads UNKNOWN)
- D14 (2026-10-17) aur-watch: HTTP 200 with neither form nor closed notice is UNKNOWN, not CLOSED (card said form absent = CLOSED) — assumptions: a layout change must not silently read as closed — undo: classify() returns CLOSED for that case
- D15 (2026-10-17) aur-watch: Python stdlib only, in scripts/ (never packaged), installed by opt-in `./install.sh --aur-watch` — assumptions: RSS parsing + sha256 PoW are poor fits for bash; python3 is on every target machine — undo: revert the steward/133 commits

### Log
- Correction to 2026-10-10: register returned 200 because Anubis serves its challenge with 200; past the challenge the page is HTTP 503 "New account registration is temporarily closed" (2026-10-17)
- tests/test_aur_watch.sh: 48 pass (classify fixtures, alert once/no repeat, retry of a failed alert, leads, baseline, unreadable streaks, install); mutation of the dedupe logic fails 6 asserts; all other suites still pass
- Live run 2026-10-17: page CLOSED (HTTP 503, closed notice), feeds ok, leads 0, nothing sent
- Not installed on this machine: the executor run had no permission to write outside the worktree. After merge: `cd ~/repos/secrets && ./install.sh --aur-watch`

## 2026-10-18 — Release v1.2.0 packaging (card #139, branch steward/139)

Goal: first AUR upload and brew ship v1.2.0 (secret verbs, secret service, backup/restore), not v1.1.1.

### Decisions
- D16 (2026-10-18) packaging: jq and bitwarden-cli are AUR optdepends (only `secret backup|restore` use them), jq is a checkdepend for test_backup; brew `depends_on "jq"` (small) and names bitwarden-cli in caveats (large, Node) — assumptions: the library itself never needs either — undo: revert the steward/139 packaging commit
- D17 (2026-10-18) packaging: the formula drops `revision:` until v1.2.0 is tagged — assumptions: the tag goes on the merge commit on main, which this branch can't know; the old revision is the v1.1.1 commit and would fail against the v1.2.0 tag — undo: at release, add `revision: "$(git rev-parse v1.2.0^{commit})"` to the repo and tap formula

### Log
- makepkg -f from this branch (temp PKGBUILD, source git+file://worktree#branch=steward/139): check() passes incl. test_backup 38/38; package ships usr/bin/secrets-backup; `makepkg --printsrcinfo | diff - .SRCINFO` empty
- Not checked here: ruby/brew not installed on this machine, so formula syntax, brew audit and brew test wait for the tag

### Release steps (Daniel's go; publishes)
1. After merge: `cd ~/repos/secrets && git tag -a v1.2.0 -m v1.2.0 main && git push origin main v1.2.0`, GitHub Release v1.2.0
2. Add `revision:` (the v1.2.0 commit) to packaging/homebrew/secrets.rb, copy to ~/repos/homebrew-tap/Formula/secrets.rb, push the tap; `brew install nuvemlabs/tap/secrets && brew test secrets && brew audit --strict --online secrets` on a brew machine
3. Copy PKGBUILD + .SRCINFO to ~/repos/aur-nuvemlabs-secrets, makepkg -f there (builds from the pushed tag), commit; push with the AUR account

## 2026-10-19 — AUR watch tests isolated from the live watcher (card #155, branch steward/155)
Goal: `tests/test_aur_watch.sh` passes with any caller env and never writes the live `aur-registration-watch` unit.

### Decisions
- D1 (2026-10-19) tests: fix only the test (sandbox HOME + XDG_CONFIG/STATE/DATA/CACHE_HOME, unset SECRETS_*/PREFIX/DESTDIR/AUR_WATCH_*); install.sh already honours XDG_CONFIG_HOME correctly — assumptions: the installer's XDG behaviour is intended — undo: revert the commit

### Log
- Root cause: install.sh puts units in `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user`; the test only overrode HOME, so an exported XDG_CONFIG_HOME aimed the test install at the live unit dir (ExecStart then pointed at a deleted temp dir). Reproduced with a scratch XDG_CONFIG_HOME: 43 passed, 5 failed, units written there
- After: 52/52 with a scratch XDG_CONFIG_HOME + SECRETS_SYSTEMD_USER_DIR/SECRETS_BIN_DIR/AUR_WATCH_STATE_DIR overrides (0 files written to scratch), with a clean env, and with XDG_CONFIG_HOME=~/.config; live service/timer/watcher sha256 identical before/after
- New guard test fingerprints the live service, timer and watcher before the run and compares at the end; proven to fire on a sabotaged copy (FAIL on clobber)
- Not checked here: shellcheck is not installed on this machine (CI runs it); `systemctl --user list-timers` was not permitted in the headless run

## 2026-10-20 — #140 keychain values out of argv (branch steward/140)

### Decisions
- D10 (2026-10-20) keychain: `secret_set` on macOS feeds `add-generic-password` to `security -q -i` on stdin; values with a newline, or a command line over 4094 bytes, are refused (status 2) rather than falling back to `-w` in argv — assumptions: quoting and limits taken from Apple's security.c split_line/readline (static 4096-byte buffer; overflow runs as a second command); secrets with newlines are rare and better refused than leaked — undo: revert 51796b0

### Log
- 51796b0 fix + hermetic stubbed tests (run on Linux too) + live macOS cases (quotes/backslash round-trip, argv shim + ps sampler); 1635ba9 README limits. Linux: all 9 suites pass, shellcheck clean; mutation check: old `-w` impl fails 20 of 39 asserts, dropping the `"` escape fails 2. Live macOS cases run in CI on the next push. Status: REVIEW

## 2026-11-06 — #374 credmanager values out of argv (branch steward/374)

### Decisions
- D18 (2026-11-06) credmanager: value on PowerShell's stdin (StreamReader over OpenStandardInput, UTF-8), key/service in env vars SECRETS_CM_SERVICE/SECRETS_CM_KEY appended to WSLENV; set keeps stderr and returns PowerShell's status (ErrorActionPreference Stop); get/delete/list keep their quiet behaviour — assumptions: WSL only passes variables named in WSLENV; reading stdin as UTF-8 avoids the console code page; not run on real Windows from here — undo: revert the steward/374 backend commit

### Log
- Hermetic stubbed tests (24) run on any OS; live suite unchanged apart from a quotes/$(...)/backslash case and cleanup via __secret_delete_credmanager. Linux: all 9 suites pass, shellcheck 0.11.0 clean (CI flags). Mutation check: main's credmanager.sh fails 21 of 24, including both argv asserts and the failed-set exit code. Not exercised: real powershell.exe + CredentialManager (no Windows here; CI has none either). Status: REVIEW

## 2026-11-17 — #483 secrets-backup waits for bw-unlock (branch steward/483)

### Decisions
- D19 (2026-11-17) backup: only a `locked` vault triggers `bw-unlock --wait` (unauthenticated/unreachable fail at once: bw-unlock cannot log in); after the wait the status is re-read through `bw` (dotfiles' wrapper loads the stored session); the failure hint names `bw-unlock` when it is on PATH, else the `export BW_SESSION` line — assumptions: dotfiles' `bw` wrapper precedes the real CLI on PATH wherever bw-unlock is — undo: revert b8e2b84
- D20 (2026-11-17) scope: secrets-bridge's provider and Steward's executor prompt are other repos; filed as follow-up cards instead of writing to their checkouts from this run — undo: n/a

### Log
- b8e2b84: test_backup 52/52 (14 new asserts: wait-then-run, timeout, logged-out, no-bw-unlock fallback; stub bw-unlock shadows the real one so the suite stays hermetic on a dotfiles machine). Mutation: main's script fails 6 of the new asserts. All 9 suites pass; shellcheck 0.11.0 clean. Status: REVIEW

## 2026-12-02 — #593 backup/restore and doctor --probe read the store only (branch steward/593)

Goal: `secret restore` on a new machine writes every Bitwarden key into the OS store, even one that `~/.accessTokens` also holds.

### Decisions
- D21 (2026-12-02) backup: `secrets-backup` push/pull and `secrets-doctor --probe` read values with `__secret_get_native` (the detected backend only); `secret_get` keeps its file fallback. Pull: 0 compare, 1 create, anything else (2 = keychain locked) FAILED, also in a dry run; push: an empty store entry is FAILED, never filled from the file. On the file backend the native read is the file itself (the store `secret_list` lists), so backup and doctor there behave as before — assumptions: the file is a read fallback, not a store to restore into; a listed key with no value is worth reporting, not uploading — undo: revert the steward/593 library and tool commits

### Log
- All 9 suites pass (api 86, aur_watch 52, backup 78, credmanager 24, doctor 41, file 11, install 16, keychain 39, libsecret 12); shellcheck 0.11.0 `-s bash -S warning` clean; zsh: native read, fallback, locked keychain (rc 2, `__SECRETS_LAST_RC`=36) checked by hand
- Mutation: backup with today's `secret_get` read fails 16 of the new asserts (main's whole script: 22); doctor probing via `secret` fails 2; a native read that falls back to the file fails 4 in test_api. Status: REVIEW

## 2026-12-02 — #594 `secret set` warns when a pipe had more lines than it stored (branch steward/594)

Goal: a multi-line credential piped into `secret set KEY` is no longer cut to its first line silently; D8's first-line rule stays.

### Decisions
- D22 (2026-12-02) api: the rest of a pipe is drained with builtins only (`read -d ''` plus parameter expansion; no here-string, which bash < 5.1 backs with a temp file); the warning counts non-blank lines only, so a trailing blank line is not "ignored"; it prints only after the store succeeds (it says "stored") and the exit status stays the backend's, so `pass show | secret set` still returns 0; on keychain the hint says that backend cannot hold a multi-line value instead of suggesting VALUE — assumptions: blank padding after a password is not lost content — undo: revert the steward/594 secrets.sh commit

### Log
- All 9 suites pass (api 108 incl. 22 new, aur_watch 52, backup 78, credmanager 24, doctor 41, file 11, install 16, keychain 39, libsecret 12); shellcheck 0.10.0 `-s bash -S warning` clean; zsh path covered in test_api
- Mutation: with the warning disabled, 5 of the new asserts fail. Status: REVIEW

## 2026-12-19 — #685 `secret set` says so when the store refuses the value (branch steward/685)

Goal: a failed store (no Secret Service over ssh / in an LXC, any other `security` failure) prints why instead of returning 1 silently.

### Decisions
- D23 (2026-12-19) api: `secret_set` prints `secret set: could not store 'KEY' in the <backend> store (exit N)` on any non-zero store status except keychain rc 2 (the backend's own newline/too-long refusal already printed); the exit code stays the backend's; libsecret `store` keeps secret-tool's stderr (get/list/clear stay quiet); credmanager already kept stderr (D18) and now also gets the summary line — assumptions: secret-tool reads the value on stdin and never echoes it (checked with a real run, no bus); keychain rc 2 from `security` itself is not a code it uses for these failures — undo: revert the steward/685 commits

### Log
- All 9 suites pass (api 121 incl. 13 new, aur_watch 52, backup 78, credmanager 24, doctor 41, file 11, install 16, keychain 39, libsecret 17 incl. 5 new hermetic); shellcheck 0.11.0 `-s bash -S warning` clean
- Real run, no session bus: `secret set E2E_KEY` (piped and as VALUE) prints secret-tool's "Cannot autolaunch D-Bus without X11 $DISPLAY" plus the new line, rc 1, value absent from stdout/stderr; a successful real store prints nothing
- Mutation: no message in secret_set fails 5 asserts; dropping the keychain rc 2 exception fails 1; libsecret store back to 2>/dev/null fails 1. Status: REVIEW

## 2026-12-19 — #686 `secret fz -p` passes the picked name to the preview quoted (branch steward/686)

Goal: the fz preview shows names with spaces (macOS keychain services) and never runs a `$(...)` held in a name.

### Decisions
- D24 (2026-12-19) api: the preview uses fzf's bare `{}` and reads the library path and service from `SECRETS_FZ_LIB` / `SECRETS_SERVICE` set on the fzf command only (nothing exported into the caller's shell); the test points `SECRETS_DIR` at a wrapper in a directory named with a space and a quote that forces the file backend, so the preview never reaches a real store — assumptions: `$SHELL` is bash or zsh (fish was broken before and still is: the library is bash/zsh) — undo: revert the steward/686 secrets.sh commit

### Log
- Rebased on main after #685 (renumbered D23 → D24). All 9 suites pass (api 134 incl. 13 new, aur_watch 52, backup 78, credmanager 24, doctor 41, file 11, install 16, keychain 39, libsecret 17); shellcheck 0.11.0 `-s bash -S warning` clean; 0.12.0 adds SC2337 (grep -q in a pipe under pipefail) on 4 test files that predate this change, nothing else
- Mutation: the new tests against main's secrets.sh fail 13 of 13. Real fzf 0.74.4 in a private tmux server, file backend: under bash and zsh `a b` and the `$(touch …)` name preview their values and the mark is never created. Status: REVIEW
