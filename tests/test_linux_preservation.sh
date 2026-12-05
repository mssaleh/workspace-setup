#!/usr/bin/env bash
# Pin the Linux orchestration contract while macOS-specific stages evolve.
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/linux-preservation-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT
fixture="$TEST_TMP/fixture"
calls="$TEST_TMP/calls"
mkdir -p "$fixture/lib" "$fixture/scripts" "$TEST_TMP/home"
mkdir -p "$fixture/lib/agents"
cp "$TEST_ROOT/lib/agents/log.sh" "$TEST_ROOT/lib/agents/manifest.sh" "$TEST_ROOT/lib/agents/paths.sh" "$fixture/lib/agents/"
cp -R "$TEST_ROOT/manifests" "$fixture/"

fail_test() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

# setup.sh is executed unchanged, but every provider/mutation stage is replaced
# with a recorder. Every macOS-only file — lib/macos.sh and the stage modules
# source_macos_stages loads — is absent from the fixture on purpose: a Linux
# run that reaches for one fails before it can record anything.
cat > "$fixture/lib/log.sh" <<'STUB'
setup_color() { :; }
info() { :; }
ok() { :; }
warn() { :; }
fail() { printf '%s\n' "$*" >&2; exit 1; }
stage() {
  printf '%s\n' "$2" >> "$LINUX_PRESERVATION_CALLS"
  "$2"
}
STUB
cat > "$fixture/lib/os.sh" <<'STUB'
detect_os() { OS_KIND=linux; DISTRO=ubuntu; export OS_KIND DISTRO; }
detect_pkgmgr() { PKGMGR=apt; export PKGMGR; }
STUB
: > "$fixture/lib/apt.sh"
: > "$fixture/lib/upstream.sh"
: > "$fixture/lib/manifest.sh"
: > "$fixture/lib/config.sh"

for stage_name in bootstrap packages docker groups flatpak update dotfiles \
    toolchains ssh fonts_terminal terminal_profile container apparmor postflight agents; do
  function_name="stage_${stage_name}"
  printf '%s() { :; }\n' "$function_name" > "$fixture/scripts/$function_name.sh"
done

# Records the umask the stages run under and the recommendations policy.
# shellcheck disable=SC2016 # the expansions belong to the fixture stages
printf 'stage_bootstrap() { umask > "$LINUX_PRESERVATION_CALLS.umask"; }\n' \
  > "$fixture/scripts/stage_bootstrap.sh"
# shellcheck disable=SC2016
printf 'stage_packages() { printf "%%s\\n" "${INSTALL_RECOMMENDS:-1}" > "$LINUX_PRESERVATION_CALLS.recommends"; printf "%%s\\n" "${SKIP_CHROME:-}" > "$LINUX_PRESERVATION_CALLS.chrome"; }\n' \
  > "$fixture/scripts/stage_packages.sh"
printf 'stage_command_providers() { :; }\n' >> "$fixture/scripts/stage_packages.sh"
printf 'stage_reconcile_cli_providers() { :; }\n' >> "$fixture/scripts/stage_packages.sh"
printf 'agent_browser_ensure_browser() { :; }\n' >> "$fixture/scripts/stage_toolchains.sh"
printf 'setup_plan() { :; }\n' > "$fixture/scripts/plan.sh"

run_linux_setup() {
  : > "$calls"
  env -i HOME="$TEST_TMP/home" USER=test PATH="/usr/bin:/bin" \
    REPO_DIR="$fixture" LINUX_PRESERVATION_CALLS="$calls" "$@" \
    /bin/bash "$TEST_ROOT/setup.sh" >/dev/null
}

expected_default=$(cat <<'EXPECTED'
stage_bootstrap
stage_packages
stage_docker
stage_groups
stage_toolchains
stage_dotfiles
stage_flatpak
stage_ssh
stage_fonts_terminal
stage_terminal_profile
stage_apparmor
agent_browser_ensure_browser
stage_command_providers
stage_postflight
stage_reconcile_cli_providers
stage_agents
EXPECTED
)

(umask 002; run_linux_setup)
[[ "$(cat "$calls")" == "$expected_default" ]] \
  || fail_test "default Linux stage order changed: $(tr '\n' ' ' < "$calls")"
