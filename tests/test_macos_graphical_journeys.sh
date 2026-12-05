#!/usr/bin/env bash
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
. "$TEST_ROOT/tests/helpers.sh"
# postflight_macos_cli_paths resolves commands through a real /bin/zsh; a host
# without one skips only those checks.
has_zsh=0
[[ ! -x /bin/zsh ]] || has_zsh=1
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/macos-graphical-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT
HOME="$TEST_TMP/home"
OS_KIND=macos
BREW_BIN=false
HOST_PROFILE=workstation
SESSION_KIND=ssh
export HOME OS_KIND HOST_PROFILE SESSION_KIND
mkdir -p "$HOME"

# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/os.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/macos.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/manifest.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_packages.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_fonts_terminal.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_terminal_profile.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_postflight.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_graphical.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_postflight.sh"

fail_test() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
calls="$TEST_TMP/calls"
: > "$calls"

# A directly installed VS Code app receives user-local command links without
# touching /usr/local/bin. An existing user command remains authoritative.
VSCODE_APP_BIN="$TEST_TMP/Visual Studio Code.app/Contents/Resources/app/bin"
export VSCODE_APP_BIN
mkdir -p "$VSCODE_APP_BIN"
printf '#!/bin/sh\n' > "$VSCODE_APP_BIN/code"
printf '#!/bin/sh\n' > "$VSCODE_APP_BIN/code-tunnel"
chmod +x "$VSCODE_APP_BIN/code" "$VSCODE_APP_BIN/code-tunnel"
ensure_vscode_cli_links >/dev/null
[[ -L "$HOME/.local/bin/code" && "$HOME/.local/bin/code" -ef "$VSCODE_APP_BIN/code" ]] || exit 1
[[ -L "$HOME/.local/bin/code-tunnel" && "$HOME/.local/bin/code-tunnel" -ef "$VSCODE_APP_BIN/code-tunnel" ]] || exit 1

# Postflight uses the same artifact boundary: code must resolve to the app's
# launcher, while a distribution that does not ship code-tunnel remains valid.
# shellcheck disable=SC2016 # literal startup-file content for the child shell
printf '%s\n' 'export PATH="$HOME/.local/bin:$PATH"' > "$HOME/.bashrc"
# shellcheck disable=SC2016 # literal startup-file content for the child shell
printf '%s\n' 'export PATH="$HOME/.local/bin:$PATH"' > "$HOME/.zshenv"
: > "$HOME/.zprofile"
BREW_PREFIX="$TEST_TMP/brew"
export BREW_PREFIX
pkg_installed() { return 1; }
chmod -x "$VSCODE_APP_BIN/code-tunnel"
if ((has_zsh)); then
  POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
  postflight_macos_cli_paths >/dev/null
  [[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 1 ]] || exit 1
fi
chmod +x "$VSCODE_APP_BIN/code-tunnel"

rm "$HOME/.local/bin/code"
printf '# user code wrapper\n' > "$HOME/.local/bin/code"
ensure_vscode_cli_links >/dev/null 2>&1
[[ "$(cat "$HOME/.local/bin/code")" == '# user code wrapper' ]] || exit 1
printf '. %q\n' "$TEST_ROOT/dotfiles/config/shell/workspace-setup-path.sh" >> "$HOME/.bashrc"
stage_command_providers
if ((has_zsh)); then
  POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
  postflight_macos_cli_paths >/dev/null
  [[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 2 ]] || exit 1
fi

# A VS Code build without the optional tunnel launcher is still a complete app
# provider and must not make the graphical stage fail.
chmod -x "$VSCODE_APP_BIN/code-tunnel"
ensure_vscode_cli_links >/dev/null
chmod +x "$VSCODE_APP_BIN/code-tunnel"

# Replace mutation points with recorders; the stage selection itself remains
# real. A workstation provisioned through SSH must install its applications.
install_macos_app() { printf 'app:%s\n' "$1" >> "$calls"; }
ensure_vscode_cli_links() { printf 'vscode-links\n' >> "$calls"; }
stage_macos_apps >/dev/null
grep -Fxq 'app:visual-studio-code' "$calls"
grep -Fxq 'app:maccy' "$calls"
grep -Fxq 'app:libreoffice' "$calls"
grep -Fxq 'app:google-chrome' "$calls"
grep -Fxq 'vscode-links' "$calls"
if grep -Fq 'font-jetbrains-mono-nerd-font' "$calls"; then
  fail_test 'application stage still owns the Nerd Font cask'
fi
if grep -Eq 'app:(chatgpt|claude)$' "$calls"; then
  fail_test 'optional desktop agents were installed without an explicit request'
fi

# Chrome has its own skip control, like the other default applications.
: > "$calls"
SKIP_CHROME=1 stage_macos_apps >/dev/null
if grep -Fxq 'app:google-chrome' "$calls"; then
  fail_test 'SKIP_CHROME=1 still installed Google Chrome'
fi

