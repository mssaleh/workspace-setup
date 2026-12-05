#!/usr/bin/env bash
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
. "$TEST_ROOT/tests/helpers.sh"

# macOS shell integration uses native Homebrew and zsh with fixture commands.
# Linux postflight is covered by test_linux_postflight.sh.
macos_tools_available \
  || test_skip 'needs macOS, Homebrew and zsh; see test_linux_postflight.sh for Linux checks'

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/postflight-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT

REPO_DIR=$TEST_ROOT
HOME="$TEST_TMP/home"
USER='test'
OS_KIND=macos
DISTRO=macos
PKGMGR=brew
BREW_BIN=$(command -v brew)
BREW_PREFIX="$TEST_TMP/providers"
SKIP_FONT=1
SKIP_CONTAINER=1
SKIP_DOCKER=1
SKIP_SSH=1
SKIP_COMPLETIONS=1
export REPO_DIR HOME USER OS_KIND DISTRO PKGMGR BREW_BIN BREW_PREFIX
export SKIP_FONT SKIP_CONTAINER SKIP_DOCKER SKIP_SSH SKIP_COMPLETIONS
mkdir -p "$HOME/.local/bin" "$HOME/.cargo/bin" "$HOME/.config/uv"
PATH="$HOME/.local/bin:$HOME/.npm/packages/bin:$PATH"
export PATH

repo_dir() { printf '%s\n' "$REPO_DIR"; }
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/os.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/macos.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/manifest.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/config.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_dotfiles.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_container_config.sh"
# stage_macos_cli links through the shared ensure_cli_symlink helper, so the
# fixture loads the same files setup.sh does.
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_fonts_terminal.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_cli.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_completions.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_ssh.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_postflight.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_postflight.sh"

