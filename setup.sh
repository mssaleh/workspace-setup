#!/usr/bin/env bash
# setup.sh — provision the host and configure its coding agents.
# Usage:
#   curl -fsSL https://url/setup.sh | bash
#   # or, on a Linux host that has wget but not curl:
#   wget -qO- https://url/setup.sh | bash
#   # or, from a clone:
#   bash setup.sh
#   bash setup.sh host
#   bash setup.sh plan
#   bash setup.sh agents --dry-run
#
# This script is fully idempotent — safe to re-run. The downloaded payload is
# temporary; the resulting machine contains ordinary packages, applications,
# and regular configuration files, exactly as if they had been set up by hand.
#
# Environment variables (all optional — defaults are sensible):
#   GIT_NAME   — your name for git commits            (default: "Your Name")
#   GIT_EMAIL  — your email for git commits           (default: "you@example.com")
#   SKIP_FONT  — set to 1 to skip graphical workstation features (Nerd Font,
#                Kitty, and on macOS GUI applications + Apple Terminal profile).
#                xterm-kitty terminfo remains a non-GUI SSH requirement.
#                The narrower controls below are macOS-only.
#   HOST_PROFILE — workstation (default) or headless. A headless profile sets
#                the platform's graphical SKIP_* controls; on Linux those are
#                fonts + kitty, Flatpak and desktop apps, plus SKIP_SSH and
#                INSTALL_RECOMMENDS=0. Chrome supplies headless browser tools.
#   SETUP_SESSION_KIND — macOS-only local/ssh/noninteractive test override.
#                SSH and CI evidence always wins; normally leave this unset.
#   SKIP_NERD_FONT — macOS only: set to 1 to skip the Nerd Font only
#   SKIP_KITTY — macOS only: set to 1 to skip the Kitty application only
#   SKIP_MACOS_APPS — macOS only: skip workstation apps other than the font
#   INSTALL_CHATGPT_APP — set to 1 to install ChatGPT on a macOS workstation
#   INSTALL_CLAUDE_DESKTOP — set to 1 to install Claude on a macOS workstation
#   SKIP_TERMINAL_PROFILE — macOS only: skip Apple Terminal integration;
#                Linux Ptyxis remains governed by the existing SKIP_FONT path
#   CONFIGURE_APPLE_TERMINAL — set to 1 to import the Workspace profile in a
#                local interactive session. Never activated over SSH/CI.
#   SET_APPLE_TERMINAL_DEFAULT — set to 1, together with the preceding option,
#                to select that profile inside Terminal.app.
#   SKIP_SSH   — set to 1 to skip SSH key generation
#   SKIP_DOCKER — set to 1 to skip Docker Engine (Linux only)
#   SKIP_CONTAINER — set to 1 to skip Apple Container (macOS only)
#   CONTAINER_START — set to 1 to start Apple Container; default is installed,
#                configured, and stopped for on-demand laptop use
#   SKIP_LIBREOFFICE — set to 1 to skip LibreOffice (both platforms)
#   PRESERVE_CLI_DUPLICATES — set to 1 to keep alternate CLI installations
#   CONFIG_ADOPT — make the repository's configuration win over what is on
#                the host: `all`, or a colon-separated list of paths or
#                basenames. Files setup ships whole are replaced; in files it
#                merges into, its keys take its values and other keys stay.
#                `all` and AGENTS.md include the shared agent instructions.
#                Each changed file is first copied to
#                <path>.superseded.<timestamp>, never discarded.
#   UPDATE_SYSTEM — set to 1 to also apply system updates (Linux only): apt
#                full-upgrade, autoremove, snap, flatpak, uv. Off by default
#                because full-upgrade may remove packages.
#   UPDATE_FIRMWARE — set to 1 to also apply firmware updates. Off by default:
#                on a host with a TPM-sealed LUKS key this changes PCR 7 and the
#                next boot asks for the recovery key.
#   SKIP_VSCODE — set to 1 to skip Visual Studio Code (both platforms)
#   SKIP_GNOME_EXTENSIONS — set to 1 to skip the GNOME Shell extension manager.
#                It is installed only where GNOME Shell itself is present.
#   SKIP_FLATPAK — set to 1 to skip Flatpak and the Flathub remote (Linux only)
#   INSTALL_RECOMMENDS — set to 0 to install apt packages without their
#                recommendations (Linux only)
#   SKIP_FLATPAK_DESKTOP — set to 1 to add Flathub without the GNOME Software
#                plugin, for a host with no desktop store
#   SKIP_CLAUDE_DESKTOP — set to 1 to skip the Claude Desktop app (Linux only)
#   SKIP_CODEX_APP — set to 1 to skip the Codex app (Linux only)
#   SKIP_CHROME — set to 1 to skip Google Chrome, which the browser tools drive
#   SKIP_HEADLESS_CREDENTIALS — set to 1 to skip the check that credentials are
#                reachable without a GUI session (macOS only)
#   SKIP_REMOTE_AUDIT — macOS only: skip the read-only Remote Login, FileVault,
#                firewall, authorized-key, and power-policy report
#   SKIP_COMPLETIONS — macOS only: skip Homebrew/generated shell completions
#   SSH_KEY_PASSPHRASE — set to "none" for a passphrase-less Linux key
#   REPO_ARCHIVE_URL — override the streamed payload archive URL
#   REPO_URL — use a temporary git clone instead (requires git up front)
#   FORCE_COLOR — set to 1 to force colored output even when not a TTY

