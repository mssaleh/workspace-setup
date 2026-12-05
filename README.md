# workspace-setup

Provision a terminal-first workspace and configure its coding agents on **Ubuntu 26.04 LTS** and **macOS 27**. These are
the only supported operating systems. Setup rejects other releases before provisioning or synchronizing agents. One
repository owns packages, toolchains, regular configuration files, SSH, terminals, containers, shared skills, MCP
servers, and Claude Code plugins.

The setup payload is disposable. `curl | bash` downloads it into a temporary directory, provisions and verifies the
host, synchronizes agents, then deletes the payload. Installed files do not depend on the checkout. Providers retain
their native state, including the skills CLI's lock file. Setup selects executables from the installed packages and
keeps no separate package inventory.

## Quick start

```bash
# One-shot:
curl -fsSL https://raw.githubusercontent.com/mssaleh/workspace-setup/main/setup.sh | bash

# On a Linux host that has wget but not curl:
wget -qO- https://raw.githubusercontent.com/mssaleh/workspace-setup/main/setup.sh | bash

# Or clone and run:
git clone https://github.com/mssaleh/workspace-setup.git
cd workspace-setup
bash setup.sh

# Provision the host without synchronizing agents:
bash setup.sh host

# List what a run would install, upgrade, remove, or register, without changing the host:
bash setup.sh plan

# Configure agents on an existing host, without provisioning or sudo:
bash setup.sh agents --dry-run
bash setup.sh agents
bash setup.sh agents --update

# Make this repository's configuration replace what the machine has, keeping backups:
curl -fsSL https://raw.githubusercontent.com/mssaleh/workspace-setup/main/setup.sh | CONFIG_ADOPT=all bash
```

The default run completes host verification before synchronizing agents. An agent failure makes the complete run fail.
Agent-only runs require the CLIs and Node.js to be installed already. They can find the provisioned tools before a new
login shell loads their paths. `--dry-run`, `--update`, and pruning flags apply to the `agents` command; host reruns
refresh the declared software inventory.

`bash setup.sh plan` reports each stage's pending decisions with the same helpers the stages use: vendor archives to
add, apt's simulation of the package batch (installs, upgrades, and removals such as the tmux migration), Homebrew's dry
runs of the formula and cask commands, upstream releases to install or upgrade, baseline source builds with their
temporary build packages, uv and npm tools, agent CLI updaters, group and Flathub changes, and the alternate
installations postflight would retire. It ends with the agents dry run. It uses the cached apt and Homebrew metadata,
which a real run refreshes first, so a run can find newer versions. It installs, removes, and writes no configuration;
it runs the installed tools' version and listing commands, which can update those tools' own logs and caches.
Configuration file changes are not listed.

```bash
curl -fsSL https://raw.githubusercontent.com/mssaleh/workspace-setup/main/setup.sh | bash -s -- agents --dry-run
```

Either tool works on Linux, including for the payload the script fetches for itself. macOS uses curl, which it ships; it
has no wget until Homebrew installs one. Point `REPO_ARCHIVE_URL` at a `file://` archive to run without either.

Re-running is safe: every stage inspects the provider's real artifacts and only applies missing deltas. If you run from
a clone, the clone is not needed afterward and can be deleted.

Set `SKIP_CONTAINER=1` to leave out Apple Container.

On macOS, host role and invocation context are separate. The default `HOST_PROFILE` is `workstation`, including when
that workstation is provisioned over SSH. An SSH or noninteractive run still installs the requested workstation
applications, but it never opens Terminal.app or another GUI. Use `HOST_PROFILE=headless` for a host that should not
receive graphical applications. On Linux it skips the font and kitty stages, Flatpak, VS Code, LibreOffice, Claude
Desktop, the Codex app, the GNOME extension manager and SSH key generation, and installs apt packages without their
recommendations. Google's Chrome package supplies the libraries and sandboxed browser used by headless browser tools.
Set `SKIP_CHROME=1` to skip that package.

## What it does