# Keep this focused on the unified checks rather than the host's package list,
# so every command a check resolves comes from this fixture: delta is the pager
# and diff filter ~/.gitconfig names.
PACKAGES_BREW=()
PACKAGES_BREW_CLI_CASK=()
fixture_tmux_installed=0
pkg_installed() {
  if [[ "$1" == tmux ]]; then
    [[ "$fixture_tmux_installed" == 1 ]]
  else
    "$BREW_BIN" list --formula "$1" >/dev/null 2>&1
  fi
}
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
fixture_tmux_installed=1 postflight_legacy_tmux >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
postflight_legacy_tmux >/dev/null
[[ "$POSTFLIGHT_PASSES" == 1 && "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
mkdir -p "$HOME/.opencode/bin"
printf '#!/bin/sh\nexit 0\n' > "$HOME/.opencode/bin/opencode"
chmod +x "$HOME/.opencode/bin/opencode"
ln -s "$HOME/.opencode/bin/opencode" "$HOME/.local/bin/opencode"
for command_name in uv uvx claude codex copilot agy ruff pre-commit delta; do
  printf '%s\n' '#!/bin/sh' 'exit 0' > "$HOME/.local/bin/$command_name"
  chmod +x "$HOME/.local/bin/$command_name"
done
for command_name in gh kubectl gddy bun bunx yazi ya "${BREW_CLI_COMMANDS[@]}"; do
  printf '%s\n' '#!/bin/sh' 'printf "cli 1.0.0\n"' > "$HOME/.local/bin/$command_name"
  chmod +x "$HOME/.local/bin/$command_name"
done
printf '%s\n' '#!/bin/sh' 'case "$1" in gain) printf "Usage: rtk gain [OPTIONS]\n" ;; *) printf "rtk 1.0.0\n" ;; esac' \
  > "$HOME/.local/bin/rtk"
chmod +x "$HOME/.local/bin/rtk"
printf '%s\n' '#!/bin/sh' 'printf "aws-cli/2.0.0\n"' > "$HOME/.local/bin/aws"
chmod +x "$HOME/.local/bin/aws"
mkdir -p "$HOME/.npm/packages/bin"
cp "$HOME/.local/bin/gddy" "$HOME/.npm/packages/bin/cf"
mkdir -p "$HOME/.local/share/google-cloud-sdk/bin"
cp "$HOME/.local/bin/gddy" "$HOME/.local/share/google-cloud-sdk/bin/gcloud"
ln -s "$HOME/.local/share/google-cloud-sdk/bin/gcloud" "$HOME/.local/bin/gcloud"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$HOME/.cargo/bin/rustup"
chmod +x "$HOME/.cargo/bin/rustup"
# shellcheck disable=SC2016 # literal content for the fixture's future shell
printf '%s\n' 'export PATH="$HOME/.cargo/bin:$PATH"' > "$HOME/.cargo/env"
printf '%s\n' '{}' > "$HOME/.config/uv/uv-receipt.json"
mkdir -p "$BREW_PREFIX/bin" "$BREW_PREFIX/opt/node@${NODE_MAJOR}/bin" "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin" \
  "$BREW_PREFIX/opt/python@$PYTHON_MINOR/libexec/bin"
for command_name in "${BREW_CLI_COMMANDS[@]}"; do
  cp "$HOME/.local/bin/$command_name" "$BREW_PREFIX/bin/$command_name"
  rm "$HOME/.local/bin/$command_name"
  ln -s "$BREW_PREFIX/bin/$command_name" "$HOME/.local/bin/$command_name"
done
# agent-browser's formula, reporting a Chrome it can drive.
printf '%s\n' '#!/bin/sh' \
  'case "$1" in doctor) printf "{\"checks\":[{\"id\":\"chrome.installed\",\"status\":\"pass\"}]}\n" ;; *) printf "agent-browser 1.0.0\n" ;; esac' \
  > "$BREW_PREFIX/bin/agent-browser"
chmod +x "$BREW_PREFIX/bin/agent-browser"
printf '#!/bin/sh\nprintf "v%s.0.0\\n"\n' "$NODE_MAJOR" > "$BREW_PREFIX/opt/node@${NODE_MAJOR}/bin/node"
chmod +x "$BREW_PREFIX/opt/node@${NODE_MAJOR}/bin/node"
printf '#!/bin/sh\nprintf "Python %s.10\\n"\n' "$PYTHON_MINOR" > "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin/python$PYTHON_MINOR"
chmod +x "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin/python$PYTHON_MINOR"
ln -s "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin/python$PYTHON_MINOR" "$HOME/.local/bin/python3"
for command_name in python python3; do
  ln -s "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin/python$PYTHON_MINOR" \
    "$BREW_PREFIX/opt/python@$PYTHON_MINOR/libexec/bin/$command_name"
done
# The end-to-end fixture has no real terminal database under its isolated HOME.
# A focused test exercises installation and TERMINFO isolation directly.
infocmp() { [[ "${1:-}" == xterm-kitty ]]; }
# A correctly provisioned Mac keeps Claude Code's credentials in its file store,
# because the login Keychain cannot serve them to an ssh session.
mkdir -p "$HOME/.claude"
printf '%s\n' '{"claudeAiOauth":{}}' > "$HOME/.claude/.credentials.json"
chmod 600 "$HOME/.claude/.credentials.json"

# Directory Services may be unavailable for a synthetic/remote identity. The
# postflight must then inspect SHELL instead of allowing pipefail to abort it.
dscl() { return 56; }

stage_dotfiles
stage_macos_cli
stage_macos_postflight
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1

# A user profile can put another Python ahead of the declared provider after
# .bashrc succeeds; postflight must inspect the final login-shell environment.
mkdir -p "$TEST_TMP/other-python"
printf '#!/bin/sh\nprintf "Python 3.15.2\\n"\n' > "$TEST_TMP/other-python/python3"
chmod +x "$TEST_TMP/other-python/python3"
printf '\nexport PATH="%s:$PATH"\n' "$TEST_TMP/other-python" >> "$HOME/.bash_profile"
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
postflight_macos_cli_paths > "$TEST_TMP/login-conflict" 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
grep -Fq 'Python login PATH winner is wrong' "$TEST_TMP/login-conflict"

printf 'postflight tests: ok\n'