set -euo pipefail

setup_usage() {
  cat <<'USAGE'
Usage: bash setup.sh [host | plan | agents [OPTIONS]]

  (no command)  Provision the host, verify it, then synchronize coding agents.
  host          Provision and verify the host only.
  plan          List what a run would install, upgrade, remove, or register, changing nothing.
  agents        Synchronize instructions, skills, MCP servers, and plugins without provisioning.
  --help        Show this help without changing the host.

Set PRESERVE_CLI_DUPLICATES=1 to keep existing alternate CLI installations.
Set CONFIG_ADOPT=all to make the repository's configuration replace the host's,
keeping each previous file as <path>.superseded.<timestamp>.

Agent options: --dry-run, --update, --only instructions|skills|mcp|plugins|verify,
               --prune-skills, --prune-plugin-cache, --prune-duplicate-mcp.
Run bash setup.sh agents --help for details. Dry-run applies to agents only.
USAGE
}

SETUP_SCOPE=all
case "${1:-}" in
  agents|host|plan) SETUP_SCOPE=$1; shift ;;
  -h|--help) setup_usage; exit 0 ;;
  '') ;;
  *) printf 'workspace-setup: unknown command: %s\n' "$1" >&2; setup_usage >&2; exit 2 ;;
esac
if [[ "$SETUP_SCOPE" != agents && $# != 0 ]]; then
  printf 'workspace-setup: unexpected argument: %s\n' "$1" >&2
  setup_usage >&2
  exit 2
fi

# ── Resolve the repo directory ────────────────────────────────────────────
# When run via curl|bash, this script is piped to bash on stdin, so $0 is
# "bash" and BASH_SOURCE is empty. We need to fetch the temporary payload in
# that case. When run from a clone, $0 is the path to setup.sh inside the repo.

repo_dir() {
  # From the script's location when run from a clone.
  [[ -n "${REPO_DIR:-}" ]] || REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
  printf '%s\n' "$REPO_DIR"
}

# _setup_fetch <url> <destination> — retrieve the payload archive.
#
# curl is not a given: on Ubuntu it is Priority: optional while wget
# is Priority: standard, and this runs before the stage that installs curl.
# Either tool works. macOS uses curl, which it ships; wget arrives only with
# Homebrew, which this script is here to install.
_setup_fetch() {
  local url="$1" dest="$2" path
  # A file:// URL is a local path. Copying it directly keeps a documented
  # REPO_ARCHIVE_URL override behaving the same way on every host: curl reads
  # that scheme and wget does not.
  path=${url#file://}
  if [[ "$url" != "$path" && "$path" == /* ]]; then
    cp -- "$path" "$dest"
    return
  fi
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$dest" < /dev/null
    return
  fi
  if command -v wget >/dev/null 2>&1; then
    # wget leaves an empty file behind when the transfer fails, which would
    # otherwise be unpacked as a truncated archive.
    if wget -q -O "$dest" "$url" < /dev/null; then
      return 0
    fi
    rm -f -- "$dest"
    return 1
  fi
  printf 'workspace-setup: neither curl nor wget is available to fetch the payload\n' >&2
  printf '  install one first, e.g. sudo apt-get install -y curl\n' >&2
  return 1
}

# ── Bootstrap from a piped one-liner ─────────────────────────────────────
# If BASH_SOURCE is empty (the script was piped in), fetch a source archive
# into a temporary directory. This deliberately does not require git: a
# download tool and tar are present on supported macOS and Ubuntu
# hosts. The payload is removed on every exit; configuration is copied out as
# regular files.
if [[ -z "${BASH_SOURCE[0]:-}" ]] || [[ ! -f "$(dirname "${BASH_SOURCE[0]:-$0}")/lib/log.sh" ]]; then
  _setup_tmp_base=${TMPDIR:-/tmp}
  _setup_tmp_base=${_setup_tmp_base%/}
  _setup_payload_root=$(mktemp -d "${_setup_tmp_base}/workspace-setup.XXXXXX") || {
    printf 'workspace-setup: could not create a temporary directory\n' >&2
    exit 1
  }
  REPO_DIR="${_setup_payload_root}/payload"
  mkdir -p "${REPO_DIR}"

  _setup_cleanup() {
    # The guard keeps an unexpectedly empty or changed variable from turning
    # cleanup into a broad deletion.
    case "${_setup_payload_root:-}" in
      "${_setup_tmp_base}"/workspace-setup.*) rm -rf -- "${_setup_payload_root}" ;;
    esac
  }
  trap '_setup_cleanup' EXIT
  trap 'exit 130' HUP INT TERM

  if [[ -n "${REPO_URL:-}" ]]; then
    if ! command -v git >/dev/null 2>&1; then
      printf 'workspace-setup: REPO_URL requires git; use REPO_ARCHIVE_URL on a host without git\n' >&2
      exit 1
    fi
    printf 'workspace-setup: fetching temporary payload from %s\n' "${REPO_URL}" >&2
    git clone --depth 1 "${REPO_URL}" "${REPO_DIR}" < /dev/null || {
      printf 'workspace-setup: could not clone payload\n' >&2
      exit 1
    }
  else
    REPO_ARCHIVE_URL="${REPO_ARCHIVE_URL:-https://github.com/mssaleh/workspace-setup/archive/refs/heads/main.tar.gz}"
    _setup_archive="${_setup_payload_root}/payload.tar.gz"
    printf 'workspace-setup: fetching temporary payload from %s\n' "${REPO_ARCHIVE_URL}" >&2
    _setup_fetch "${REPO_ARCHIVE_URL}" "${_setup_archive}" || {
      printf 'workspace-setup: could not download payload\n' >&2
      exit 1
    }
    tar -xzf "${_setup_archive}" -C "${REPO_DIR}" --strip-components=1 < /dev/null || {
      printf 'workspace-setup: could not unpack payload\n' >&2
      exit 1
    }
  fi
  cd "${REPO_DIR}"
fi
# Resolved once, as an absolute path, before anything changes directory.
REPO_DIR=$(repo_dir)
export REPO_DIR

# shellcheck disable=SC1091
. "$(repo_dir)/lib/log.sh"

# One EXIT handler from here on: name an interrupted stage, then remove a
# streamed payload.
setup_exit() {
  local status=$?
  if ((status != 0)) && [[ -n "${SETUP_STAGE:-}" ]]; then
    warn "$SETUP_STAGE failed"
  fi
  if declare -F _setup_cleanup >/dev/null; then
    _setup_cleanup
  fi
  exit "$status"
}
trap setup_exit EXIT

# Reject unsupported hosts before loading provisioning stages or agent workers.
# shellcheck disable=SC1091
. "$(repo_dir)/lib/os.sh"
detect_os

if [[ "$SETUP_SCOPE" == agents ]]; then
  "$BASH" "$REPO_DIR/scripts/sync_agents.sh" "$@" < /dev/null
  exit 0
fi

# ── Source library files ─────────────────────────────────────────────────
# shellcheck disable=SC1091
. "$(repo_dir)/lib/apt.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/lib/upstream.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/lib/manifest.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/lib/config.sh"

# ── Source stage scripts ─────────────────────────────────────────────────
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_bootstrap.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_packages.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_docker.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_groups.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_flatpak.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_update.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_dotfiles.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_toolchains.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_ssh.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_fonts_terminal.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_terminal_profile.sh"
# shellcheck disable=SC1091
. "$(repo_dir)/scripts/stage_postflight.sh"
. "$(repo_dir)/scripts/stage_apparmor.sh"
. "$(repo_dir)/scripts/stage_agents.sh"
. "$(repo_dir)/scripts/plan.sh"

# Keep macOS-only definitions out of Linux processes entirely. Besides making
# the current boundary explicit, this prevents a future top-level initializer
# in one of these files from silently changing Linux setup behavior.
source_macos_stages() {
  # shellcheck disable=SC1091
  . "$(repo_dir)/lib/macos.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_macos_bootstrap.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_macos_container_config.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_macos_cli.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_completions.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_macos_remote.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_macos_graphical.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_container.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_macos_update.sh"
  # shellcheck disable=SC1091
  . "$(repo_dir)/scripts/stage_macos_postflight.sh"
}

# A headless Linux host gets no desktop payload. Every control stays
# individually overridable.
apply_linux_host_profile() {
  HOST_PROFILE=${HOST_PROFILE:-workstation}
  case "$HOST_PROFILE" in
    workstation) ;;
    headless)
      SKIP_FONT=${SKIP_FONT:-1}
      SKIP_FLATPAK=${SKIP_FLATPAK:-1}
      SKIP_LIBREOFFICE=${SKIP_LIBREOFFICE:-1}
      SKIP_VSCODE=${SKIP_VSCODE:-1}
      SKIP_CLAUDE_DESKTOP=${SKIP_CLAUDE_DESKTOP:-1}
      SKIP_CODEX_APP=${SKIP_CODEX_APP:-1}
      SKIP_GNOME_EXTENSIONS=${SKIP_GNOME_EXTENSIONS:-1}
      # A server is reached over SSH; it has no use for a key of its own, and
      # generating one would stop an unattended run at the passphrase prompt.
      SKIP_SSH=${SKIP_SSH:-1}
      INSTALL_RECOMMENDS=${INSTALL_RECOMMENDS:-0}
      export SKIP_FONT SKIP_FLATPAK SKIP_LIBREOFFICE SKIP_VSCODE \
        SKIP_CLAUDE_DESKTOP SKIP_CODEX_APP SKIP_GNOME_EXTENSIONS \
        SKIP_SSH INSTALL_RECOMMENDS
      ;;
    *) fail "HOST_PROFILE must be 'workstation' or 'headless' (got '$HOST_PROFILE')" ;;
  esac
  export HOST_PROFILE
}

# ── Main ─────────────────────────────────────────────────────────────────
main() {
  if [[ "$SETUP_SCOPE" == all ]]; then
    (
      # sort | uniq -d needs one byte order; see scripts/sync_agents.sh.
      export LC_ALL=C
      REPO_DIR=$(repo_dir)
      MANIFEST_DIR=${MANIFEST_DIR:-$REPO_DIR/manifests}
      . "$REPO_DIR/lib/agents/log.sh"
      . "$REPO_DIR/lib/agents/manifest.sh"
      manifest_validate
    ) || fail "fix the agent manifests before provisioning the host"
  fi
  # Directories this run creates hold one user's configuration. Ubuntu's
  # usergroups umask of 002 would make them group-writable, which postflight
  # and zsh's compaudit then reject.
  umask 022

  setup_color bold; printf '\n╔══════════════════════════════════════════════════════════════╗\n'; setup_color reset
  setup_color bold; printf '║  workspace-setup — one-shot host provisioning (macOS/Linux) ║\n'; setup_color reset
  setup_color bold; printf '╚══════════════════════════════════════════════════════════════╝\n'; setup_color reset

  detect_pkgmgr
  if [[ "$OS_KIND" == macos ]]; then
    source_macos_stages
    detect_host_context
    apply_host_profile_policy
    info "OS=$OS_KIND  DISTRO=$DISTRO  PKGMGR=$PKGMGR  HOST_PROFILE=$HOST_PROFILE  SESSION=$SESSION_KIND"
  else
    apply_linux_host_profile
    info "OS=$OS_KIND  DISTRO=$DISTRO  PKGMGR=$PKGMGR  HOST_PROFILE=$HOST_PROFILE"
  fi

  if [[ "$SETUP_SCOPE" == plan ]]; then
    setup_plan
    plan_section "agents (bash setup.sh agents --dry-run)"
    "$BASH" "$REPO_DIR/scripts/sync_agents.sh" --dry-run < /dev/null
    return 0
  fi

  if [[ "$OS_KIND" == macos ]]; then
    stage "bootstrap: package manager + base tools" stage_macos_bootstrap
  else
    stage "bootstrap: package manager + base tools" stage_bootstrap
  fi
  # Homebrew may have been installed by the preceding stage. Resolve its real
  # prefix again before any package or executable probe.
  detect_pkgmgr
  if [[ "$OS_KIND" == macos ]]; then
    stage "update: Homebrew metadata" stage_macos_update
  fi
  stage "packages: cross-platform CLI toolbox"     stage_packages
  if [[ "$OS_KIND" == macos ]]; then
    stage "commands: macOS CLI links"               stage_macos_cli
  fi
  if [[ "$OS_KIND" == linux && -z "${SKIP_DOCKER:-}" ]]; then
    stage "docker: official Docker Engine (Linux)"    stage_docker
  fi
  if [[ "$OS_KIND" == linux ]]; then
    stage "groups: device access for the console user" stage_groups
  fi
  stage "toolchains: rustup + uv + agent CLIs"      stage_toolchains
  stage "configuration: converge regular files"    stage_dotfiles
  if [[ "$OS_KIND" == linux && -z "${SKIP_FLATPAK:-}" ]]; then
    stage "flatpak: runtime + Flathub remote"        stage_flatpak
  fi
  if [[ "$OS_KIND" == macos && -z "${SKIP_CONTAINER:-}" ]]; then
    stage "containers: Apple Container (macOS)"      stage_container
  fi
  if [[ "$OS_KIND" == macos && -z "${SKIP_COMPLETIONS:-}" ]]; then
    stage "completions: Homebrew + upstream CLIs"    stage_completions
  fi
  if [[ -z "${SKIP_SSH:-}" ]]; then
    stage "ssh: ed25519 keypair + permissions"     stage_ssh
  fi
  if [[ "$OS_KIND" == macos && -z "${SKIP_REMOTE_AUDIT:-}" ]]; then
    stage "remote readiness: read-only macOS audit" stage_macos_remote_audit
  fi
  if [[ "$OS_KIND" == macos ]]; then
    stage "applications: macOS workstation apps"  stage_macos_apps
    stage "fonts: Nerd Font"                       stage_macos_fonts
    stage "terminal: kitty application"            stage_macos_kitty
    # Keep Terminal behavior after application/font installation so its
    # effective-state check is the final graphical step.
    stage "terminal profile: platform behavior"    stage_macos_terminal_profile
  elif [[ -z "${SKIP_FONT:-}" ]]; then
    stage "fonts + terminal: Nerd Font, kitty"     stage_fonts_terminal
    # After the font stage, so the family it installs already exists when the
    # GNOME terminal is pointed at it.
    stage "terminal profile: GNOME parity with kitty" stage_terminal_profile
  fi

  if [[ "$OS_KIND" == linux && "${UPDATE_SYSTEM:-}" == 1 ]]; then
    stage "update: bring the host current"          stage_update
  fi
  if [[ "$OS_KIND" == linux ]]; then
    stage "apparmor: converge Edge profile"          stage_apparmor
  fi
  stage "browser: a Chrome for agent-browser"       agent_browser_ensure_browser
  stage "commands: select installed providers"      stage_command_providers

  if [[ "$OS_KIND" == macos ]]; then
    if ! stage "postflight: verify the converged host" stage_macos_postflight; then
      fail "postflight found an incomplete or conflicting setup; review the checks above"
    fi
  elif ! stage "postflight: verify the converged host" stage_postflight; then
    fail "postflight found an incomplete or conflicting setup; review the checks above"
  fi
  stage "commands: retire alternate installations" stage_reconcile_cli_providers

  if [[ "$SETUP_SCOPE" == all ]]; then
    stage "agents: skills, MCP servers, and plugins" stage_agents
  fi

  setup_color green; printf '\n✓ All stages complete.\n'; setup_color reset
  print_next_steps
}

# The manual steps this host still needs, and nothing when it needs none.
print_next_steps() {
  local steps="" name
  name=$(git config --global user.name 2>/dev/null || true)
  if [[ -z "$name" || "$name" == "Your Name" ]]; then
    steps="${steps}  - set your git identity: git config --global user.name \"…\"; git config --global user.email \"…\"
"
  fi
  if command -v gh >/dev/null 2>&1 && ! gh auth token >/dev/null 2>&1; then
    steps="${steps}  - authenticate with GitHub: gh auth login
"
  fi
  if ((${CONFIG_INSTALLED_COUNT:-0} + ${CONFIG_UPGRADED_COUNT:-0} + ${CONFIG_MERGED_COUNT:-0} > 0)); then
    steps="${steps}  - start a new shell to load the updated configuration: exec \"\$SHELL\" -l
"
  fi
  [[ -n "$steps" ]] || return 0
  printf '\nNext steps:\n%s' "$steps"
}

main "$@"