[[ "$(cat "$calls.umask")" == 0022 ]] \
  || fail_test "stages inherit the caller's umask $(cat "$calls.umask") instead of 0022"
[[ "$(cat "$calls.recommends")" == 1 ]] \
  || fail_test 'a workstation installs apt packages without their recommendations' 

cp -R "$fixture/manifests" "$TEST_TMP/bad-manifests"
printf 'invalid\n' >> "$TEST_TMP/bad-manifests/mcp.tsv"
if run_linux_setup MANIFEST_DIR="$TEST_TMP/bad-manifests" 2>/dev/null; then
  fail_test 'invalid agent manifests were accepted before host provisioning'
fi
[[ ! -s "$calls" ]] || fail_test 'invalid manifests allowed host mutations'

: > "$calls"
env -i HOME="$TEST_TMP/home" USER=test PATH="/usr/bin:/bin" \
  REPO_DIR="$fixture" LINUX_PRESERVATION_CALLS="$calls" \
  /bin/bash "$TEST_ROOT/setup.sh" host >/dev/null
[[ "$(cat "$calls")" == "$(grep -vx stage_agents <<< "$expected_default")" ]] \
  || fail_test 'host-only provisioning entered agent synchronization'

# A failing stage ends the run under set -e before stage() can report it; the
# EXIT handler names it and keeps the stage's status.
failing="$TEST_TMP/failing"
cp -R "$fixture" "$failing"
cp "$TEST_ROOT/lib/log.sh" "$failing/lib/log.sh"
printf 'stage_docker() { return 3; }\n' > "$failing/scripts/stage_docker.sh"
failing_status=0
env -i HOME="$TEST_TMP/home" USER=test PATH="/usr/bin:/bin" \
  REPO_DIR="$failing" LINUX_PRESERVATION_CALLS="$calls" \
  /bin/bash "$TEST_ROOT/setup.sh" host >/dev/null 2> "$TEST_TMP/failing.err" \
  || failing_status=$?
[[ "$failing_status" == 3 ]] \
  || fail_test "a failing stage exited with $failing_status instead of its own status"
grep -Fq 'docker: official Docker Engine (Linux) failed' "$TEST_TMP/failing.err" \
  || fail_test 'a failing stage ended the run without being named'

# The macOS session override and narrow graphical switches are inert on Linux.
run_linux_setup SETUP_SESSION_KIND=local \
  SKIP_NERD_FONT=1 SKIP_KITTY=1 SKIP_TERMINAL_PROFILE=1 SKIP_COMPLETIONS=1
[[ "$(cat "$calls")" == "$expected_default" ]] \
  || fail_test 'a macOS-only control changed the Linux stage journey'

# A headless Linux host drops the desktop stages and SSH key generation, and
# installs without recommendations.
run_linux_setup HOST_PROFILE=headless
[[ "$(cat "$calls")" == "$(grep -vxE 'stage_(flatpak|fonts_terminal|terminal_profile|ssh)' <<< "$expected_default")" ]] \
  || fail_test "HOST_PROFILE=headless changed more than the desktop and SSH stages: $(tr '\n' ' ' < "$calls")"
[[ "$(cat "$calls.recommends")" == 0 ]] \
  || fail_test 'HOST_PROFILE=headless installs apt recommendations' 
[[ -z "$(cat "$calls.chrome")" ]] || fail_test 'headless setup skips packaged Chrome by default'
run_linux_setup HOST_PROFILE=headless SKIP_CHROME=1
[[ "$(cat "$calls.chrome")" == 1 ]] || fail_test 'headless setup overrides the Chrome opt-out'
if run_linux_setup HOST_PROFILE=server 2>/dev/null; then
  fail_test 'an unknown HOST_PROFILE was accepted on Linux'
fi

run_linux_setup SKIP_FONT=1
if grep -Eq '^stage_(fonts_terminal|terminal_profile)$' "$calls"; then
  fail_test 'SKIP_FONT no longer gates both established Linux graphical stages'
fi

run_linux_setup UPDATE_SYSTEM=1
update_line=$(grep -n '^stage_update$' "$calls" | cut -d: -f1)
postflight_line=$(grep -n '^stage_postflight$' "$calls" | cut -d: -f1)
[[ -n "$update_line" && "$update_line" -lt "$postflight_line" ]] \
  || fail_test 'UPDATE_SYSTEM no longer runs the Linux update before postflight'

