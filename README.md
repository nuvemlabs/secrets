# secrets

Cross-platform OS-native secret storage for bash and zsh.

![macOS](https://img.shields.io/badge/macOS-Keychain-000000?style=flat-square&logo=apple)
![Linux](https://img.shields.io/badge/Linux-libsecret-FCC624?style=flat-square&logo=linux&logoColor=black)
![Windows](https://img.shields.io/badge/Windows-Credential%20Manager-0078D4?style=flat-square&logo=windows)
![License](https://img.shields.io/badge/license-MIT-green?style=flat-square)
![Dependencies](https://img.shields.io/badge/dependencies-bash-blue?style=flat-square)

## Features

- **OS-native storage** - secrets stay in macOS Keychain, GNOME Keyring, or Windows Credential Manager
- **Auto-detection** - picks the best available backend at source time
- **Service namespacing** - isolate secrets per application via `SECRETS_SERVICE`
- **File fallback** - reads `~/.accessTokens` when no native store is available
- **Interactive selection** - `fzf`-powered picker with optional preview and clipboard copy
- **Cross-service search** - query all services with `-a` flag
- **Zero dependencies** - pure shell, nothing beyond the OS-native tools (Linux: `secret-tool`, from `libsecret` or `libsecret-tools`)

## Install

| Channel | Command | Library path to source |
|---------|---------|------------------------|
| Homebrew (macOS, Linux) | `brew install nuvemlabs/tap/secrets` | `$(brew --prefix)/lib/secrets/secrets.sh` |
| Arch (PKGBUILD) | `git clone https://github.com/nuvemlabs/secrets.git && cd secrets/packaging/aur && makepkg -si` | `/usr/lib/secrets/secrets.sh` |
| From source (any) | `git clone https://github.com/nuvemlabs/secrets.git && cd secrets && bash install.sh` | `~/.local/lib/secrets/secrets.sh` |

The Arch package is not on the AUR yet (new AUR accounts are paused); the
PKGBUILD above is the one that will be published as `nuvemlabs-secrets`.

Then load the library from your shell rc (`~/.bashrc` or `~/.zshrc`), using the path for your channel:

```bash
source "$HOME/.local/lib/secrets/secrets.sh"
```

`install.sh` installs per user by default. Packagers stage a system-wide layout with
`PREFIX=/usr DESTDIR="$pkgdir" bash install.sh` (library in `$PREFIX/lib/secrets`, CLI in `$PREFIX/bin`).

## Quick Start

```bash
secret set MY_API_KEY     # prompts for the value, input hidden, nothing in history
secret get MY_API_KEY     # prints it (short form: secret MY_API_KEY)
secret list               # lists all keys in current service
secret delete MY_API_KEY
```

## API Reference

Every command is a verb of `secret`; each verb is also a `secret_<verb>` function
(`secret_set`, `secret_list`, ...), and `secret KEY` is short for `secret get KEY`.
A key spelled like a verb (`list`, `rm`, ...) must be read with `secret get <name>`.

| Command | Description |
|---------|-------------|
| `secret get KEY` | Get a secret value (also `secret KEY`) |
| `secret get -a KEY` | Get a secret from any service (cross-service search) |
| `secret set KEY` | Store a secret, value read from stdin: a hidden prompt on a terminal, the first line of a pipe otherwise (a warning on stderr says how many more lines it ignored). Keeps it out of shell history. When the store refuses the value (e.g. no keyring session over ssh) it says why on stderr and exits non-zero |
| `secret set KEY VALUE` | Store a secret given on the command line |
| `secret delete KEY` | Remove a secret (alias `rm`) |
| `secret list` | List keys in the current service (alias `ls`) |
| `secret list -a` | List all keys across all services as `service:key` (libsecret: via the Secret Service D-Bus API, needs `gdbus`) |
| `secret fz` | Interactive fzf selection |
| `secret fz -a` | Interactive selection across all services |
| `secret fz -p` | Interactive selection with value preview |
| `secret fz -c` | Select and copy value to clipboard (`pbcopy`, `wl-copy` on Wayland, `xclip`, `clip.exe`) |
| `secret unlock` | Unlock a locked macOS login keychain from the terminal (keychain backend only; `security` prompts on the TTY). `secret` points here when it exits 2 with "keychain is locked" |
| `secret service` | Print the current service (`$SECRETS_SERVICE`) |
| `secret service NAME` | Switch this shell to service NAME; new shells keep their default |
| `secret service -` | Swap back to the previous service, like `cd -` |
| `secret service -p` | Pick a service with fzf from those that hold secrets (`-l` lists them) |
| `secret backup [-a] [-n]` | Copy secrets to Bitwarden, one folder per service (see Backup) |
| `secret restore [-a] [-n] [--force]` | Copy secrets back from Bitwarden |
| `secret help` | List the commands |

**Aliases:** `sl` for `secret_list`, `sfz` for `secret_fz`

All commands accept `-h` / `--help` for usage details.

## Backup (Bitwarden)

The OS store lives on one machine. `secret backup` copies it to Bitwarden and
`secret restore` brings it back (`bin/secrets-backup push|pull` underneath):

```bash
bw-unlock                              # once per login (dotfiles), any terminal
secret backup -n                       # dry run for the current service
secret backup -a                       # every service
secret restore -a                      # on a new machine
```

With dotfiles' `bw-unlock` on PATH, a locked vault makes backup and restore
wait (`bw-unlock --wait`, up to `BW_UNLOCK_WAIT` seconds) until you run
`bw-unlock` in any terminal; they never ask for the master password
themselves. Without it (e.g. macOS without dotfiles), unlock per shell with
`export BW_SESSION=$(bw unlock --raw)`.

Each service is a folder under `secrets/` (`SECRETS_BW_FOLDER`), each key a
login item with the value as its password. Bitwarden is a backup, not a
backend: `bw` is too slow and needs an unlocked session. Nothing is ever
deleted on either side; restore keeps a local value that differs unless
`--force`. Values travel over pipes only, never argv or the terminal.
Both directions compare against the OS store only, never the
`~/.accessTokens` fallback: a key that only that file holds is restored into
the store, and an empty store entry is never backed up with the file's value.

## CLI Tools

Installed next to the library: `~/.local/bin` from source, `/usr/bin` or the Homebrew prefix from a package.

| Tool | Description |
|------|-------------|
| `secrets-doctor [KEY\|PREFIX ...]` | Diagnose secret propagation (store → exports file → shell env) without printing values. `--probe` flags empty/malformed stored values in-process (the store's own value, not the `~/.accessTokens` fallback); `--match REGEX` adds a shape check. Exit 0 = chain intact, 1 = broken. See `secrets-doctor --help`. |

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `SECRETS_SERVICE` | `secrets` | Namespace for stored secrets (acts as service/application identifier) |
| `SECRETS_FILE_PATH` | `~/.accessTokens` | Override the file fallback path |
| `SECRETS_POWERSHELL` | `powershell.exe` | Override the PowerShell binary (Windows only) |
| `PREFIX` | (unset) | `install.sh`: install to `$PREFIX/lib/secrets` and `$PREFIX/bin` instead of `~/.local` |
| `DESTDIR` | (unset) | `install.sh`: staging root prepended to every path (package builds) |
| `SECRETS_INSTALL_DIR` | `~/.local/lib/secrets` | Override install location (used by `install.sh`) |
| `SECRETS_BIN_DIR` | `~/.local/bin` | Override CLI tools install location (used by `install.sh`) |
| `SECRETS_EXPORTS_FILE` | (unset) | Shell file with `export KEY="$(secret KEY)"` lines, read by `secrets-doctor` |
| `SECRETS_KEYCHAIN` | `~/Library/Keychains/login.keychain-db` | Keychain file checked/unlocked by `secret_unlock` (macOS only) |
| `SECRETS_AUTO_UNLOCK` | `0` | Set to `1` to prompt once on the TTY at source time when the keychain is locked (macOS only). Never prompts without a TTY |

## Platform Details

| Platform | Backend | Underlying Tool | Storage Location |
|----------|---------|-----------------|------------------|
| macOS | `keychain` | `security` CLI | Login Keychain (`~/Library/Keychains/`) |
| Linux (GNOME/KDE) | `libsecret` | `secret-tool` | GNOME Keyring / KDE Wallet |
| Windows (Git Bash/WSL) | `credmanager` | PowerShell `CredentialManager` module | Windows Credential Manager |
| Any (fallback) | `file` | bash builtins | `~/.accessTokens` (read-only) |

Values never appear in process arguments, where `ps` could see them. On Windows the credmanager
backend pipes the value to PowerShell on stdin and passes key and service names in environment
variables, so a quote in any of them can't break out of the script. On macOS the keychain backend
sends the command to `security -i` on stdin, so it can't store a value that contains a newline,
or one whose command line goes over about 4 KB (4094 bytes). It refuses either with an error
rather than store a mangled value.

## How It Works

```
source secrets.sh
       │
       ├── Detect OS & available tools
       │   ├── macOS + security     → keychain backend
       │   ├── powershell.exe/pwsh  → credmanager backend
       │   ├── secret-tool          → libsecret backend
       │   └── (none)               → file backend (read-only)
       │
       ├── Source selected backend
       └── Source file backend (always, for fallback reads)
```

Backend detection runs once at source time. The `secret` command queries the native backend first and falls back to the file backend if no value is found.

The file backend (`~/.accessTokens`) is always loaded alongside the native backend. This lets you keep legacy tokens in a flat file while storing new secrets in the OS-native store.

## Development

```bash
for t in tests/test_*.sh; do bash "$t" || echo "FAILED: $t"; done
```

The keychain, libsecret and credmanager suites use a throwaway service namespace in the real
store and skip on platforms without it (the keychain suite's stubbed `security` tests run everywhere); the file, doctor, install and AUR watch suites are hermetic.
Packaging sources live in `packaging/` (AUR `PKGBUILD` + `.SRCINFO`, Homebrew formula).

## AUR registration watch

`scripts/aur-registration-watch` sends one phone alert (ntfy) and one Steward inbox message
when new AUR accounts can be registered again, so the `nuvemlabs-secrets` packages can be published.
It is a maintainer tool and is never part of the packages.

What it checks, four times an hour (systemd user timer, `OnCalendar=*:0/15`):

1. The Arch news feed and the aur-general list feed. The closed register page asks visitors not to
   script retries and points to these two feeds. A new item about AUR registration from Arch staff
   (any news post, or an aur-general post from an `@archlinux.org` address) is a *lead*.
2. The register page itself, but only on a lead, once a day as a safety net, or an hour after an
   unreadable result. It sits behind Anubis, so the script pays the same proof of work a browser
   does. Then hard rules decide:
   - **OPEN**: HTTP 200, the new-account form (username, email, captcha, captcha salt), no closed notice.
   - **CLOSED**: the "registration is temporarily closed" notice (HTTP 200 or 503).
   - **UNKNOWN**: anything else. It is never reported as open; three in a row send one alert.

The open alert goes out once and is not repeated while registration stays open. State lives in
`~/.local/state/aur-watch/state.json`.

```bash
./install.sh --aur-watch                                  # install it and enable the timer
aur-registration-watch                                    # one run by hand (what the timer does)
aur-registration-watch --check-page                       # one run that also checks the page now
systemctl --user list-timers aur-registration-watch.timer # next run
journalctl --user -u aur-registration-watch               # past runs
systemctl --user disable --now aur-registration-watch.timer   # stop it
```

## License

MIT