# Explicit optional applications are exact and independently selectable.
: > "$calls"
INSTALL_CHATGPT_APP=1 INSTALL_CLAUDE_DESKTOP=1 stage_macos_apps >/dev/null
grep -Fxq 'app:chatgpt' "$calls"
grep -Fxq 'app:claude' "$calls"

# A headless profile installs no GUI app even in a local session.
: > "$calls"
HOST_PROFILE=headless SESSION_KIND=local stage_macos_apps >/dev/null
[[ ! -s "$calls" ]] || fail_test 'headless host profile installed workstation applications'

# Terminal activation is positive opt-in and local-session-only.
# Defense in depth: even a direct caller cannot bypass the session guard.
if (SESSION_KIND=ssh install_terminal_profile_if_missing) >/dev/null 2>&1; then
  fail_test 'Terminal import helper accepted an SSH session'
fi

install_terminal_profile_if_missing() { printf 'terminal-import\n' >> "$calls"; }
set_apple_terminal_profile_default() { printf 'terminal-default\n' >> "$calls"; }

: > "$calls"
HOST_PROFILE=workstation SESSION_KIND=ssh CONFIGURE_APPLE_TERMINAL=1 \
  stage_macos_terminal_profile >/dev/null 2>&1
[[ ! -s "$calls" ]] || fail_test 'SSH session activated Terminal.app'

: > "$calls"
HOST_PROFILE=workstation SESSION_KIND=noninteractive CONFIGURE_APPLE_TERMINAL=1 \
  stage_macos_terminal_profile >/dev/null 2>&1
[[ ! -s "$calls" ]] || fail_test 'noninteractive session activated Terminal.app'

: > "$calls"
HOST_PROFILE=workstation SESSION_KIND=local CONFIGURE_APPLE_TERMINAL='' \
  stage_macos_terminal_profile >/dev/null
[[ ! -s "$calls" ]] || fail_test 'Terminal profile was imported without opt-in'

: > "$calls"
HOST_PROFILE=workstation SESSION_KIND=local CONFIGURE_APPLE_TERMINAL=1 \
  SET_APPLE_TERMINAL_DEFAULT='' stage_macos_terminal_profile >/dev/null
[[ "$(cat "$calls")" == 'terminal-import' ]] || exit 1

: > "$calls"
HOST_PROFILE=workstation SESSION_KIND=local CONFIGURE_APPLE_TERMINAL=1 \
  SET_APPLE_TERMINAL_DEFAULT=1 stage_macos_terminal_profile >/dev/null
[[ "$(cat "$calls")" == $'terminal-import\nterminal-default' ]] || exit 1

# Postflight reads Terminal's effective domain rather than trusting the import
# call. Remote deferral is informational; a failed local import is actionable.
defaults() {
  case "$*" in
    "read com.apple.Terminal Window Settings")
      [[ "${TERMINAL_PROFILE_PRESENT:-}" == 1 ]] \
        && printf '%s\n' '{' '    "Workspace" = {' '    };' '}'
      ;;
    "read com.apple.Terminal Default Window Settings"|\
    "read com.apple.Terminal Startup Window Settings")
      [[ "${TERMINAL_DEFAULT_PRESENT:-}" == 1 ]] && printf '%s\n' 'Workspace'
      ;;
    *) return 1 ;;
  esac
}

POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
HOST_PROFILE=workstation SESSION_KIND=ssh CONFIGURE_APPLE_TERMINAL=1 \
  TERMINAL_PROFILE_PRESENT='' postflight_macos_terminal_profile >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1

POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
HOST_PROFILE=workstation SESSION_KIND=local CONFIGURE_APPLE_TERMINAL=1 \
  TERMINAL_PROFILE_PRESENT='' postflight_macos_terminal_profile >/dev/null 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1

POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
HOST_PROFILE=workstation SESSION_KIND=local CONFIGURE_APPLE_TERMINAL=1 \
  SET_APPLE_TERMINAL_DEFAULT=1 TERMINAL_PROFILE_PRESENT=1 \
  TERMINAL_DEFAULT_PRESENT=1 postflight_macos_terminal_profile >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 2 ]] || exit 1

# A Kitty opt-out, alone or through SKIP_MACOS_APPS, suppresses only the shared
# verifier's Kitty block, then restores SKIP_FONT for the later macOS checks.
upstream_skip_font_seen=''
postflight_upstream_tools() { upstream_skip_font_seen=${SKIP_FONT:-}; }
unset SKIP_FONT
for opt_out in SKIP_KITTY SKIP_MACOS_APPS; do
  upstream_skip_font_seen=''
  (
    export "$opt_out=1"
    postflight_macos_upstream_tools
    [[ "$upstream_skip_font_seen" == 1 && -z "${SKIP_FONT+x}" ]] || exit 1
  ) || fail_test "$opt_out did not skip only Kitty's upstream check"
  (
    export "$opt_out=1"
    install_kitty_upstream() { exit 1; }
    stage_macos_kitty >/dev/null
  ) || fail_test "$opt_out did not skip the Kitty application"
done

((has_zsh)) || printf 'SKIP: the login-shell PATH checks (needs /bin/zsh)\n'
printf 'macOS graphical journey tests: ok\n'