# Provider preservation is asserted here as a second line of defense in
# addition to test_provider_manifest.sh: a macOS inventory change must not
# retire a Linux upstream provider.
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/os.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/macos.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/manifest.sh"
[[ " ${PACKAGES_APT[*]} " == *' xsel '* ]] \
  || fail_test 'xsel disappeared from the Linux apt inventory'

# The policy helper itself has an OS guard, so an accidental future direct call
# cannot translate a macOS headless profile into Linux SKIP_* variables.
unset SKIP_FONT SKIP_LIBREOFFICE SKIP_VSCODE SKIP_MACOS_APPS \
  SKIP_NERD_FONT SKIP_KITTY SKIP_TERMINAL_PROFILE
OS_KIND=linux
# shellcheck disable=SC2034 # consumed dynamically by apply_host_profile_policy
HOST_PROFILE=headless
apply_host_profile_policy
[[ -z "${SKIP_FONT+x}${SKIP_LIBREOFFICE+x}${SKIP_VSCODE+x}${SKIP_MACOS_APPS+x}${SKIP_NERD_FONT+x}${SKIP_KITTY+x}${SKIP_TERMINAL_PROFILE+x}" ]] \
  || fail_test 'the macOS host-profile helper changed Linux skip controls'

# Direct calls are also defensive no-ops on Linux; setup's branch is not the
# sole safety boundary.
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/config.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_completions.sh"
OS_KIND=linux
PKGMGR=brew
BREW_BIN=false
HOME="$TEST_TMP/direct-home"
export OS_KIND PKGMGR BREW_BIN HOME
stage_completions
[[ ! -e "$HOME/.local" ]] \
  || fail_test 'the macOS completion stage wrote into a Linux HOME'

# The bounded Homebrew updater is also inert if called directly on Linux.
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_update.sh"
BREW_BIN=false
stage_macos_update

# stage_postflight must retain the established Linux call sequence. Its macOS
# refinements are not even invoked on Linux (rather than relying only on each
# helper remembering to return early).
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_postflight.sh"
: > "$calls"
for function_name in \
    postflight_configs \
    postflight_ssh_agent \
    postflight_agent_browser \
    postflight_packages \
    postflight_linux_workstation \
    postflight_ppa_sources \
    postflight_apparmor_attachments \
    postflight_apparmor_edge \
    postflight_legacy_tmux \
    postflight_durable_ssh \
    postflight_xterm_kitty_terminfo \
    postflight_shell_paths \
    postflight_shell_env \
    postflight_completions \
    postflight_upstream_tools \
    postflight_toolbox_commands \
    postflight_cloud_clis \
    postflight_headless_credentials \
    postflight_containers; do
  eval "$function_name() { printf '%s\\n' '$function_name' >> '$calls'; }"
done
postflight_macos_cli_paths() { fail_test 'Linux invoked macOS CLI postflight'; }
postflight_macos_login_shell() { fail_test 'Linux invoked macOS login-shell postflight'; }
postflight_macos_terminal_profile() { fail_test 'Linux invoked Apple Terminal postflight'; }
postflight_macos_kitty_platform_layer() { fail_test 'Linux invoked macOS Kitty postflight'; }
# shellcheck disable=SC2034 # consumed dynamically by the sourced stage function
CONFIG_CONFLICT_COUNT=0
# shellcheck disable=SC2034 # consumed dynamically by the sourced stage function
CONFIG_CONFLICT_PATHS=''
stage_postflight >/dev/null

expected_postflight=$(cat <<'EXPECTED'
postflight_configs
postflight_ssh_agent
postflight_agent_browser
postflight_packages
postflight_linux_workstation
postflight_ppa_sources
postflight_apparmor_attachments
postflight_apparmor_edge
postflight_legacy_tmux
postflight_durable_ssh
postflight_xterm_kitty_terminfo
postflight_shell_paths
postflight_shell_env
postflight_completions
postflight_upstream_tools
postflight_toolbox_commands
postflight_cloud_clis
postflight_headless_credentials
postflight_containers
EXPECTED
)
[[ "$(cat "$calls")" == "$expected_postflight" ]] \
  || fail_test "Linux postflight order changed: $(tr '\n' ' ' < "$calls")"

printf 'Linux preservation tests: ok\n'
