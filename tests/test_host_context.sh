#!/usr/bin/env bash
# shellcheck disable=SC2030,SC2031 # each context scenario is intentionally isolated
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/os.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/macos.sh"

fail_test() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

# A remote invocation changes what may be activated, never the host's role.
(
  unset HOST_PROFILE SETUP_SESSION_KIND SSH_TTY CI
  SSH_CONNECTION='client 123 server 22'
  detect_host_context
  [[ "$HOST_PROFILE" == workstation ]] || exit 1
  [[ "$SESSION_KIND" == ssh ]] || exit 1
  host_is_workstation
  ! session_allows_gui_activation
) || fail_test 'SSH provisioning did not preserve workstation role and suppress GUI activation'

# Headless is an explicit installation profile and remains headless locally.
(
  HOST_PROFILE=headless
  SETUP_SESSION_KIND=local
  unset SSH_CONNECTION SSH_TTY CI
  detect_host_context
  [[ "$HOST_PROFILE" == headless ]] || exit 1
  [[ "$SESSION_KIND" == local ]] || exit 1
  ! host_is_workstation
  session_allows_gui_activation
) || fail_test 'explicit headless host profile was not preserved'

# `curl | bash` at a local terminal: the script arrives on a pipe, while output
# goes to the terminal. script(1) provides that terminal; util-linux and BSD
# spell it differently, and BSD echoes the closed stdin as ^D.
# One line: util-linux runs the command through /bin/sh, which has no $'\n' quoting.
probe=$(cat <<'PROBE'
. "$1/lib/log.sh"; . "$1/lib/os.sh"; . "$1/lib/macos.sh"; exec < /dev/null; detect_host_context; printf 'kind=%s\n' "$SESSION_KIND"
PROBE
)
probe_command=(env -u SSH_CONNECTION -u SSH_TTY -u CI -u SETUP_SESSION_KIND bash -c "$probe" bash "$TEST_ROOT")
if script --version >/dev/null 2>&1; then
  kind=$(script -qec "$(printf '%q ' "${probe_command[@]}")" /dev/null < /dev/null)
else
  kind=$(script -q /dev/null "${probe_command[@]}" < /dev/null)
fi
kind=$(printf '%s\n' "$kind" | tr -d '\r' | sed -n 's/.*kind=//p')
[[ "$kind" == local ]] || fail_test "a local run reading its script from a pipe was classed as ${kind:-nothing}"

# Noninteractive execution is conservative even when it is not SSH.
(
  unset HOST_PROFILE SSH_CONNECTION SSH_TTY CI
  SETUP_SESSION_KIND=noninteractive
  detect_host_context
  [[ "$HOST_PROFILE" == workstation ]] || exit 1
  [[ "$SESSION_KIND" == noninteractive ]] || exit 1
  ! session_allows_gui_activation
) || fail_test 'noninteractive execution permits GUI activation'

# An override cannot relabel a proven SSH or CI run as local and thereby make
# GUI activation possible.
(
  HOST_PROFILE=workstation
  SSH_CONNECTION='client 123 server 22'
  SETUP_SESSION_KIND=local
  unset SSH_TTY CI
  detect_host_context
  [[ "$SESSION_KIND" == ssh ]] || exit 1
  ! session_allows_gui_activation
) || fail_test 'SETUP_SESSION_KIND bypassed SSH session evidence'
(
  HOST_PROFILE=workstation
  CI=1
  SETUP_SESSION_KIND=local
  unset SSH_CONNECTION SSH_TTY
  detect_host_context
  [[ "$SESSION_KIND" == noninteractive ]] || exit 1
  ! session_allows_gui_activation
) || fail_test 'SETUP_SESSION_KIND bypassed CI session evidence'

# As from a local terminal: SSH or CI evidence decides the session kind before
# SETUP_SESSION_KIND is read, which would hide an invalid value.
if (unset SSH_CONNECTION SSH_TTY CI; HOST_PROFILE=server SETUP_SESSION_KIND=local detect_host_context) >/dev/null 2>&1; then
  fail_test 'an unknown host profile was accepted'
fi
if (unset SSH_CONNECTION SSH_TTY CI; HOST_PROFILE=workstation SETUP_SESSION_KIND=desktop detect_host_context) >/dev/null 2>&1; then
  fail_test 'an unknown session kind was accepted'
fi

# A macOS headless role maps only to macOS graphical controls.
(
  OS_KIND=macos
  HOST_PROFILE=headless
  unset SKIP_FONT SKIP_LIBREOFFICE SKIP_VSCODE SKIP_MACOS_APPS \
    SKIP_NERD_FONT SKIP_KITTY SKIP_TERMINAL_PROFILE
  apply_host_profile_policy
  [[ "$SKIP_FONT" == 1 && "$SKIP_LIBREOFFICE" == 1 && "$SKIP_VSCODE" == 1 ]] || exit 1
  [[ "$SKIP_MACOS_APPS" == 1 && "$SKIP_NERD_FONT" == 1 && "$SKIP_KITTY" == 1 ]] || exit 1
  [[ "$SKIP_TERMINAL_PROFILE" == 1 ]] || exit 1
) || fail_test 'macOS headless host policy did not set its exact graphical controls'

# A sudo login retains the invoking identity in SUDO_USER.
# shellcheck disable=SC2034 # stage_groups reads the context variables
for identity in qa root; do
  (
    # shellcheck disable=SC1091
    . "$TEST_ROOT/scripts/stage_groups.sh"
    OS_KIND=linux
    WORKSTATION_GROUPS=(dialout)
    SUDO_USER=root
    [[ "$identity" == root ]] && SUDO_USER=qa
    state_dir=$(mktemp -d)
    trap 'rm -rf "$state_dir"' EXIT
    id() {
      case "$*" in
        -un) printf '%s\n' "$identity" ;;
        '-nG qa') printf 'qa\n' ;;
        *) return 1 ;;
      esac
    }
    getent() {
      [[ "$*" == 'group dialout' ]] || return 1
      printf 'dialout:x:20:%s\n' "$(cat "$state_dir/member" 2>/dev/null || true)"
    }
    sudo() {
      [[ "$*" == 'usermod -aG dialout qa' ]] || return 1
      printf 'qa\n' > "$state_dir/member"
    }
    stage_groups
    [[ "$(cat "$state_dir/member")" == qa ]] || exit 1
  ) || fail_test "device groups did not select qa from effective identity $identity"
done

# Membership that could not be granted fails the stage.
(
  # shellcheck disable=SC1091
  . "$TEST_ROOT/scripts/stage_groups.sh"
  OS_KIND=linux
  WORKSTATION_GROUPS=(dialout)
  id() { case "$*" in -un) printf 'qa\n' ;; '-nG qa') printf 'qa\n' ;; *) return 1 ;; esac; }
  getent() { [[ "$*" == 'group dialout' ]] && printf 'dialout:x:20:\n'; }
  sudo() { return 1; }
  if stage_groups >/dev/null 2>&1; then exit 1; fi
) || fail_test 'a failed group grant left the groups stage successful'

# Selecting either the login shell or terminal emulator is outside setup's
# authority. Keep the invariant executable rather than relying on comments.
if grep -rEq '\bchsh\b|xdg-terminal-exec[[:space:]]+set|launchctl[[:space:]]+config[[:space:]]+user[[:space:]]+path|/gnubin' \
    "$TEST_ROOT/setup.sh" "$TEST_ROOT/lib" "$TEST_ROOT/scripts"; then
  fail_test 'setup contains a login-shell or terminal-default mutation'
fi

printf 'host context tests: ok\n'