| Stage | What |
|---|---|
| **context** | On macOS, separately classifies the host as `workstation`/`headless` and the current run as `local`/`ssh`/`noninteractive`. Host role controls installation; session kind controls whether GUI activation is permitted. Neither the login shell nor the default terminal is changed. On Linux only the host role applies: `HOST_PROFILE=headless` drops the desktop stages, GUI applications and SSH key generation. |
| **bootstrap** | On macOS, verifies that the selected Xcode Command Line Tools actually provide `xcrun clang` before touching Homebrew, then discovers Homebrew at its real prefix or installs it. It never launches the asynchronous CLT installer dialog. On Linux, ensures curl + git. |
| **packages** | Installs the cross-platform CLI toolbox: `eza`, `fd`, `bat`, `ripgrep` (`rg`), `fzf`, `zoxide`, `yazi`, `bun`, `rtk`, `git`, `git-delta` (`delta`), `lazygit`, `gh`, `zmx`, `rsync`, `rclone`, `nmap` (Ubuntu only), `jq`, `yq`, `pandoc`, `7zz` (`7z`), `cmake`, `ninja`, `node`, `uv`, `ruff`, `helm`, `kubectl`, `terraform`, `cosign`, `ffmpeg`, `poppler` (`poppler-utils`), `nano`, `himalaya`, `ncdu`, `shellcheck`, `pre-commit`, … On macOS, `ruff` and `pre-commit` are uv tools, and `nmap` is not installed because Homebrew's formulae depend on a Python other than 3.14. It installs `xterm-kitty` terminfo as a non-GUI SSH capability on every host. Where a Linux release's apt has no `git-delta`, `eza` or `lazygit`, their upstream releases install into `~/.local/bin`. On Linux it registers its vendor archives before installing the toolbox (see below; Docker's comes with the docker stage) and generates the `en_US.UTF-8` locale that SSH clients forward, then installs the toolbox, the **Claude Desktop** app (skip with `SKIP_CLAUDE_DESKTOP=1`), the **Codex app** (skip with `SKIP_CODEX_APP=1`) and **Google Chrome** (skip with `SKIP_CHROME=1`). |
| **docker** | Linux only: installs the official **Docker Engine** + **Docker Compose v2** from download.docker.com. Once Docker's archive is trusted and indexed, Docker's documented pre-clean of the distribution's `docker.io`, `containerd` and `runc` names every package apt would take with them before it runs, since those runtimes carry reverse dependencies of their own. It adds the user to the `docker` group, which is root-equivalent. A complete, responsive official installation is a no-op on rerun. |
| **groups** | Linux only: adds the user to the device groups the host defines among `dialout`, `kvm`, `render`, `video` and `audio`, for serial devices, virtualization, GPUs and sound from SSH sessions and user services. A group the host lacks is skipped; a grant that fails stops setup, and postflight reports membership that is missing later. New membership applies at the next login. |
| **toolchains** | Updates Rust stable through native rustup while preserving the selected default and other toolchains. Astral's installer owns uv. Coding and cloud CLIs use vendor-maintained Brew taps or practical vendor installers; Linux cloud CLIs also use official apt repositories. npm tracks the registry's stable release alongside Cloudflare CLI and Linux Bun. `markitdown[all]` and macOS Ruff use uv tools. |
| **flatpak** | Linux only, unless `SKIP_FLATPAK=1`: adds the system Flathub remote and, on a desktop unless `SKIP_FLATPAK_DESKTOP=1`, the GNOME Software Flatpak plugin. A remote that cannot be added stops setup, and postflight reports one that is missing later; a disabled one is reported and left disabled. |
| **configuration** | Converges ordinary files under `$HOME`; repairs old links into temporary checkouts, atomically upgrades exact known historical versions, semantically merges supported JSON/TOML/Git/ssh formats and repairs a shell startup file that has lost the host-local environment loader, preserves ambiguous user-owned content, installs the coding-agent guardrails, lets Codex's sandbox write buildx state when Docker is installed, removes the bundled-skill copies earlier runs placed in agent homes when they are unedited, and provisions the host-local environment directory `~/.config/shell/env.d/` that the supported shells source. |
| **completions** | macOS only: runs `brew completions link` when Homebrew reports that external-command completions are not linked, then generates and syntax-checks Bash/Zsh completions from the installed Codex, rustup/cargo, opencode, Container, and Container Compose binaries. Existing files without this setup's ownership marker are preserved. Linux retains its existing himalaya loader only. |
| **containers** | macOS only: installs or updates Apple's signed Container package while stopped, ensures Rosetta, and writes only the stable build/registry defaults. The Container system remains stopped for on-demand laptop use unless `CONTAINER_START=1`; it is never stopped automatically. `container-compose` is supplied separately by Homebrew. |
| **ssh** | Generates an ed25519 keypair if none exists, locks down `~/.ssh` permissions (700 dir, 600 files), and wires up the host-local SSH agent (macOS: Keychain; Linux: systemd user unit) without replacing an agent-forwarding socket supplied by `sshd`. Does **not** push to GitHub — run `gh auth login` manually. |
| **remote readiness** | macOS only, read-only: reports effective Remote Login state and ACL, authorized-key count/mode, FileVault, firewall/stealth mode, and remote-relevant power settings; it calls out Full Disk Access as a separate manual TCC decision. It changes none of them. |
| **applications + terminals** | A macOS workstation gets missing VS Code, Maccy, LibreOffice, and Google Chrome applications from vendor downloads and preserves existing bundles for app-managed updates. Setup updates Kitty through its installed provider on both platforms. VS Code's bundled `code` and `code-tunnel` receive user-local links when free. ChatGPT and Claude Desktop are explicit opt-ins. The macOS Nerd Font uses a Homebrew cask. Linux workstation runs keep the Nerd Font current with its upstream stable release. Terminal selection stays with the user. |
| **browser** | Ubuntu headless setup selects packaged Chrome for agent-browser and reports its headless launch result. In other profiles, or when `SKIP_CHROME=1`, agent-browser uses an available Chrome or downloads Chrome for Testing. A failed fallback download is reported. |
| **terminal profile** | macOS imports the scalar-only "Workspace" profile (a name Terminal.app does not ship; macOS 27 bundles its own "Clear Dark") only with `CONFIGURE_APPLE_TERMINAL=1` in a local interactive session, and selects it only with the additional `SET_APPLE_TERMINAL_DEFAULT=1`. Linux converges only previously untouched Ptyxis behavior keys. User choices are preserved. |
| **updates** | Normal reruns update declared CLI providers within the selected runtime lines and refresh the managed Linux desktop packages from their configured apt repositories. On macOS, desktop bundles use vendor updates, Apple Container updates while stopped, and Homebrew cleanup stays manual. Linux `UPDATE_SYSTEM=1` runs the separate full system update path. |
| **postflight** | On Linux, also checks Visual Studio Code, the Flathub remote and device-group membership, and reports whether Git and LibreOffice came from their PPAs. macOS additionally verifies Node 26 and Python 3.14 in actual Bash/Zsh login shells, generated completion registration/security, Kitty's platform layer, Terminal's effective domain when requested, launchd/forwarded SSH-agent state, and Container's requested running/stopped state. |
| **agents** | After host verification, links one user-level instruction file into every agent, installs missing declared skill collections, reconciles user-scope MCP servers using native agent commands, installs Claude plugins, and verifies the resulting configuration. A converged agent run makes no configuration changes; source refresh and pruning are explicit options. |

Desktop features and headless access are independent. Linux desktop integration does not select a default terminal.
Interactive and non-interactive SSH shells start without `DISPLAY`, `WAYLAND_DISPLAY`, a window manager, or a desktop
bus. When `sshd` supplies `SSH_AUTH_SOCK`, shell startup and setup stages preserve it; host-local agent work uses an
explicitly scoped socket instead.

### macOS blast-radius contract

`setup.sh` detects the OS before sourcing `lib/macos.sh` or any macOS stage module (including `stage_completions.sh` and
`stage_container.sh`). Linux therefore executes the shared stages without loading the Darwin ones; macOS stage entry
points also carry `OS_KIND=macos` guards for direct-call defense in depth, and the shared Linux-only checks carry the
matching `OS_KIND=linux` guard.

| Area | Default behavior | Additional authority required |
|---|---|---|
| Xcode tools | Readiness probe only; a missing/incomplete installation stops setup before Homebrew | Complete `xcode-select --install` locally, then rerun |
| Homebrew | Refreshes metadata, installs or updates declared CLI packages and fonts, and links completions; dependencies follow native Homebrew resolution | Unrelated packages and cleanup remain manual |
| GUI applications | Missing bundles are installed from vendor downloads for `HOST_PROFILE=workstation`, including over SSH; existing apps are preserved and no app is launched | `INSTALL_CHATGPT_APP=1` or `INSTALL_CLAUDE_DESKTOP=1` requests an optional desktop app |
| Terminal integration | Installs Kitty but selects no system default terminal and never changes the login shell. An import that does not land is reported by postflight, never by ending a run that has already converged the host | `CONFIGURE_APPLE_TERMINAL=1` permits a local profile import; `SET_APPLE_TERMINAL_DEFAULT=1` permits changing Terminal.app's own default |
| Apple Container | Apple's signed package updates the CLI while stopped; Rosetta is installed when needed. Fresh configs preserve Apple resource defaults, existing resource keys are retained, and services remain stopped | `CONTAINER_START=1` starts services; stop workloads before rerunning setup to apply a deferred Container update |
| Remote/security/power | Reports Remote Login, ACL, keys, FileVault, firewall, and power policy; identifies Full Disk Access as a separate manual decision | Changes remain manual in System Settings or an explicitly reviewed administrator workflow |
| Existing user files | Unknown files and unrelated symlinks are preserved and reported; generated completions replace only marked files | `CONFIG_ADOPT=all` or a list of files makes the shipped configuration win, backup first |

Homebrew stores completions beneath its prefix and does not link completions from external commands automatically; the
completion stage automates the documented [`brew completions link`](https://docs.brew.sh/Shell-Completion) step and
verifies the reported state afterwards. Homebrew taps can execute code with the invoking user's privileges. The manifest
uses fully qualified vendor packages and [package-scoped trust](https://docs.brew.sh/Tap-Trust).

Homebrew supplies the baseline toolbox and runtimes. It uses vendor taps for Bun, RTK, OpenAI CLI, Anthropic CLI,
OpenCode, Zmx, and Apex, and Microsoft's documented cask for Azure CLI. The manifest uses standalone installers for
Rustup, uv, AWS, Google Cloud, the native coding agents, and Apple Container. Node stays on 26.x and Python on 3.14.x.

On macOS, Kitty is updated through its installed provider. Other desktop applications are installed from vendor
downloads when missing and continue to use their own updaters. Application settings and credentials remain at their
native paths. Setup verifies the selected CLI providers before retiring independently installed alternatives.
System-wide vendor installers can require local administrator authentication.

For manual Homebrew maintenance, inspect `brew doctor`, `brew outdated`, `brew missing`, `brew leaves`, and
`brew autoremove --dry-run`. Review the named packages before removing anything; setup does not perform blanket cleanup.

## Ownership and convergence model

Setup uses apt and Homebrew packages that supply the intended upstream tool. It uses the existing user-level package
managers or vendor installers when a platform package is unavailable.

| Capability | Owner |
|---|---|
| macOS baseline CLI toolbox, runtimes, Container Compose, agent-browser, Azure CLI, and fonts | Homebrew |
| macOS Bun, RTK, OpenAI CLI, Anthropic CLI, OpenCode, Zmx, and Apex | Vendor-maintained Homebrew taps |
| Linux base toolbox | apt; official vendor repositories where the distribution build is too far behind to use; `ppa:libreoffice/ppa` when LibreOffice is absent and `ppa:git-core/ppa` on Ubuntu |
| Rust manager and toolchains | upstream rustup |
| uv, AWS CLI, GoDaddy, Claude Code, Codex, Copilot, Antigravity, and Kitty | each project's upstream installer |
| macOS Google Cloud, Apple Container, and desktop applications, including Google Chrome | vendor SDK, signed package, or application download |
| macOS Ruff and cross-platform MarkItDown | uv tools |
| npm, Cloudflare CLI, Ubuntu Bun, and Ubuntu agent-browser | npm registry packages |
| Linux Google Chrome | Google's package, which registers Google's apt repository |
| Ubuntu Yazi and RTK | apt installs Yazi from its stable repository and RTK from the published Debian package or a same-release baseline build |
| Linux OpenCode and API CLIs | each project's upstream installer or release |
| Configuration | ordinary files at their native paths |
| Shared skills and their lock file | `npx skills`, from the skills manifests |
| MCP configuration | native agent commands, from the MCP manifests |
| Claude plugins and marketplaces | `claude plugin`, from the plugin manifests |
| User-level agent instructions | links to one shared file, by default `~/.agents/AGENTS.md`; agent synchronization starts it from `dotfiles/agents/instructions.md` when no agent has instructions |

Vendor apt entries use deb822 `.sources` files. Matching legacy `.list` entries, including the lines the Kubernetes and
Google Cloud install instructions write, migrate with inactive `.list.bak` backups; existing backups are retained.
Unrecognized legacy entries are preserved and stop setup for reconciliation. Docker, NodeSource and Azure CLI sources
are written as `.sources` files without that migration. Sources belonging to other applications are left alone.

Existing application providers are checked locally before apt installation. LibreOffice and VS Code accept their
declared Snap and Flatpak equivalents; GNOME Extension Manager accepts its Flathub package. Store availability alone
never suppresses installation. Existing apt/store duplicates are reported and preserved. The identities live in
`APT_APPLICATION_EQUIVALENTS` in `lib/manifest.sh`.

The remaining apt inventory provides host commands, system services, libraries, and package dependencies. A confined
copy does not satisfy dpkg dependencies or the declared host paths, versions, and repository contracts, so store
availability does not replace those providers. Snap confinement can change filesystem and service access
([Canonical's confinement reference](https://documentation.ubuntu.com/security/security-features/privilege-restriction/snap-confinement/)).
Docker's Snap owns a separate daemon and
[data directory](https://github.com/canonical/docker-snap#changing-the-data-root-directory). Setup reports that conflict
before apt Docker provisioning and leaves the Snap and its data alone; `SKIP_DOCKER=1` leaves that runtime under manual
management.

### What happens to files you have edited

Your own content is never overwritten. A file is replaced only when it is missing, byte-identical to a version this
project has shipped, or still the distribution's untouched `/etc/skel` copy. Anything else is preserved, reported, and
fails postflight rather than being lost. Supported JSON/TOML/Git/ssh formats get the required keys merged in and keep
everything else.

`~/.ssh/config` is a file this setup asks you to edit, so an edited one merges rather than conflicting. The `Host *`
baseline adds `HashKnownHosts` for host privacy, `UpdateHostKeys` for key rotation, and `SetEnv TERM=xterm-256color` for
terminal compatibility. Explicit TERM assignments and other environment values are preserved. Existing timeouts,
multiplexing, and keepalives are left alone. A config without a `Host *` block, or one `ssh -G` cannot parse, is
reported rather than guessed at.

| Observed target | Action |
|---|---|
| Missing | Atomically install a regular file |
| Byte-identical | No-op |
| Old link into a `workspace-setup` checkout, including a broken `/tmp` link | Replace it with a regular file |
| Exact hash of a previously shipped file | Atomically upgrade it |
| A previously shipped shell file plus only `PATH` blocks that installers or this setup appended: opencode's and `agy install`'s exports, the `env.d` loader, the `~/.profile` provider block | Atomically upgrade it; the shipped file already sets that `PATH` |
| Byte-identical to the distribution's `/etc/skel` copy | Atomically upgrade it — a fresh Linux account's `~/.bashrc` and `~/.profile` are what `adduser` copied, not user content |
| Parseable supported format with unrelated user values | Merge only the required keys |
| Semantically compliant custom shell file | Preserve it |
| Ambiguous user-owned file or unrelated symlink | Preserve it, report a conflict, and fail postflight rather than overwrite |

### Making the repository's configuration win

`CONFIG_ADOPT=all` reverses the rule above for everything setup configures: the repository's version replaces yours. A
colon-separated list of paths or basenames, such as `CONFIG_ADOPT=settings.json:.bashrc`, limits it to those. A basename
names every configured file of that name: `config` covers both `~/.ssh/config` and bat's `config`, so the commands setup
suggests use full paths. Each file it changes is first copied to `<path>.superseded.<timestamp>` (with a leading dot for
zsh's `_*` function files, so zsh does not load the copy), and a rerun with nothing left to change writes nothing.

| What setup configures | With `CONFIG_ADOPT` |
|---|---|
| Files it ships whole: shell startup files, kitty, bat, yazi, direnv, uv, gh, Codex rules, Copilot hooks, Claude's status line, generated completions, including edited copies and symlinks to other files | Replaced by the shipped file; a symlink's target is left untouched |
| Claude and Antigravity `settings.json` | The shipped keys take the shipped values, your own `claude-settings.json` still outranks them, other keys stay, and the deny lists are combined |
| `~/.ssh/config` | The shipped `Host *` directives replace the same directives before any `Host` or `Match` line and in `Host *` blocks, and `SetEnv TERM` takes the shipped value there; per-host blocks stay |
| `~/.npmrc` | The keys setup writes take its values; registries and tokens stay |
| Apple Container's `config.toml` | The keys setup writes, including the registry domain, take its values; resource limits stay |
| OpenCode configuration | The shipped deny rules replace your rules for the same commands |
| `~/.gitconfig` | The baseline settings take setup's values, and on Linux Git Credential Manager replaces another credential helper |
| Ptyxis settings | Setup's values replace the ones you set |
| Agent instructions and old bundled-skill copies | The shipped instructions become the shared file ([Instructions](#instructions)); edited skill copies move to `~/.agents/superseded/` |

It does not delete what setup does not declare: skills, MCP servers, and plugins outside the manifests stay unless you
pass the pruning options, and applications, packages, and executables from other providers keep the rules in this
section.

### What the vendor archives write that dpkg does not own

Registering a vendor archive means running that vendor's maintainer scripts, and several write into `/etc` instead of
packaging it. Claude Desktop's `postinst` writes an AppArmor profile `dpkg -S` reports no owner for; the Codex app ships
one as a conffile and manages its own `disable/` symlink. Both need one: Ubuntu 26.04 sets
`kernel.apparmor_restrict_unprivileged_userns=1`, and an Electron app cannot open its namespace sandbox without `userns`
permitted.

Microsoft Edge's package copies a profile into `/etc/apparmor.d` on every upgrade. On Ubuntu releases with the
package-owned `msedge` profile, the copy creates a second attachment for `/opt/microsoft/msedge/msedge`; the kernel then
leaves Edge unconfined and denies the unprivileged user namespace its sandbox needs. Setup diverts Edge's packaged
source profile, unloads and removes the copy, and loads Ubuntu's profile. The diversion prevents later Edge upgrades
from recreating the conflict. Postflight verifies both the source files and the loaded profiles. On releases without
Ubuntu's `msedge` profile, Edge's own profile remains in use.

## Environment variables

All optional:

| Variable | Default | Purpose |
|---|---|---|
| `GIT_NAME` | `Your Name` | Name for `~/.gitconfig` `[user].name` |
| `GIT_EMAIL` | `you@example.com` | Email for `~/.gitconfig` `[user].email` |
| `HOST_PROFILE` | `workstation` | `workstation` installs the requested desktop payload regardless of whether setup is run locally or over SSH. `headless` applies the platform's graphical skip controls. On Linux it sets `SKIP_FONT`, `SKIP_FLATPAK`, `SKIP_LIBREOFFICE`, `SKIP_VSCODE`, `SKIP_CLAUDE_DESKTOP`, `SKIP_CODEX_APP`, `SKIP_GNOME_EXTENSIONS`, `SKIP_SSH` and `INSTALL_RECOMMENDS=0`. |
| `SETUP_SESSION_KIND` | auto-detected | macOS only: test/orchestration override, exactly `local`, `ssh`, or `noninteractive`; SSH/CI evidence cannot be relabeled `local`, and normal runs should leave this unset |
| `SKIP_FONT` | (unset) | Both platforms: skip the graphical font/Kitty stages (and, on macOS, workstation applications and Terminal integration); SSH terminfo remains installed |
| `SKIP_NERD_FONT` | (unset) | macOS only: skip only the Nerd Font |
| `SKIP_KITTY` | (unset) | macOS only: skip only the Kitty application; does not remove it or select another terminal |
| `SKIP_MACOS_APPS` | (unset) | macOS only: skip workstation applications, Kitty included, other than the separately controlled font |
| `SKIP_TERMINAL_PROFILE` | (unset) | macOS only: skip Apple Terminal integration; on Linux, `SKIP_FONT` controls the Ptyxis profile |
| `CONFIGURE_APPLE_TERMINAL` | (unset) | `1` permits importing the "Workspace" profile, but only from a detected local interactive session |
| `SET_APPLE_TERMINAL_DEFAULT` | (unset) | `1`, together with `CONFIGURE_APPLE_TERMINAL=1`, permits selecting "Workspace" inside Terminal.app |
| `INSTALL_CHATGPT_APP` | (unset) | `1` installs a missing ChatGPT app from OpenAI's download |
| `INSTALL_CLAUDE_DESKTOP` | (unset) | `1` installs a missing Claude Desktop app from Anthropic's download |
| `SKIP_SSH` | (unset) | Set to `1` to skip SSH key generation |
| `SKIP_DOCKER` | (unset) | Set to `1` to skip the Docker Engine install stage (Linux only) |
| `SKIP_CONTAINER` | (unset) | Skip Apple Container, its config/skill/completions, and `container-compose` (macOS only) |
| `CONTAINER_START` | (unset) | `1` starts Apple Container with kernel installation enabled; installed-and-stopped is the default healthy state |
| `SKIP_LIBREOFFICE` | (unset) | Set to `1` to skip LibreOffice — a GUI application, so set this on a headless host (both platforms) |
| `SKIP_VSCODE` | (unset) | Skip Visual Studio Code (both platforms); on macOS this also skips the `code`/`code-tunnel` user-local links |
| `SKIP_CLAUDE_DESKTOP` | (unset) | Set to `1` to skip the Claude Desktop app — it is a GUI application, so set this on a headless host (Linux only) |
| `SKIP_CODEX_APP` | (unset) | Set to `1` to skip the Codex app — it is a GUI application, so set this on a headless host (Linux only) |
| `SKIP_CHROME` | (unset) | Set to `1` to skip the Google Chrome package on Linux or the app on macOS. Agent-browser can download Chrome for Testing when it finds no browser. On Ubuntu that download needs its own runtime libraries and a usable Chrome sandbox. |
| `SKIP_COMPLETIONS` | (unset) | macOS only: skip Homebrew external-command linking and generated upstream CLI completions |
| `SKIP_REMOTE_AUDIT` | (unset) | macOS only: skip the read-only Remote Login/FileVault/firewall/power report |
| `SKIP_HEADLESS_CREDENTIALS` | (unset) | Set to `1` to skip the check that credentials are reachable without a GUI session, on a Mac only ever used at its own keyboard (macOS only) |
| `SSH_KEY_PASSPHRASE` | (unset) | Linux uses an interactive passphrase by default; set `none` for a disposable host |
| `INSTALL_RECOMMENDS` | `1` | Linux only: `0` installs the toolbox's apt packages without their recommendations; what setup needs from them is declared in `PACKAGES_APT` |
| `SKIP_FLATPAK` | (unset) | Linux only: skip the Flatpak package and the Flathub stage |
| `SKIP_FLATPAK_DESKTOP` | (unset) | Linux only: skip the GNOME Software Flatpak plugin |
| `SKIP_GNOME_EXTENSIONS` | (unset) | Linux only: skip GNOME Extension Manager |
| `PRESERVE_CLI_DUPLICATES` | (unset) | `1` keeps alternate installations of declared commands instead of retiring them after postflight |
| `UPDATE_SYSTEM` | (unset) | Linux only: `1` runs apt `full-upgrade`, dependency repair and `autoremove --purge` (each previewed), `systemctl daemon-reload`, `update-grub` and `update-initramfs -u` where installed, snap and Flatpak refreshes, and uv updates, then reports pending firmware updates from `fwupdmgr` |
| `UPDATE_FIRMWARE` | (unset) | With `UPDATE_SYSTEM=1`, `1` also applies firmware updates. Applying them changes the measured boot chain, so a TPM-sealed disk key asks for its recovery key at the next boot |
| `CONFIG_ADOPT` | (unset) | `all` or a colon-separated path/basename list makes the repository's configuration win, backup first; see [Making the repository's configuration win](#making-the-repositorys-configuration-win) |
| `REPO_ARCHIVE_URL` | GitHub `main` archive | Source archive used for the temporary `curl\|bash` payload |
| `REPO_URL` | (unset) | Optional git repository override; requires `git` before bootstrap |
| `FORCE_COLOR` | (unset) | Set to `1` to force colored output |

## Usage with custom git identity

```bash
curl -fsSL https://raw.githubusercontent.com/mssaleh/workspace-setup/main/setup.sh | \
  GIT_NAME="Your Name" GIT_EMAIL="you@example.com" bash
```

## What it does NOT do (by design)

- **Does not install databases at user level.** No Postgres, MySQL, Redis, etc. via `brew services`. Dev databases
  belong in containers with mounted volumes. The script installs `container`/`container-compose` (macOS) or Docker
  Engine + Compose v2 (Linux), but does not configure database instances.
- **Does not authenticate with GitHub.** Run `gh auth login` manually after.
- **Does not attach Ubuntu Pro.** Much of the Linux toolbox comes from Ubuntu's universe component, whose security
  updates Canonical publishes through Pro's esm-apps. `pro security-status --esm-apps` lists the installed packages it
  covers; attach with `sudo pro attach`, free for personal use on up to five machines.
- **Does not install Docker on macOS.** macOS uses Apple's native `container` CLI (Virtualization.framework micro-VMs +
  Rosetta, no daemon). On Linux, the official Docker Engine is installed natively — it's the standard runtime there.
- **Does not put a secret on the machine.** Setup manages the PATH snippet in `~/.config/shell/env.d/` and enforces
  private permissions. Credential snippets belong to you. Postflight syntax-checks them without printing their contents.
- **Does not push SSH keys anywhere.** The public key stays at `~/.ssh/id_ed25519.pub`; add it to GitHub manually or via
  `gh auth login`.
- **Does not apply the optional files under `system/`.** Package managers and their installers necessarily write to
  their native locations (`/opt/homebrew`, `/Applications`, `/usr/local`, package receipts, and Linux package/systemd
  paths); those exact owners are listed above. The reviewed SSH/sysctl/Docker examples under `system/` remain manual
  because their host-wide policy cannot be inferred safely.
- **Does not enable Remote Login, change its allow-list, grant Full Disk Access, change FileVault/firewall/power policy,
  change the login shell, or select Kitty as the default terminal.** The macOS remote stage reports effective state
  only.
- **Does not quit running applications to upgrade them or perform blanket Homebrew cleanup.** Updates are scoped to
  declared packages and their native dependencies.
- **Does not authenticate coding agents or MCP services.** Agent verification checks configuration and skill payloads;
  service authentication and reachability remain separate.
- **Does not silently overwrite unknown user configuration.** Missing Git defaults, supported agent-policy keys, and the
  two `~/.ssh/config` security directives are merged without removing unrelated values. An ambiguous file is preserved
  and causes postflight to report a conflict.
- **Does not set the Apple Terminal font or colors.** When explicitly requested locally, the "Workspace" profile carries
  only verified scalar settings: geometry, Option-as-Meta, bell, antialiasing, background blur, and shell-exit behavior.
  Font, colors, and unverified scrollback keys remain user choices.

## System-level files you install yourself

These optional system-level changes are outside automatic provisioning. Each is reviewed and reversible. Nothing here is
required for the rest of the setup to work.

### STM32CubeCLT shadowing the system build tools — `system/profile.d/`

STM32CubeCLT ships `/etc/profile.d/cubeclt-bin-path_<version>.sh`, which *prepends* eight directories to `PATH`. Its
bundled CMake, GNU Make, Ninja and LLVM then win over the distribution's copies in every login shell, and — because the
systemd user manager inherits the login environment — in every GUI application too. An unrelated CMake project,
`node-gyp`, or a Python wheel builds against a vendor toolchain nobody chose for it.

That file belongs to the `stm32cubeclt-<version>` package and returns under a new version-suffixed name on each upgrade,
so it is left alone and its effect is corrected afterwards. `run-parts` sorts `/etc/profile.d` in C collation, which
puts a `zz-` name last:

```bash
sudo install -m 0644 system/profile.d/zz-stm32cubeclt-path.sh /etc/profile.d/
```

The programmer, the ST-LINK GDB server and `arm-none-eabi-*` stay on the global `PATH`. CMake, Make, Ninja and
`st-arm-clang` are reached per project through `use_stm32` in `~/.config/direnv/direnvrc`.

Verify in a **new login shell** — `/etc/profile.d` is not read by the shell that installed the file:

```bash
bash -lc 'command -v cmake make ninja'                    # all under /usr/bin
bash -lc 'command -v arm-none-eabi-gcc STM32_Programmer_CLI'   # both under /opt/st
```

Also confirm the ordering, since the correction only works if `run-parts` sorts this file after the vendor's — it uses C
collation, which is what the `zz-` prefix buys:

```bash
run-parts --list --regex '^[a-zA-Z0-9_][a-zA-Z0-9._-]*\.sh$' /etc/profile.d \
  | xargs -n1 basename | grep -nE 'cubeclt|stm32'
```

### Watch limits — `system/sysctl.d/`

Ubuntu's 65536 inotify watches and 128 instances are reached by an editor indexing a large tree plus a few agent
sessions, and the failure is silent: a watcher stops noticing changes rather than reporting an error.

The watch ceiling cannot be a constant: each watch pins about 1 KB of unswappable kernel memory, so a fixed 1M watches
is 1.5% of a 64 GB workstation and 12% of an 8 GB laptop. It is templated on RAM — one watch per 64 KB:

```bash
watches=$(( $(awk '/^MemTotal:/ {print $2}' /proc/meminfo) / 64 ))
sed "s/\${INOTIFY_WATCHES}/$watches/" system/sysctl.d/60-dev-limits.conf \
  | sudo tee /etc/sysctl.d/60-dev-limits.conf >/dev/null
sudo sysctl --system
```

Verify the running values, not the file. `sysctl --system` merges all its directories into one list sorted by filename
and the **last** assignment wins, so a package dropping a `70-` file silently outranks this one:

```bash
sysctl fs.inotify.max_user_watches fs.inotify.max_user_instances
grep -rl 'inotify' /etc/sysctl.d /run/sysctl.d /usr/lib/sysctl.d 2>/dev/null \
  | xargs -n1 basename | sort      # 60-dev-limits.conf must sort last
```

`vm.swappiness` is deliberately absent: lowering it suits a machine with far more RAM than swap and brings the OOM
killer forward on one without, which is a judgement about a host rather than a development default. Add
`vm.swappiness = 10` to the installed file if yours is the former.

### Unbounded container logs and memory — `system/docker/`

The default `json-file` driver has no size limit, so one chatty container fills the disk. `daemon.json` is a
**merge target, not a drop-in replacement**: it carries the `runtimes.nvidia` block that `nvidia-ctk` writes, so compare
it against what is already there before copying, and keep any local additions.

Containers otherwise also run in `system.slice` with no memory limit, while systemd-oomd watches only user sessions. A
large `docker build` or a few kind clusters can then hold the host in reclaim until oomd kills part of the desktop
session. `"cgroup-parent": "docker.slice"` puts containers, kind nodes and the `RUN` steps of `docker build` under
`docker.slice`, which throttles them at 65% of RAM, caps them at 72%, and lets oomd kill inside the slice under
sustained memory pressure.

Restarting the daemon stops every running container, so check first.

```bash
docker ps -q | wc -l                                     # expect 0
diff -u /etc/docker/daemon.json system/docker/daemon.json || true   # exits 1 when they differ
dockerd --validate --config-file system/docker/daemon.json
sudo cp -a /etc/docker/daemon.json "/etc/docker/daemon.json.bak-$(date +%Y%m%d)"
sudo install -m 0644 system/docker/docker.slice /etc/systemd/system/docker.slice
sudo systemctl daemon-reload
sudo install -m 0644 system/docker/daemon.json /etc/docker/daemon.json
sudo systemctl restart docker
```

Verify against real objects rather than the config file — a setting that parses is not necessarily a setting that
applies:

```bash
docker run --rm -d --name logcheck --entrypoint sleep alpine 30 >/dev/null
docker inspect logcheck --format '{{.HostConfig.LogConfig.Config}}'   # max-file:3 max-size:10m
cat "/proc/$(docker inspect logcheck --format '{{.State.Pid}}')/cgroup"  # 0::/docker.slice/docker-<id>.scope
systemctl show docker.slice -p MemoryHigh,MemoryMax       # 65% and 72% of RAM, in bytes
oomctl | grep docker.slice                                # listed while a container runs
docker network create pool-check >/dev/null
docker network inspect pool-check --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}'  # 10.201.x
docker network rm pool-check >/dev/null
docker buildx inspect --bootstrap default | grep -A4 'GC Policy'   # Reserved Space: 10GiB / 30GiB
```

The readback matters because `dockerd --validate` accepts unknown keys — `{"totallyNotAKey": "10GB"}` also reports
`configuration OK`. Build-cache keys are `reservedSpace`, `maxUsedSpace` and `minFreeSpace`; `keepStorage` is the
pre-Docker-28 name for `reservedSpace`, still accepted but gone from `buildx prune`.

### kind clusters change host kernel settings

kind nodes are privileged containers, and these settings are not namespaced, so a node's writes land on the host and
stay after the cluster is deleted:

- The kubelet sets `kernel.panic=10`, `kernel.panic_on_oops=1` and `vm.overcommit_memory=1` (`setupKernelTunables` in
  Kubernetes' `pkg/kubelet/cm/container_manager_linux.go`). These are its requirements: with
  `protectKernelDefaults: true` it refuses to start instead.
- The node's systemd applies the image's own `/usr/lib/sysctl.d/10-coredump-debian.conf`, which sets
  `kernel.core_pattern=core`. That replaces apport's or systemd-coredump's pipe, and the host's crashes stop producing
  reports.

Mask that file in every node of a cluster definition. systemd treats a character device in a configuration directory as
`/dev/null`, so the node skips it:

```yaml
nodes:
- role: control-plane
  extraMounts:
  - hostPath: /dev/null
    containerPath: /usr/lib/sysctl.d/10-coredump-debian.conf
    readOnly: true
```

`kind create cluster` without `--config` cannot carry the mount; pass the definition on stdin with `--config -`. After a
cluster starts, `sysctl kernel.core_pattern` still begins with `|`.

### Networking in the initramfs — `system/dracut.conf.d/`

Only for a host that has the `ubuntu-server` metapackage, which hard-depends on `cloud-initramfs-dyn-netconf` and
`cloud-initramfs-copymods`. Ubuntu 26.04 builds the initramfs with dracut, which includes a module that has no `check()`
in every image. `dyn-netconf` then brings systemd-networkd into the initramfs: each boot takes a DHCP lease before the
root filesystem mounts and leaves a match-all `/run/systemd/network/zzzz-dracut-default.network` behind. Omitting the
two modules removes networkd as well, whose own module is included only on request. A root filesystem on iSCSI or NFS
needs that early network.

That leftover file can be the only network configuration a host has. Check that nothing after boot relies on it before
installing:

```bash
dpkg-query -W cloud-initramfs-dyn-netconf cloud-initramfs-copymods
systemctl is-active systemd-networkd     # inactive: NetworkManager owns the links
networkctl status --all --no-pager | grep 'Network File'   # if active: none may name zzzz-dracut-default.network
sudo install -m 0644 system/dracut.conf.d/90-no-initrd-network.conf /etc/dracut.conf.d/
sudo update-initramfs -u -k all
```

Verify in the image and, after a reboot, in the boot log:

```bash
sudo lsinitrd -m "/boot/initrd.img-$(uname -r)" | grep -E 'dyn-netconf|copymods|systemd-networkd'   # no output
journalctl -b -o short-monotonic | grep -m1 systemd-networkd   # nothing before switch-root
```

### Desktop and remote SSH agents

A GNOME desktop can run gnome-keyring's GCR agent alongside the OpenSSH systemd socket. GUI applications may use that
desktop agent. Incoming SSH sessions are independent: a socket supplied by `sshd`, including an agent-forwarding socket,
is authoritative and shell startup preserves it. Without forwarding, an SSH shell can use the local OpenSSH systemd
socket.

To make GUI applications use the same OpenSSH agent as local terminal shells:

```bash
systemctl --user mask gcr-ssh-agent.socket gcr-ssh-agent.service
systemctl --user stop gcr-ssh-agent.service gcr-ssh-agent.socket
systemctl --user set-environment "SSH_AUTH_SOCK=$XDG_RUNTIME_DIR/openssh_agent"
```

Confirm the desktop manager's selection without logging out:

```bash
systemctl --user show-environment | grep SSH_AUTH_SOCK   # …/openssh_agent
ssh-add -l                                               # keys still loaded
```

This desktop choice does not alter an active or future SSH-forwarding socket.

### Making the PATH fix reach already-running GUI applications

The systemd user manager inherited its `PATH` when the session started, so applications it launches keep the vendor
toolchain until the next login. A logout fixes it; this applies the same correction immediately, by running the profile
script against the manager's current value rather than guessing a new one:

```bash
CUR=$(systemctl --user show-environment | sed -n 's/^PATH=//p')
FIXED=$(env -i PATH="$CUR" /bin/dash -c '. /etc/profile.d/zz-stm32cubeclt-path.sh; printf "%s" "$PATH"')
systemctl --user set-environment "PATH=$FIXED"
```

### SSH server hardening — `system/sshd/`

`system/sshd/10-workspace-setup.conf` is a reviewed Ubuntu baseline for terminal-only hosts. It disables password
authentication, so install it **only after** confirming that key-based login works **from the machine you connect from**
— not from this one. A host does not list its own key in its own `authorized_keys`, so `ssh $USER@localhost` fails on a
correctly configured machine and is not a useful test.

```bash
# On the client you will connect from:
ssh -o PreferredAuthentications=publickey -o BatchMode=yes <host> true

# Then on the host:
grep -c '^ssh-' ~/.ssh/authorized_keys      # must be at least 1
sudo install -m 0644 system/sshd/10-workspace-setup.conf /etc/ssh/sshd_config.d/
sudo sshd -t                                # must pass; see below
systemctl is-active --quiet ssh.service && sudo systemctl reload ssh
```

The reload is conditional because Ubuntu 26.04 enables `ssh.socket` instead of `ssh.service`: systemd holds port 22 and
starts `sshd` on the first connection, so between connections there is nothing to reload and `systemctl reload ssh`
answers `ssh.service is not active, cannot reload`. `sudo ss -tlnp 'sport = :22'` naming `systemd,pid=1` means
socket-activated.

That inverts where the risk sits. The old model keeps serving the previous configuration until you reload, quietly
giving you a second chance; socket activation starts a fresh `sshd` that reads whatever is on disk now. `sshd -t` is
then the only thing between a typo and a host you cannot log into.

The number decides whether the file does anything. `sshd_config` is **first**-wins — "for each keyword, the first
obtained value will be used" — and the `Include` sits near the top, so the lexicographically *first* drop-in decides
each keyword. Ubuntu cloud images carry `/etc/ssh/sshd_config.d/50-cloud-init.conf` with `PasswordAuthentication yes`; a
hardening file numbered above it parses, passes `sshd -t`, and is ignored.

That is the opposite of `sysctl.d` above, where the last file wins — same idiom, inverted precedence, which is why both
sections check the running value:

```bash
sudo sshd -T | grep -E '^(passwordauthentication|pubkeyauthentication|permitrootlogin)'
```

Anything other than `passwordauthentication no` means another drop-in got there first; `sudo sshd -T -f /dev/null` is
not a substitute, since it skips the `Include` entirely. List what else is in play with `ls /etc/ssh/sshd_config.d/`.

### Turning on the firewall breaks desktop discovery

No ruleset ships here — which ports a machine should expose, and to which subnets, is site policy rather than a
development default. The trap is worth knowing before you run `ufw enable`, because it is silent and it is delayed.

`ufw`'s stock `before.rules` already accepts the well-known multicast destinations — mDNS to `224.0.0.251:5353` and
`ff02::fb`, SSDP to `239.255.255.250:1900` and `ff02::f`. What it cannot accept is the **unicast replies**: a device
answers an SSDP `M-SEARCH` from its own address on port 1900, and because the query went to the multicast group rather
than to that device, conntrack has no matching entry and `RELATED,ESTABLISHED` never fires. WS-Discovery on 3702 is not
in `before.rules` at all, nor is the `ff02::c` group IPv6 announcements use.

Nothing logs an error. GNOME Files stops listing SMB shares, cast and DLNA targets vanish, printers stop being found,
and a UPnP mapping fails minutes later somewhere unrelated.

Prefer the profiles a package registers (`ufw app list` — `wsdd`, `cups`) over raw ports, and scope the rest to the
subnets you are on:

```bash
ip -brief -4 addr | awk '$1 != "lo" {print $1, $3}'   # the CIDRs to scope to
```

Verify by using the desktop, not by reading `ufw status`: open Files → Other Locations and confirm the shares appear. A
rule that parses is not a rule that lets the protocol work.

## Terminals and clipboard

`xterm-kitty` terminfo is part of the non-GUI package baseline and remains installed when `SKIP_FONT=1`. Ubuntu uses the
lightweight `kitty-terminfo` package; hosts without that package compile Kitty's official definition into `~/.terminfo`.
Postflight resolves the entry with Kitty's private `TERMINFO` environment removed, matching a headless session. On macOS
the entry lives only in the user's `~/.terminfo`, so a process that runs with another `HOME`, such as `sudo` resetting
it, cannot resolve `TERM=xterm-kitty`; prefix such a command with `TERM=xterm-256color`.

Ordinary SSH uses `SetEnv TERM=xterm-256color` in the local `~/.ssh/config`. OpenSSH negotiates that terminal type with
the remote PTY without requiring server `AcceptEnv` changes. Pagers and sudo work with the remote system's standard
terminfo. This client setting copies no files to the remote host. Kitty's local terminal type remains `xterm-kitty`; the
opt-in `ks` profile supplies its native terminal environment through Kitty's bootstrap.

For immediate recovery in an existing remote shell that reports an unknown or partially functional terminal, set its
terminal type for that session:

```bash
export TERM=xterm-256color
```

Kitty owns tabs, splits, scrolling, keyboard, mouse, and clipboard access. OSC 52 writes work locally and through SSH;
clipboard reads still ask for confirmation. `ds <host> [session]` uses OpenSSH on a separate connection to attach to a
named `zmx` session on the host (`main` by default). Its shell and foreground process survive a dropped connection;
running `ds` again restores the screen and reattaches. `zmx` does not provide tabs or splits. Setup removes the previous
tmux package and its known managed config once `zmx` is installed; it preserves a user-edited config. Linux keeps the
package when its removal would also remove reverse dependencies such as `ubuntu-server`, or when the package is
explicitly held. `ds` is still verified to use `zmx`. If tmux still has live sessions, setup leaves its package
installed and postflight fails, which stops the run before agent synchronization, until its owner exits the sessions and
reruns setup.

A TUI killed by a signal never sends the disables for what it turned on, so a killed `claude` or `opencode` would leave
the terminal on the alternate screen with mouse reporting, focus events and the kitty keyboard flags still set.
`~/.bashrc` and `~/.zshrc` clear all of those at the next prompt after a signal status, which Ctrl-C at the prompt also
produces. The bash hook is installed whether `PROMPT_COMMAND` arrives as a string or as the array that Ubuntu's login
scripts create, and it is added last so it runs first: an older hook that resets `$?`, such as zoxide 0.4's, cannot hide
the signal. `ds`, `ks` and `s` also clear mouse and keyboard modes on every SSH exit and leave the alternate screen when
SSH exits 255; a dropped connection does not exit with the signal status those prompt hooks recognize, and a window left
on the alternate screen has no scrollback and sends the wheel to the program as arrow keys. Leaving the alternate screen
is sent as `ESC 7` followed by `CSI ?1049l`: Terminal.app and VTE (Ptyxis) move the cursor to the last saved position
for `?1049l` on the normal screen, and saving the current position first makes that a no-op while still restoring the
pre-TUI position from the alternate screen. Plain `ssh` is not wrapped: after it drops under a full-screen program,
`printf '\e7\e[?1049l'` returns the window to the normal screen. The prompt hooks leave stopped programs alone because
`fg` resumes their control of the terminal.

`ds`, `s` and the plain-ssh path of `ks` use `-S none`, and the kitty ssh kitten does not share connections: a
multiplexed master whose link died silently, after sleep or a network change, hangs every new session until its
keepalive gives up, up to three minutes. Plain `ssh`, `scp` and git keep the shared connection from `~/.ssh/config`;
when one of them hangs that way, `ssh -O exit <host>` closes the stale master.

`ssh` forwards `LANG` and `LC_*`. `~/.bashrc` resets any of them naming a locale the host lacks to `C.UTF-8` with
Ubuntu's own `locale-check`, as `/etc/profile.d/01-locale-fix.sh` already does for login shells, so `ssh host cmd`
starts without `setlocale` warnings. fzf options and key bindings apply only where `fzf --bash` (or `--zsh`) works,
which needs fzf 0.48 or later; an older remote fzf keeps its defaults instead of rejecting the shipped colours.

## Working on a Mac over SSH

Unless `SKIP_REMOTE_AUDIT=1` is set, every macOS run emits a read-only remote-readiness report. It resolves Remote Login
from launchd's effective state, reports whether `com.apple.access_ssh` restricts the current user, counts active
`authorized_keys` entries and reports their mode, then reads FileVault, Application Firewall/stealth mode, and the
`sleep`/`womp`/`tcpkeepalive`/ `powernap` rows for AC and battery. It also calls out Full Disk Access as a separate TCC
decision. There are deliberately no `systemsetup`, `dseditgroup`, `fdesetup`, `socketfilterfw --set*`, `pmset`, or TCC
mutations in this stage.

Apple documents Remote Login, its allow-list, and the separate “Allow full disk access for remote users” switch in
[Sharing settings](https://support.apple.com/en-gb/guide/mac-help/mchlp1066/mac). On Apple silicon with macOS 27, Apple
also supports unlocking FileVault over SSH after restart when Remote Login was already enabled and a supported network
is available; platform eligibility is reported, but the setup cannot prove the preboot network/recovery journey and does
not claim that it has. See Apple's
[FileVault SSH-unlock requirements](https://support.apple.com/en-au/guide/security/sec8447f5049/web).

An SSH invocation is not treated as evidence that the host is headless. This is important for a MacBook normally used at
its own display but occasionally provisioned remotely: the workstation payload still converges, while GUI activation is
deferred. Conversely, `HOST_PROFILE=headless` is an explicit and test-covered statement that no GUI payload should be
installed.

A Mac reached with `ssh` cannot use an interaction-gated login-Keychain item the way a desktop session can. The Security
Server refuses an authorization flow that needs a GUI prompt when the caller has no GUI session, even while someone is
logged in at the console. That is the failure mode exercised by the CLI credential stores covered here, most visibly
`git push` over HTTPS:

```text
fatal: Interaction with the Security Server is not allowed. [0xffff9d24]
fatal: could not read Username for 'https://github.com'
```

The generated `~/.gitconfig` avoids the problem instead of working around it:

```ini
[url "git@github.com:"]
    pushInsteadOf = https://github.com/
```

Pushes go over SSH and authenticate with the key, which needs no Keychain, so they behave identically at the console and
over `ssh`. Fetching and cloning public repositories stay on anonymous HTTPS, so a host whose key is not registered on
GitHub yet is unaffected. Existing HTTPS remotes keep working — nothing needs re-cloning — and a rewrite rule you set
yourself is preserved.

### The general rule

This is not a git problem, or a bug in any particular tool. Measured on macOS from an `ssh` session:

| Keychain operation | Result |
|---|---|
| Read item **metadata** (that it exists, its attributes) | works |
| Read an item's **secret** | `-25308 errSecInteractionNotAllowed` |
| **Create** or update an item | `-25308` |
| Query keychain settings | `-25308` |

The failing operations above require authorization for the calling session, which raises a prompt that the SSH process
cannot display, so the Security framework refuses instead of blocking. For these credential items, an SSH process can
see that an item exists while still being unable to read or update its secret. A CLI that chooses such an item as its
only credential store is therefore unusable in this journey, which is why the same symptom reappears across unrelated
tools.

Metadata being readable is what makes it confusing: a tool can report that it is signed in, and even name the account,
while being unable to produce the token.

The escape hatches do not generalise. `security unlock-keychain` needs the login password every session.
`launchctl asuser`, which borrows the console session, needs root *and* someone logged in at the console — on a Mac
where `sudo` asks for a password, it cannot run unattended at all.

So this setup does not try to unlock the Keychain. It keeps CLI secrets out of it, preferring key-based authentication
and falling back to a file store only where a service offers nothing else:

| Tool | Where its secret lives here | Why |
|---|---|---|
| git → GitHub | nowhere — the ssh key authenticates | `pushInsteadOf`, above |
| ssh, servers, registries with key auth | `~/.ssh` + agent | keys are files; no Keychain involved |
| `gh` | `~/.config/gh/hosts.yml` (0600) | no key-based mode exists; use `gh auth login --insecure-storage` |
| Claude Code | `~/.claude/.credentials.json` (0600) | first-class file fallback, the same path used on Linux |
| Antigravity (`agy`) | its file token store, which agy 1.5.18 selects by itself in an SSH session; desk sessions use the Keychain | sign in once over SSH: `ssh -t <mac> agy` |
| aws, npm, kube | already file-based | unaffected |
| a library that only reads an environment variable | `~/.config/shell/env.d/*.sh` | nothing else exists to point at; see below |

File stores are protected at rest by FileVault and by `0600` permissions, matching Linux, where no Keychain exists.
Postflight reports confirmed Keychain-only credentials, and a Claude file store older than its Keychain login, with the
specific fix. An unconfirmed Claude login is reported without blocking fresh host setup. Set
`SKIP_HEADLESS_CREDENTIALS=1` on a Mac only ever used at its own keyboard.

A passphrase-protected key still needs its passphrase given to an agent once per session; `AddKeysToAgent yes` in the
shipped `~/.ssh/config` keeps it to once, and forwarding an agent from the machine you are sitting at
(`ForwardAgent yes`, scoped to that specific `Host`, never `Host *`) avoids needing a key on the remote Mac at all.

## Tokens that are only ever an environment variable

Plenty of services are reached by a library rather than a CLI. It reads a named variable — `HF_TOKEN`,
`LLAMA_CLOUD_API_KEY`, whatever the SDK documents — out of the environment, and there is no `login` subcommand and no
credential file to point it at. Those live in `~/.config/shell/env.d/`, one file per service:

```bash
# ~/.config/shell/env.d/40-huggingface.sh
export HF_TOKEN=hf_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
```

`~/.bashrc`, `~/.zshenv` and `~/.profile` each source every ordinary, non-symlink `*.sh` file in that directory. In
`~/.bashrc` the loader sits **before** the interactivity gate, and it is `~/.zshenv` rather than `~/.zprofile`, for the
same reason PATH is set in exactly those two places: `ssh <host> <command>` reads neither `~/.bash_profile` nor
`~/.zprofile`, so a token loaded from an interactive branch is missing precisely where automation runs.

Setup maintains `99-workspace-setup-path.sh` to load the selected command providers. If an edited `~/.profile` shadows
those providers after loading the snippets, setup verifies and appends a call to its PATH snippet. The profile's
existing lines and the other snippets belong to you. Setup sets both ordinary directories to `0700` and makes files with
group or other permissions private. Symlinks and other filesystem objects are never followed or replaced; they are
preserved as configuration conflicts and keep postflight red until you remove them or replace them with ordinary files.

A startup file of your own that still resolves the provider artifacts but has lost the loader — an older release you
have edited since, say — is repaired rather than refused: the loader block is inserted before the interactivity gate and
the rest of your file is left alone. Nothing is written until the candidate bytes pass both the PATH probe and the
`env.d` probe, so a bad insertion cannot reach the file. Refusing instead would leave a host that cannot converge
without someone hand-running `CONFIG_ADOPT`, which replaces the whole file and keeps your own lines only as a backup.

Postflight checks the modes, `~` and `~/.config` included — a mode on `env.d` holds only while nothing above it can be
renamed out from under it, the rule sshd enforces on `~` — that every entry is an ordinary file its owner can read, that
every snippet still parses, and that each startup file really delivers the environment to a **non-interactive** shell.
`~/.bash_profile` is asked as well as `~/.bashrc`, being the only file an interactive login bash reads; `~/.zprofile`
and `~/.zshrc` are not, since zsh reads `~/.zshenv` before either. Only the file that has to change is named:
`~/.bash_profile` reaches `env.d` through `~/.bashrc`, so reporting both would hide which one is at fault. No check
reads a snippet aloud. On the host itself, ask the case that fails first:

```bash
ssh <this host> 'printenv HF_TOKEN'
```

`~/.config/shell/README` is installed alongside the directory and says the same thing where it is needed.

## Coding-agent synchronization

`bash setup.sh agents` synchronizes the manifests without running host stages. It preserves additional skills, MCP
servers, plugins, and project-scoped choices. Missing or unreadable manifests stop the run before configuration changes.

| Manifest | Fields | Writer |
|---|---|---|
| `skills.tsv` | source, skills, mode | `npx skills` |
| `mcp.tsv` | name, transport, target, agents | `claude mcp`, `codex mcp`, `opencode mcp`, optional `copilot mcp` and `agy mcp` |
| `plugins.tsv` | agent, marketplace, marketplace source, plugin | `claude plugin` |

### Core, profiles, and your own rows

Every host gets the core in `manifests/`, which provides general CLI skills, cloud documentation servers, and the two
browser MCP servers. The synchronizer reads rows in this order:

1. `manifests/{skills,mcp,plugins}.tsv`, the core.
2. `manifests/profiles/<name>/`, for each selected profile. A profile holds any of the three files.
3. `~/.config/workspace-setup/agents/{skills,mcp,plugins}.tsv`, your own rows, such as a private server or a plugin only
   you use.

Profiles are selected in `~/.config/workspace-setup/agents/profiles`, one name per line, or for one run with
`AGENT_PROFILES=a,b`. The `macos` profile is selected automatically on macOS unless `SKIP_CONTAINER=1`. An unknown
profile, or a skill, server, or plugin declared in two layers, stops the run before configuration changes.

| Profile | Contents |
|---|---|
| `macos` | `apple-container-amd64` |
| `ai-agents` | Temporal, LlamaIndex, CopilotKit, and LiveKit documentation servers |
| `web` | `next-dev-loop`, `shadcn`, and `modern-web-guidance`; the Next.js DevTools server |
| `mcp-dev` | `build-mcp-server`, `build-mcp-app`, and `build-mcpb` |

```bash
mkdir -p ~/.config/workspace-setup/agents
printf '%s\n' web mcp-dev > ~/.config/workspace-setup/agents/profiles
bash setup.sh agents --dry-run
```

### Instructions

Each agent reads one user-level instruction file. Synchronization links every installed agent's file to
`AGENTS_INSTRUCTIONS`, by default `~/.agents/AGENTS.md`, and never merges or overwrites text you wrote.

| Agent | Path linked to the shared file |
|---|---|
| Claude Code | `$CLAUDE_CONFIG_DIR/CLAUDE.md`, default `~/.claude/CLAUDE.md` |
| Codex | `$CODEX_HOME/AGENTS.md` |
| OpenCode | `$XDG_CONFIG_HOME/opencode/AGENTS.md` |
| GitHub Copilot CLI | `$COPILOT_HOME/copilot-instructions.md` ([`copilot help config`](https://docs.github.com/en/copilot/how-tos/copilot-cli)) |
| Antigravity | `~/.gemini/config/AGENTS.md` |

Each of these paths, and the shared file, is classified on its own: missing (or a link that leads nowhere), blank (empty
or only whitespace), holding text, or unusable (a directory or unreadable file, which is never touched). A link counts
as whatever file it ends at. Two files have the same text when they match after ignoring line endings, a byte-order
mark, trailing whitespace, and trailing blank lines. A `CLAUDE.md` holding only `@~/.agents/AGENTS.md` imports the
shared file and counts as reading it.

First the shared file is settled:

| The shared file | The agents' paths | Result |
|---|---|---|
| has text | any | It is shared. When it is a link to one agent's own file, that file moves to the shared path. |
| has no text | no text anywhere | [`dotfiles/agents/instructions.md`](dotfiles/agents/instructions.md) is installed as the shared file |
| has no text | one text, in one file or in same-text copies and links | That file moves to the shared path; when the text is reached only through links to one outside file, such as a dotfiles repository, the shared file links to it |
| has no text | different texts | Nothing is shared or changed, and the files are listed in a warning |

Then each agent's path is handled on its own. A missing or blank path, a link that leads nowhere or to a blank file, and
a file or link with the same text become links to the shared file; a link's old target is left untouched. A path with
different text is kept and reported, as a warning rather than a failure.

The shipped file holds working rules for coding agents on Linux and macOS: precedence, judgment, prose, evidence,
verification, boundaries, and resource use. While the shared file is an unedited shipped version, later runs upgrade it.
`CONFIG_ADOPT=AGENTS.md`, or `CONFIG_ADOPT=all`, makes the shipped file the shared one and links every agent to it,
keeping each previous text beside its file as `<file>.superseded.<time>`.

Agents also read files outside these paths, which are reported and left alone: Codex's `AGENTS.override.md`, which takes
precedence; Antigravity's `~/.gemini/AGENTS.md`, `~/.gemini/GEMINI.md` and `~/.gemini/config/GEMINI.md`; and Copilot's
`$COPILOT_HOME/instructions/*.instructions.md` and `COPILOT_CUSTOM_INSTRUCTIONS_DIRS`. Antigravity truncates a rule file
at 24,000 bytes, and Codex stops reading instructions after 32,768 bytes of global and project files together; a larger
shared file is reported.

### Skills

The core installs `workspace-tools`, GitHub CLI's `gh`, and Astral's `uv` and `ruff`. Shipped manifests select named
skills from this repo and upstream maintainers. Run `npx skills add <source> --skill <name>` from the project that uses
a stack-specific skill. For skills you use across projects, add rows to `~/.config/workspace-setup/agents/skills.tsv`.
Use community skills when first-party resources leave a gap.

Skill sources use `owner/repo` or `owner/repo/path/to/skills`. Discover skill names with `npx skills add <source> -l`.
In `select` mode, list comma-separated names from the `SKILL.md` frontmatter. Personal rows can also use `whole` mode
with `*` to follow a collection. For example, these tab-separated personal rows opt into Cloudflare Terraform and
Anthropic's document workflows.

```tsv
mssaleh/workspace-setup/dotfiles/agents/skills	cloudflare-terraform	select
anthropics/skills	docx,pdf,pptx,xlsx	select
```

Run `bash setup.sh agents --only skills` to sync the selections. The skills CLI owns the shared payloads and lock. An
ordinary run installs missing skills, and fetches a declared skill again when the lock records it from another source,
as after you switch publishers. Use `--update` to refresh declared skills and discover additions to any declared whole
collection. The skills CLI records a moved GitHub repository under its new name; the run then names the row to change.

An ordinary run keeps previously fetched skills. After recording any skills you want to keep in your personal manifest,
preview pruning with `bash setup.sh agents --only skills --dry-run --prune-skills`. The prune removes lock-managed
skills outside the active manifests, including skills added separately through the skills CLI, then their mirror links
and the links to them in the Copilot, OpenCode, and Antigravity skill directories. A skill the skills CLI keeps is
reported. Manually copied skills outside the lock and their links are preserved.

A store skill that is a link to a working copy is served as it is: the mirrors link to it, and a fetch of that name puts
the link back.

A declared skill that is in the store but not in the lock, such as a copy made by hand, is adopted: the skills CLI
replaces the directory and records it in the lock. The previous copy is saved under `~/.agents/superseded/` first and
removed when it matches what the fetch installed; a different copy stays there. A copied directory in a mirrored agent
directory is replaced by a link to the store skill of that name; a copy that differs from the store is moved to
`~/.agents/superseded/` first.

| Agent | Skills | MCP configuration |
|---|---|---|
| Claude Code | `$CLAUDE_HOME/skills`, default `~/.claude/skills` | `$CLAUDE_CONFIG_DIR/.claude.json` when set, otherwise `~/.claude.json` |
| Codex | `~/.agents/skills` and a `$CODEX_HOME/skills` mirror | `$CODEX_HOME/config.toml` |
| OpenCode | shared skills and native skill directories | `$XDG_CONFIG_HOME/opencode/opencode.json` or `.jsonc` |
| GitHub Copilot CLI | `~/.agents/skills`; a `$COPILOT_HOME/skills` mirror only for a custom `COPILOT_HOME` | `$COPILOT_HOME/mcp-config.json` |
| Antigravity | `~/.agents/skills` and `~/.gemini/config/skills` | `~/.gemini/config/mcp_config.json` |

Claude uses a mirror. Codex reads the shared store and also uses its legacy mirror. Setup creates these mirrors on the
first sync when their CLIs are installed. OpenCode reads the shared store directly. Copilot reads it directly at its
default home (`copilot skill --help`: "Personal ~/.copilot/skills/ or ~/.agents/skills/") and gets a mirror only with a
custom `COPILOT_HOME`; an existing `~/.copilot/skills` is left alone. Antigravity reads the shared store from agy 1.5.16
(its changelog) and prefers `~/.gemini/config/skills` on a name collision. A separate copy of a store skill in the
Copilot, OpenCode, or Antigravity directory is reported. Each managed mirror is checked with `-ef` against its own
payload. A whole agent skills directory may link to the shared store.

### MCP servers and plugins

MCP transports are `stdio`, `http`, or `sse`. A stdio target is an npm package specification, optionally followed by
single-spaced arguments; remote targets are complete URLs. Agent lists contain `claude-code`, `codex`, `opencode`, and
the optional `github-copilot` and `antigravity`, or `*` for each of them that is installed. Codex and Antigravity do not
support SSE: an `sse` row naming them fails validation, and `*` leaves them out.

A server satisfies its declaration only when its name, target, kind, and enabled state agree. Stdio comparison ignores
the runner and installation directory, and accepts a resolved version unless the manifest requests a specific version.
Arguments a row declares must match exactly; the core uses this to start `chrome-devtools-mcp` with
`--no-usage-statistics`. Without declared arguments, existing matching command arguments are carried to agents missing
that server, including spaces and empty arguments.

Claude uses native user scope. Replacing an existing Claude or Copilot name requires native removal first; Copilot also
uses native enable. Codex, OpenCode, and Antigravity named adds replace entries; `agy mcp enable` then clears a disabled
flag. OpenCode V2 uses `--global`; V1 named adds already write global configuration. Failed native writes return
nonzero, and a later run can repair an incomplete replacement. Codex starts an interactive OAuth login inside
`codex mcp add` when it discovers OAuth support, so remote Codex adds run with discovery unreachable; sign in to a
server that needs it with `codex mcp login <name>`. The
[Temporal documentation server](https://docs.temporal.io/with-ai) requires a one-time OAuth sign-in before it can answer
queries. A declared Claude plugin that the user disabled is reported and left disabled.

The browser servers start Chrome when a tool is first used. Ubuntu headless setup adds `headless` to Chrome DevTools'
[user configuration](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/main/docs/configuration.md) and gives
each new or stock Playwright entry the `--headless --sandbox` defaults. Existing custom Playwright arguments and server
settings are kept. Use `HOST_PROFILE=headless bash setup.sh agents` to request those Playwright arguments on an
agent-only run. An invocation with the default profile accepts existing Playwright arguments. With `SKIP_CHROME=1`, the
browser entries use the standard manifest settings and require a separately configured browser.

Inspection uses native Codex JSON output, Claude plugin and marketplace JSON listings, Copilot's effective enabled
state, OpenCode's effective config, and Antigravity's `mcp_config.json`, because `agy mcp list` has no JSON output.
OpenCode V2 inspection uses `opencode api --standalone config.get`; V1 uses `opencode --pure debug config`.
Configuration is inspected outside projects, and MCP health checks are not run. V2 documents are applied in precedence
order. See the [OpenCode MCP reference](https://opencode.ai/v2/docs/mcp-servers),
[Claude MCP reference](https://code.claude.com/docs/en/mcp), and
[Copilot MCP reference](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-mcp-servers).

Plugin declarations currently support Claude Code user scope. Project-only plugin installations do not satisfy a
declaration. Additional plugins, desktop-managed MCP entries, project-scoped servers, and directory-specific disabled
choices are reported and preserved.

### Agent options and paths

| Option after `agents` | Effect |
|---|---|
| `--dry-run` | Report proposed changes and unresolved differences without changing agent configuration or skill payloads |
| `--only instructions\|skills\|mcp\|plugins\|verify` | Run one pass and verify its result; `verify` applies no configuration changes |
| `--update` | Refresh declared skill collections, marketplaces, and plugins |
| `--prune-skills` | Remove fetched skills outside the manifest's selections and whole sources |
| `--prune-plugin-cache` | Delete cache directories with no registered marketplace or installed plugin reference |
| `--prune-duplicate-mcp` | Use native removal for aliases with an enabled matching declaration in the same agent |

OpenCode has no native MCP removal command. Duplicate pruning reports that entry as unresolved and exits nonzero; its
configuration needs separate editing.

| Variable | Default or behavior |
|---|---|
| `AGENT_PROFILES` | Profiles for this run, comma-separated, added to those in `~/.config/workspace-setup/agents/profiles` |
| `AGENTS_INSTRUCTIONS` | `$AGENTS_HOME/AGENTS.md`, the instruction file every agent links to |
| `AGENTS_HOME` | `~/.agents`, shared skill root |
| `AGENTS_STORE` | `$AGENTS_HOME/skills` |
| `AGENTS_LOCK` | `$XDG_STATE_HOME/skills/.skill-lock.json` when set, otherwise `$AGENTS_HOME/.skill-lock.json` |
| `CLAUDE_CONFIG_DIR` | Native Claude configuration root, including policy and credentials |
| `CLAUDE_HOME` | Skill and plugin root; defaults to `$CLAUDE_CONFIG_DIR` or `~/.claude`. Claude plugin commands receive it as `CLAUDE_CONFIG_DIR` only when it differs from that default, which also moves Claude's global config to `$CLAUDE_HOME/.claude.json` |
| `CODEX_HOME` | `~/.codex`, shared by provisioning and native Codex commands |
| `COPILOT_HOME` | `~/.copilot`, also honored by native Copilot commands |
| `XDG_CONFIG_HOME` | Defaults to `~/.config` for OpenCode and the user's manifest directory |
| `OPENCODE_CONFIG` | Explicit OpenCode config file; otherwise prefer an existing `.json`, then `.jsonc` |
| `SKILLS_CLI_VERSION` | `latest`, skills CLI release selector |

Provisioning and synchronization resolve agent locations through `lib/agents/paths.sh`. The skills CLI writes its native
store and lock paths; when another path is selected, synchronization creates aliases, the lock's once the skills CLI has
written one. Existing native state moves only to an absent destination. Distinct populated locations report a conflict
without merging or deleting content. Dry runs report these operations.

Agent-only dependencies are Bash 3.2+, coreutils, POSIX `awk`, `sed`, `npx`, Claude Code, Codex, and OpenCode. The
skills CLI requires [Node.js 22.20+](https://github.com/vercel-labs/skills#install-a-skill), which the declared Node 26
line satisfies. Copilot and Antigravity are used when installed. Native commands run with stdin closed. Verification
establishes configuration, not remote service availability or authentication.

## Coding-agent guardrails

The script installs or narrowly merges permission rules for direct package-manager commands.

| Agent | Config file | Blocked commands |
|---|---|---|
| Claude Code | `~/.claude/settings.json` → `permissions.deny` | `brew install/uninstall/upgrade/tap/services/… *`, `apt install/remove/upgrade/… *`, `snap install/remove/refresh *`, and, for Claude only, `pkill *` |
| Codex | `~/.codex/rules/default.rules` → `prefix_rule()` | the package-manager commands (Starlark rules, `decision="forbidden"`) |
| OpenCode | `~/.config/opencode/opencode.jsonc` | the package-manager commands, as deny rules in legacy `permission.bash` or the ordered V2 `permissions` array; a rule you set for one of these commands is kept. [OpenCode permissions](https://opencode.ai/docs/permissions/) |
| GitHub Copilot CLI | `~/.copilot/hooks/workspace-setup-guardrails.json` and its `.sh` | the package-manager commands, as a user `preToolUse` hook that answers `deny`; Copilot takes `permissions.deny` only from organization policy (`copilot help permissions`) |
| Antigravity | `~/.gemini/antigravity-cli/settings.json` → `permissions.deny` | the package-manager commands, as `command(<prefix>)` deny rules. [Antigravity permissions](https://antigravity.google/docs/permissions) |

Read-only commands (`brew list`, `apt show`, `snap list`, etc.) are not blocked. These are prefix rules that stop
accidental package changes, not a boundary: `sudo apt-get install` and options before the subcommand
(`apt-get -y install`) do not match them, and outside Claude Code neither do environment-prefixed commands. Claude Code
matches a deny rule past leading variable assignments and wrappers such as `timeout` and `nohup`
([permissions](https://code.claude.com/docs/en/permissions)). The Copilot hook needs `jq` and lets a command through
when `jq` is missing, because Copilot denies every call whose hook fails.

Codex's `workspace-write` sandbox makes everything outside the project and `/tmp` read-only, so `docker buildx build`
fails to record builder activity in its state directory. When the `docker` CLI is installed, host setup adds that
directory, `${BUILDX_CONFIG:-${DOCKER_CONFIG:-~/.docker}/buildx}`, to `sandbox_workspace_write.writable_roots` in
`~/.codex/config.toml` through Codex's app server, keeping your other settings and comments. The rest of `~/.docker`
stays read-only, because its `config.json` can hold registry credentials. Codex documents `writable_roots` for
`sandbox_mode = "workspace-write"`; with `[permissions]` profiles instead, add the directory to your profile's
filesystem table.

## Claude Code settings

Host setup merges `dotfiles/claude/settings.json` into `$CLAUDE_CONFIG_DIR/settings.json` (default
`~/.claude/settings.json`): settings the file lacks are added, values it already holds are kept, and the deny lists are
combined. A later change you make in `/config` therefore survives reruns, unless you run with `CONFIG_ADOPT`.

| Setting | Value |
|---|---|
| `model`, `effortLevel`, `modelSettings` | Opus; `xhigh` effort for every model; automatic compaction window for Opus 5.5 |
| `permissions.defaultMode` | `auto` |
| `autoUpdatesChannel` | `stable`, the channel setup installs |
| `theme` | `auto`, following the terminal background |
| `statusLine` | `statusline.sh`, installed beside the settings; a `statusline.sh` you wrote yourself is kept (`CONFIG_ADOPT=statusline.sh` replaces it, keeping a backup) |
| `enableArtifact`, `feedbackDrafts` | Artifacts off; feedback drafts off |
| `askUserQuestionTimeout` | `10m` |
| `skipDangerousModePermissionPrompt` | `true` |
| `voice` | dictation on, hold to talk |
| `remoteControlAtStartup`, `inputNeededNotifEnabled`, `agentPushNotifEnabled` | Remote Control at startup with push notifications |
| `crossSessionInbound`, `switchModelsOnFlag` | accept messages from your other sessions; switch models when a request is flagged |
| `workflowSizeGuideline` | `small` |
| `pluginConfigs` | charts on for the built-in easel plugin |

Settings only you want, such as an organization's sandbox domains or a hook with your paths, go in
`~/.config/workspace-setup/agents/claude-settings.json` beside your profiles. Its values outrank the shipped ones, and
host setup merges both the same way, keeping values already in `settings.json` unless you run with `CONFIG_ADOPT`. A
hook script can live in the same directory and be referenced as `"$HOME"/.config/workspace-setup/agents/<script>`,
because Claude Code runs hook commands with `sh -c`.

## Bundled agent skills

This repository publishes three skills in `dotfiles/agents/skills/`. The skills CLI fetches selected skills from this
repository's `main` branch on GitHub into the shared store. An edited skill reaches a host after publication and
`bash setup.sh agents --only skills --update`. Host setup removes known legacy copies of `workspace-tools` and
`apple-container-amd64` from per-agent directories and reports edited copies.

| Skill | When |
|---|---|
| `workspace-tools` | Core on both platforms |
| `cloudflare-terraform` | Opt in through the personal skills manifest |
| `apple-container-amd64` | macOS, unless `SKIP_CONTAINER=1` |

`workspace-tools` highlights tools for search, diffs, documents, browsers, and terminal workflows with one example per
command, and how to run `sudo` in a new kitty window when the agent's session has no terminal. `cloudflare-terraform`
covers account API tokens minted with `cf`, including the OAuth scopes token creation requires, token storage in
`~/.config/shell/env.d/`, one Terraform provider per Cloudflare account, read-only verification, and importing existing
DNS records. `apple-container-amd64` describes Apple's `container` CLI, Rosetta-translated `linux/amd64` builds, native
builder sizing, current build-context handling, and the optional third-party `container-compose` workflow.

The baseline preserves Apple's CPU and memory defaults. The bundled `scripts/optimize-builder.sh CPUS MEMORY` delegates
explicit resource choices to Container's native builder reconciliation and preserves the configuration file. Changing
builder resources can interrupt an active build. The skill cites the upstream source version for behavior that needs
native validation.

## macOS-only vs Linux

The script detects the OS and adapts:

| Component | macOS | Linux |
|---|---|---|
| Package manager | Homebrew | apt-get (Ubuntu 26.04) |
| Host/session policy | `HOST_PROFILE=workstation` by default; SSH/noninteractive sessions suppress activation, not the workstation package set | `HOST_PROFILE=headless` sets the Linux graphical skip controls; `SETUP_SESSION_KIND` is not applied, and desktop integration never selects a default terminal |
| Container runtime | Apple's signed `container` package + Homebrew `container-compose`; installed-and-stopped is healthy, with no baseline CPU/memory override | **Docker Engine** (official, from download.docker.com) + Docker Compose v2 |
| Apple Terminal defaults | untouched unless locally authorized with `CONFIGURE_APPLE_TERMINAL=1`; selecting "Workspace" needs the additional `SET_APPLE_TERMINAL_DEFAULT=1` | skipped |
| SSH agent | macOS Keychain (launchd-managed `com.openssh.ssh-agent`, `--apple-use-keychain`) | socket-activated systemd user unit, forwarding-aware local socket fallback, linger + `AddKeysToAgent yes`; passphrase typed once per boot |
| SSH key passphrase | passphrase-less (Keychain + FileVault protect the on-disk key) | passphrase-protected by default (override with `SSH_KEY_PASSPHRASE=none` for disposable VMs) |
| Nerd Font | brew cask (`JetBrainsMono Nerd Font`) | Current [Nerd Fonts release](https://github.com/ryanoasis/nerd-fonts/releases/latest) → `~/.local/share/fonts` (`JetBrainsMono Nerd Font Mono` variant with single-width icons for TUI alignment) |
| Kitty | [Vendor installer](https://sw.kovidgoyal.net/kitty/binary/) with stable release checks on reruns, or Homebrew for an existing cask | Vendor installer to `~/.local/kitty.app`, with stable release checks on reruns and user-local desktop integration |
| Maccy clipboard manager | [Vendor release](https://github.com/p0deje/Maccy/releases/latest) when absent; existing app preserved | skipped (Linux has its own clipboard managers) |
| LibreOffice | Vendor stable DMG when absent; existing app preserved | Preserves an installed official versioned DEB bundle, Snap, or Flatpak. Otherwise uses `ppa:libreoffice/ppa`, or Ubuntu's package when the PPA cannot be added; skip with `SKIP_LIBREOFFICE=1` |
| Claude Desktop | Vendor download when absent, with `INSTALL_CLAUDE_DESKTOP=1` | Official Anthropic apt repo; skip with `SKIP_CLAUDE_DESKTOP=1` |
| OpenAI desktop apps | [OpenAI's app download](https://learn.chatgpt.com/docs/app) when absent, with `INSTALL_CHATGPT_APP=1` | OpenAI's apt repo, bootstrapped by its published package; skip with `SKIP_CODEX_APP=1`. Separate from the Codex CLI |
| CMake | Homebrew `cmake` | Kitware's own archive (`apt.kitware.com`) when it publishes a 26.04 suite, with a verified key fingerprint and `kitware-archive-keyring` for key rotation. Otherwise uses Ubuntu's package |
| Ninja | Homebrew `ninja` | `ninja-build` from the distribution; Ninja publishes no apt repository |
| Git | Homebrew `git` | `ppa:git-core/ppa`, the PPA git-scm.com names for the current stable Git; when the PPA cannot be added, setup reports it and uses Ubuntu's package |
| GitHub CLI | Homebrew `gh` | GitHub's own archive (`cli.github.com`), every key in the downloaded keyring checked against the declared fingerprints. The vendor archive supplies current stable releases |
| AWS CLI v2 (`aws`) | [AWS's installer](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) with signature verification, user-local payload and launchers; checks updates on reruns | Same installer; restores missing launchers on reruns |
| Google Cloud CLI (`gcloud`) | [Google's SDK archive](https://docs.cloud.google.com/sdk/docs/install-sdk#mac) under `~/.local/share/google-cloud-sdk`; `gcloud components update --quiet` on reruns | Google's official apt archive. An apt preference excludes Google's `kubectl` so the Kubernetes stable archive retains ownership |
| Azure CLI (`az`) | Microsoft's documented [Homebrew cask](https://learn.microsoft.com/cli/azure/install-azure-cli-macos), `azure-cli`; an installed formula is replaced after fetching the cask | Microsoft's apt archive when it publishes the host's suite, with uv as the fallback |
| Cloudflare CLI (`cf`, `cloudflare`) | npm package [`cf`](https://developers.cloudflare.com/cf/get-started/) in `~/.npm/packages`; updated on reruns | same; uses the project's Node 26 runtime |
| Bun (`bun`) | [Bun's Homebrew formula](https://bun.com/docs/installation) | Official npm package |
| RTK (`rtk`) | [RTK's Homebrew formula](https://www.rtk-ai.app/docs/getting-started/installation/) | apt installs the verified publisher package or a same-release baseline build |
| Yazi (`yazi`, `ya`) | Homebrew | [Yazi's stable apt repository](https://yazi-rs.github.io/docs/installation/#debian-and-ubuntu) |
| GoDaddy CLI (`gddy`) | [Official installer](https://developer.godaddy.com/en/docs/api-users/cli/set-up), with checksum verification and execution checked before placement in `~/.local/bin` | same; compares installed and published releases on each run |
| Git credential helper | Git's Keychain helper; `gh auth setup-git` for GitHub | Verified [Git Credential Manager](https://github.com/git-ecosystem/git-credential-manager/releases/latest) archives on x86-64 and arm64, with user-local launchers, registered by its own `configure`; `gh auth setup-git` for GitHub |
| OpenAI API CLI (`openai`) | Official [Homebrew cask `openai/tools/openai`](https://developers.openai.com/api/docs/libraries/openai-cli) | Official release to `~/.local/bin`, verified against its published digest |
| Claude Code (`claude`) | [Native installer](https://code.claude.com/docs/en/setup) with the `stable` channel; `claude install stable` on reruns | same |
| Codex CLI (`codex`) | [OpenAI's installer](https://learn.chatgpt.com/docs/codex/cli) selects `latest`, with state under `CODEX_HOME` and shell setup isolated from user profiles | same |
| GitHub Copilot CLI (`copilot`) | [GitHub's installer](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli) to `~/.local/bin`; compares published releases on reruns | same |
| OpenCode CLI (`opencode`) | Vendor-maintained [`anomalyco/tap/opencode-v2`](https://opencode.ai/v2/docs/) formula | V2 native installer to `~/.opencode/bin`, exposed through `~/.local/bin/opencode`; native V1 installations migrate through the V2 installer |
| Anthropic API CLI (`ant`) | Official [Homebrew cask `anthropics/tap/ant`](https://platform.claude.com/docs/en/cli-sdks-libraries/cli/quickstart) | Official release to `~/.local/bin`, verified against its published digest |
| Antigravity CLI (`agy`) | [Google's installer](https://antigravity.google/cli/install.sh) to `~/.local/bin`; temporary home preserves profiles and aliases; `agy update` checks current releases on reruns; the `PATH` block a manual `agy install` appends is recognized as installer output | same |
| Apex Markdown (`apex`) | Homebrew `ttscoff/thelab/apex` | [Official release](https://github.com/ApexMarkdown/apex) to `~/.local/bin`, checksum verified, with installed and published versions compared on each run |
| Tools not in default apt repo (helm, kubectl, himalaya, ruff) | Homebrew formulae; Ruff uses [Astral's documented uv tool installation](https://docs.astral.sh/ruff/installation/) | official apt repo (helm, kubectl) / official installer (himalaya) / GitHub release → `~/.local/bin` (ruff). Each run compares installed and published versions and upgrades stale artifacts |
| Terraform (`terraform`) | HashiCorp's [`hashicorp/tap/terraform`](https://developer.hashicorp.com/terraform/install) formula; Homebrew's core has no `terraform` formula | HashiCorp's apt archive (`apt.releases.hashicorp.com`), key checked against the fingerprint HashiCorp published when it rotated the key on 2026-09-10 ([HCSEC-2026-33](https://discuss.hashicorp.com/t/hcsec-2026-33-hashicorp-linux-signing-gpg-key-update-ca026560/77734)). A matching `hashicorp.list` from HashiCorp's instructions becomes `hashicorp.sources` |
| `yq` and `cosign` | Homebrew `yq` (mikefarah) and `cosign` | Verified upstream releases in `~/.local/bin`. Ubuntu's `yq` is kislyuk's jq wrapper and upstream `cosign` supplies the selected current release. Setup selects the upstream executables and preserves any installed distribution copies |
| Node.js | Homebrew `node@26`, exposed through user-local links. Setup migrates its Node 24 links and checks current patches on reruns. Postflight checks the resolved executable and declared major | NodeSource apt repo, major set by `NODE_MAJOR` in `lib/manifest.sh`; reruns install the current candidate. An apt preference excludes distribution runtime packages |
| Python | Homebrew `python@3.14`; `python`, `python3`, and `python3.14` receive user-local links | Ubuntu `python3.14` and `python3.14-venv`; reruns install current distribution patches. uv can install other project interpreters on either platform |
| uv | [Astral's standalone installer](https://docs.astral.sh/uv/getting-started/installation/) and receipt; `uv self update` on reruns | same |
| Rustup | [Rust's installer](https://doc.rust-lang.org/stable/book/ch01-01-installation.html); stable toolchain updates preserve the selected compiler | same |
| VS Code CLI | Vendor app download when absent; bundled `code` and `code-tunnel` receive user-local links when free | Official `code` apt package, or a preserved existing Snap/Flatpak equivalent |
| Clipboard CLI | `xsel` is absent from `PACKAGES_BREW`; native GUI/terminal clipboard paths are used | `xsel` is declared in `PACKAGES_APT` for supported X11 sessions |
| npm and npx | Latest stable [npm registry package](https://docs.npmjs.com/try-the-latest-stable-version-of-npm/) in `~/.npm/packages`. Setup selects its launchers for the declared Node runtime. | same |
| npm global prefix | `~/.npm/packages` via `~/.npmrc` (`prefix` + `cache`) — set on both platforms so `npm i -g` never needs sudo | same |
| Kitty | Current vendor bundle at `/Applications/kitty.app`, with Homebrew upgrades for an existing cask | upstream app installer → `~/.local/kitty.app`, plus desktop integration the installer omits: absolute-path `.desktop` entries, `StartupWMClass`, a "New Window" action, and the scalable icon in the hicolor theme; terminal preference remains owned by the desktop or user |
| `xterm-kitty` terminfo | default database or Kitty's official definition compiled into `~/.terminfo` | `kitty-terminfo` apt package, with the same per-user fallback when unavailable; independent of Kitty, X11, Wayland, and `SKIP_FONT` |
| Kitty config | `kitty.conf` + `platform-macos.conf` → `platform.conf`: Cmd-based keymap, `font_size 14`, powerline tabs, `macos_*` options | `kitty.conf` + `platform-linux.conf` → `platform.conf`: Ctrl+Shift keymap, `font_size 11` (matches GNOME's `monospace-font-name`), flat tabs. Cmd is **not** usable — kitty aliases it to Super, which GNOME Shell grabs first, so the bindings load silently and never fire |
| Kitty window decorations | native macOS title bar | `linux_display_server auto` follows the active desktop session, using native Wayland on Wayland and X11 on X11; Wayland title bars use system colors, and `Ctrl+Shift+P` is left to terminal applications. |
| Dotfiles Homebrew paths | `/opt/homebrew/...` (via `$BREW_PREFIX`) | guarded by `command -v brew` / `$BREW_PREFIX`; no-op when brew is absent |
| Shell integrations | zsh: zoxide, fzf, direnv, `zsh-autosuggestions`, `zsh-syntax-highlighting`; Bash receives the matching cross-platform hooks | Bash: zoxide, fzf, direnv + `/usr/share/bash-completion/`; **no zsh on Linux** — the test suite runs the Linux path and fails if it produces any zsh file, if a zsh package reaches `PACKAGES_APT`, or if postflight looks for zsh configuration there |
| Shell config files | regular `bashrc`, `bash_profile`, `profile`, `zshenv`, `zprofile`, `zshrc`, `inputrc`, `nanorc` | regular `bashrc`, `bash_profile`, `profile`, `inputrc`, `nanorc` (no zsh files) |
| Host-local environment | ordinary, non-symlink `~/.config/shell/env.d/*.sh` files sourced by `~/.bashrc` (before its interactivity gate), `~/.zshenv` and `~/.profile` | same directory, same permissions; `~/.bashrc` and `~/.profile` only, there being no zsh |
| Generated completions | Bash + Zsh for Codex, rustup, cargo, opencode, Container, and Container Compose; Homebrew external-command completions linked and zsh paths checked with `compaudit` | unchanged: the existing himalaya Bash lazy loader remains the only generated completion path |
| himalaya completion | brew's generated completion files are unusable (himalaya ≥ 2.0 writes its scripts to files and prints a status line; the formula captures stdout, so every upgrade ships a one-line syntax error). `~/.bashrc` keeps the broken compat file from being sourced (`BASH_COMPLETION_COMPAT_IGNORE`), and lazy loaders — `~/.local/share/bash-completion/completions/himalaya` for bash, a `_himalaya` stub on fpath for zsh — regenerate the real script from the installed binary on first Tab | the upstream artifact ships no completion at all; the same bash lazy loader provides it |
| Update policy | normal reruns refresh metadata and update declared CLI providers; desktop updates belong to their apps; Container waits for a stopped runtime; cleanup remains manual | normal reruns update declared packages and tools; `UPDATE_SYSTEM=1` additionally runs the system update path described under `UPDATE_SYSTEM` |

## Working on this repo

**After changing anything under `dotfiles/`, run `tools/record-known-hashes.sh`.** It is idempotent, and `tests/run.sh`
fails with that same instruction if it is forgotten.

After changing Markdown, run `uvx rumdl fmt .` then `uvx rumdl check .` from the repository root. `.rumdl.toml` selects
GitHub Flavored Markdown and rewraps prose at 120 columns; files Git ignores are skipped.

### How it stays current

Installers select the latest stable release available from their declared provider when they run. The host runtime
exceptions are Node 26 and Python 3.14, declared once in `lib/manifest.sh`; package managers select current patches
within those lines. Ubuntu's Python package includes distribution patches and can trail upstream CPython's patch number.
Use `uv python install 3.14` for the latest upstream 3.14 build, or request another Python version for a project. Setup
does not replace Ubuntu's system interpreter with a uv build. PostgreSQL is supplied only as a container example:
`postgres:18` with `--pull=always` selects the current 18 release and uses its documented `/var/lib/postgresql` volume.

Reruns resolve current releases while preserving edited configuration and unrelated tools. Once the requested versions
and settings are satisfied, their effective values remain unchanged; package-manager metadata can refresh. Setup puts
selected command launchers in `~/.local/share/workspace-setup/bin`, which the shipped shells put first on PATH.
Launchers follow the installed package or tool provider across updates. Script launchers invoke the provider's
executable at its installed path. Postflight checks that a fresh shell resolves the selected providers. After
postflight, setup removes competing standalone native executables in `~/.local/bin`, `~/bin`, and Bun's standalone bin
directory. It also uses npm, uv, and Cargo to uninstall alternate tools when their installation metadata identifies the
executable. Setup reports unrecognized launchers in the standalone directories. System and application-bundled
executables stay with their owners. To retain alternate installations, run
`PRESERVE_CLI_DUPLICATES=1 bash setup.sh host`.

**Ubuntu packages** come from vendor archives when the distribution lacks a suitable package. These archives include
`ppa:git-core/ppa`, `cli.github.com`, `apt.kitware.com`, `pkgs.k8s.io`, `packages.buildkite.com`,
`apt.releases.hashicorp.com`, `downloads.claude.ai`, `deb.nodesource.com`, `yazi-rs.github.io/builds`,
`packages.cloud.google.com`, `packages.microsoft.com/repos/azure-cli`, `ppa:libreoffice/ppa`. On Linux every archive is
registered before any package is installed, so a name resolves to the vendor's build the first time rather than being
installed from the distribution and replaced afterwards. One index refresh covers them all. Ordinary Linux reruns pass
the declared apt inventory to `apt install` again: apt upgrades stale packages and retains packages already at their
candidates. Workstation runs also check the configured apt candidates for LibreOffice, Claude Desktop, the Codex app,
GNOME Extension Manager, and the GNOME Software Flatpak plugin when enabled. Package removal simulation runs before
those transactions. Packages outside the inventory follow the opt-in `UPDATE_SYSTEM=1` path. kubectl resolves the
official
[`stable.txt` endpoint](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/)
on each setup run and selects that release's apt minor repository. Managed installations advance across minor releases;
unrecognized providers are preserved. Failed release discovery retains the existing sources and reports that the latest
release could not be confirmed.

**Linux publisher-installed tools** — `ruff`, `himalaya`, `yq`, `cosign`, `apex`, `openai`, `ant`, `gddy`, standalone
`uv`, and `delta`, `eza` and `lazygit` where apt lacks them — have no package manager carrying them forward, so each run
compares what is installed against what the project publishes and upgrades when the published version is newer. GoDaddy
uses the same comparison on macOS. GitHub release archives use the publisher's SHA-256 sidecar when available, otherwise
GitHub's recorded asset digest. If anonymous API quota is exhausted, the exact named asset's digest is read from
GitHub's release view. Missing or malformed digests prevent installation. Requested archive upgrades propagate download
failures. Newer installed releases are preserved, and uv upgrades itself with `uv self update`. Nothing is replaced
unless it identifies itself: an unreachable publisher, an unparseable version, or a file this project did not place all
mean it is left alone and reported.

RTK has a published Debian package. On Ubuntu, setup checks the current RTK release on reruns and installs updates
through apt. Yazi updates through its signed apt repository with the other Ubuntu packages.

On Ubuntu x86-64 below the v3 CPU level, a verified RTK, GoDaddy CLI, or Apex release that fails its version probe with
an illegal instruction or an ELF loader error is built from the same release tag for baseline x86-64. RTK's compatible
build uses the upstream Debian package metadata. Apex's build installs `libyaml-dev` when it is missing and removes it
afterwards. Setup can replace an incompatible older Apex binary after matching it to its published release. The current
executable stays in place until its replacement runs.

Rust uses `rustup update stable` on reruns, preserving other toolchains and the selected default. Setup uses
`uv tool install --upgrade --python 3.14` with the declared requirements, including MarkItDown's extras; a tool
environment on another interpreter is rebuilt on 3.14. It uses npm's registry `latest` tag for npm itself and native npm
updates for declared global packages.

Workstation runs update Kitty through its installed provider. For a vendor bundle, setup reads the publisher's stable
version and verifies the staged `kitty` and `kitten` before replacing the bundle used by subsequent launches. On macOS,
it verifies the vendor bundle signature and updates an existing Homebrew cask through Homebrew metadata. Linux
JetBrainsMono Nerd Font Mono checks the release version embedded in the installed font and refreshes the Mono variants
from the verified Nerd Fonts archive.

Coding-agent installations use the native update paths listed above. Claude follows its `stable` channel; Codex,
Copilot, OpenCode V2, and Antigravity use their current public release channels. macOS OpenCode updates through its
vendor Homebrew tap. Host postflight executes each agent's version command and checks that the declared provider wins on
PATH. Agent synchronization keeps Copilot optional when run separately on a host provisioned elsewhere.

**Homebrew packages** use current metadata on every host run. `brew install --formula` installs or upgrades the declared
formulae, while `brew upgrade --cask` updates declared CLI casks and fonts. New casks use `brew install --cask`.
Transactions disable automatic cleanup and unrelated installed-dependent checks. Homebrew still resolves required
dependencies and metadata migrations. [Apple's signed Container installer](https://github.com/apple/container) requires
stopped services, so setup defers its update while Container is running. It never starts a service without
`CONTAINER_START=1`. Existing vendor desktop bundles stay outside Homebrew transactions.

The temporary JSONC helper uses `npm update` to resolve the current stable parser within its open dependency range; the
repository lock file is the starting resolution rather than an install-time version ceiling.

**Linux Node.js** comes only from NodeSource. `/etc/apt/preferences.d/nodesource.pref` puts the distribution's `nodejs`,
`npm`, `nodejs-doc` and `libnode-dev` below zero, so apt cannot select them even as a dependency of something else.
Where the distribution's `npm` is installed, replacing it can remove a large number of packages built on it; the run
names them before it proceeds.

### Repository structure

```text
workspace-setup/
├── setup.sh                      # entry point (curl | bash friendly)
├── AGENTS.md                     # canonical project guidance; CLAUDE.md includes it
├── manifests/                    # core skills, MCP servers, and Claude plugins
│   └── profiles/                  # opt-in sets: macos (automatic), ai-agents, web, mcp-dev
├── lib/
│   ├── agents/                   # native agent paths, reconciliation, and verification
│   ├── log.sh                     # logging + stage runner
│   ├── os.sh                      # OS detection + package manager abstraction
│   ├── apt.sh                     # apt repository/package primitives (keys, sources, candidates, removals)
│   ├── upstream.sh                # keeping publisher-installed artifacts on their current release
│   ├── manifest.sh                # source-only platform/provider ownership manifest
│   ├── macos.sh                   # Darwin-only host/session policy
│   ├── config.sh                  # atomic, state-aware regular-file convergence
│   └── known-config-hashes.tsv    # historical source hashes (never installed)
├── tools/
│   ├── record-known-hashes.sh     # maintainer: refresh the hash inventory
│   └── jsonc/                    # locked Microsoft JSONC parser + comment-preserving edits
├── scripts/
│   ├── stage_bootstrap.sh         # established Linux bootstrap path
│   ├── stage_macos_bootstrap.sh   # CLT readiness + Homebrew bootstrap
│   ├── stage_packages.sh          # brew formulae / apt + official installers
│   ├── stage_docker.sh            # official Docker Engine + Compose v2 (Linux only)
│   ├── stage_toolchains.sh        # rustup + uv + agent CLIs
│   ├── stage_agents.sh            # synchronize agents after host verification
│   ├── sync_agents.sh             # agent worker used by setup.sh
│   ├── stage_macos_cli.sh         # macOS CLI links, Node/Python kegs, Google SDK
│   ├── stage_completions.sh       # macOS-only Homebrew link + generated completions
│   ├── stage_dotfiles.sh          # converge ordinary config files into $HOME
│   ├── stage_macos_container_config.sh # preserve Apple resource defaults/user tuning
│   ├── stage_container.sh         # Apple signed-package updates + opt-in system start
│   ├── stage_ssh.sh               # ed25519 keypair + permissions + agent
│   ├── stage_macos_remote.sh      # read-only remote/security/power readiness report
│   ├── stage_fonts_terminal.sh    # established Linux font/Kitty path + shared helpers
│   ├── stage_terminal_profile.sh  # established Linux GNOME Ptyxis behavior
│   ├── stage_macos_graphical.sh   # apps/font/Kitty + guarded Terminal import
│   ├── stage_update.sh            # established explicit Linux update path
│   ├── stage_macos_update.sh      # Homebrew metadata refresh before transactions
│   ├── stage_postflight.sh        # established Linux checks + shared primitives
│   └── stage_macos_postflight.sh  # Darwin-specific verification composition
├── dotfiles/
│   ├── bashrc, bash_profile, profile, inputrc, nanorc # shell/editor — both platforms
│   ├── zshenv, zprofile, zshrc                  # zsh — macOS only, enforced by tests
│   ├── ssh/config                 # example Host block + keepalive defaults
│   ├── claude/settings.json       # Claude Code settings and permissions.deny denylist
│   ├── claude/statusline.sh       # Claude Code status line
│   ├── codex/rules/default.rules  # Starlark prefix_rule() denylist
│   ├── copilot/hooks/             # preToolUse hook with the same denylist
│   ├── gemini/antigravity-cli/settings.json # Antigravity command deny rules
│   ├── agents/instructions.md     # starting instructions for users who have none
│   ├── agents/skills/             # skills this repo publishes through the skills CLI
│   │   ├── apple-container-amd64/ # SKILL.md + scripts/optimize-builder.sh
│   │   ├── cloudflare-terraform/  # Cloudflare tokens and DNS with Terraform
│   │   └── workspace-tools/       # CLI and TUI quick reference
│   └── config/                    # kitty/, bat/, yazi/, gh/, opencode/, container/
│       ├── environment.d/         # Linux OpenSSH-agent environment
│       ├── shell/README           # host-local snippets and the managed PATH hook
│       ├── kitty/kitty.conf       # platform-neutral base; includes `platform.conf`
│       ├── kitty/platform-macos.conf  # → ~/.config/kitty/platform.conf on macOS
│       ├── kitty/platform-linux.conf  # → ~/.config/kitty/platform.conf on Linux
│       └── container/config.toml # stable build/registry defaults; no resource override
├── tests/                          # common runner and host regression tests
│   ├── agents/                    # agent reconciliation regressions
│   ├── integration.sh             # isolated native agent CLI runner
│   ├── integration/               # toolchain image and native integration checks
│   ├── host-integration.sh        # real Linux packages in disposable Docker state
│   ├── host-integration/          # fresh install, rerun, functional and failure cases
│   ├── vm-integration.sh          # booted Ubuntu systemd/Docker/SSH qualification
│   └── vm-integration/            # guest checks
├── system/                         # reviewed /etc files, installed by hand
│   ├── profile.d/                  # undo STM32CubeCLT's PATH prepend
│   ├── sysctl.d/                   # inotify watch/instance limits, templated on RAM
│   ├── docker/daemon.json          # log rotation + builder GC + cgroup parent (merge target)
│   ├── docker/docker.slice         # memory ceiling for containers, kind nodes and builds
│   ├── dracut.conf.d/              # keep networking out of the initramfs on ubuntu-server hosts
│   └── sshd/                       # opt-in terminal-only Ubuntu SSH hardening (10- so it wins)
└── README.md
```

### Tests

```bash
bash tests/run.sh

# Focused suites:
bash tests/run.sh --only host
bash tests/run.sh --only agents

# On macOS 27, this runs the suite under Homebrew Bash and Apple's Bash 3.2:
bash tests/run.sh --only agents

# Real agent CLIs, temporary homes, and shipped manifests:
bash tests/integration.sh
bash tests/integration.sh --image workspace-setup-integration:latest

# Real headless host provisioning, with no host credentials or Docker socket:
bash tests/host-integration.sh

# Real systemd, SSH and Docker Engine in a disposable Ubuntu VM:
bash tests/vm-integration.sh
```

`tests/run.sh` runs every test file, then names each one that failed and exits non-zero. It also names every file that
skipped all or part of its checks, so a run on one platform is not mistaken for full coverage. On macOS it runs the
suite twice, under Apple's `/bin/bash` (what a fresh Mac runs `setup.sh` with) and under Homebrew's bash
(`brew install bash`). Each test starts from `env -i`, with stdin closed and an empty `HOME` and `TMPDIR`,
`LANG=C.UTF-8`, and a `PATH` of system and Homebrew directories, so the shell that starts the suite cannot change a
result.

The suite runs against temporary `HOME` directories and never touches the real one. It covers convergence decisions
(install / no-op / legacy-link repair / known-version upgrade / merge / preserved conflict), the `~/.ssh/config`
baseline merge and the opt-out and unparseable cases it must refuse, the exact Linux and macOS setup-stage routing
contracts, Darwin-module isolation from Linux, host-role/session separation, Command Line Tools gating before Homebrew,
generated-completion ownership/syntax/registration, the directory modes Linux apt sequencing/removal reporting, AppArmor
attachment collisions, native-platform postflight, the host-local environment directory and every way a loader can be
present in a file and still reach no shell, and the streamed `curl | bash` payload bootstrap.

Agent tests cover convergence, source collections, native MCP target repair, enabled state, OpenCode V1/V2, Copilot,
plugin scope and updates, pruning, directory aliases, store relocation, argument preservation, failure recovery, and
streamed execution. They use stubs and require no network.

The integration runner uses Ubuntu 26.04 and builds the Node major declared in `lib/manifest.sh`. It checks official
native coding-agent installation, update reruns, shell-profile preservation, and agent synchronization using the
installed native CLIs. Reused images must match that OS and Node major. Its source snapshot contains only the entry
point, native installer stage, provider manifest, agent worker and libraries, manifests, baseline agent policies,
README, and agent tests. A non-root container has read-only source and root filesystem, disposable scratch and home, and
no host credentials or Docker socket. Downloads reach public skill and plugin sources, and remote MCP discovery is
reachable, so Codex registration runs through the same login-suppressing path as on a host. It does not qualify host
provisioning, desktop behavior, or remote service authentication.

Results under the system temporary directory include image identity, CLI versions, isolation settings, logs, and
configuration snapshots. Checks cover dry runs, native readback, reruns, updates, damaged state, preservation of user
additions, host policy preservation, pruning, personal whole collections, aliases, and relocation, including to a fresh
home. Cleanup removes the test container, home volume, and source snapshot; the toolchain image remains available for
repeat runs. The integration job invokes the same `tests/run.sh --only agents` regression entry point used locally.

The host container runner installs actual distribution packages and publisher artifacts as an ordinary user with sudo
inside the container. It mounts only a read-only source snapshot and forwards `UV_CONCURRENT_DOWNLOADS` when supplied
for tuning package-download parallelism. Docker Engine, desktop applications, and SSH key generation are explicitly
excluded from this container profile. Checks cover fresh provisioning, reruns, login-shell commands, Word conversion,
missing Rust compiler recovery and custom-default preservation, updates to declared npm tools while unrelated uv/npm
tools survive, JSONC comment preservation, malformed configuration, retained dpkg configuration, missing AWS launcher
recovery, Azure CLI migration from uv to apt, download failure, checksum mismatch, and edited shell files. It also
qualifies streamed host execution and combined host/agent setup with native CLIs and reachable remote MCP discovery. The
same `tests/run.sh` regression entry point runs inside the installed host. Logs, image identity, isolation settings, and
the exact source archive remain under the printed temporary results directory; containers and images are removed.

The VM runner requires x86_64 Linux KVM access, QEMU, `qemu-img`, `xorriso`, curl, and 8 GiB of available memory. It
verifies Ubuntu's published cloud-image checksum and uses a disposable 24 GiB virtual disk. The guest receives a
read-only source snapshot, user-mode networking, no forwarded ports, and no host credentials. It qualifies real Docker
Engine startup and container execution, device-group membership after a sudo login, the systemd user SSH agent,
localhost SSH commands and forwarding, reruns, opt-in system updates, and the host functional scenarios. The guest
powers off after its checks; disk images and source mounts are removed while the serial log and source archive remain.

These Linux environments do not qualify macOS, arm64 binaries, desktop sessions, real remote authentication, firmware
updates, or hardware-specific settings. Those require the corresponding native environment. JSONC parsing uses the Node
runtime already installed by provisioning and the `jsonc-parser` dependency declared under `tools/jsonc`; npm resolves
it into disposable temporary state only when a configuration contains comments or trailing commas.
