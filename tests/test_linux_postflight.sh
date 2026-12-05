#!/usr/bin/env bash
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
. "$TEST_ROOT/tests/helpers.sh"

# The Linux checks are verified by running them, which means running the tools
# they call. postflight_mode reaches for `stat -c` under OS_KIND=linux and BSD
# stat has no such option, so a Mac cannot stand in for a Linux host here any
# more than a Linux host can stand in for a Mac. The mirror of this guard is in
# test_postflight.sh.
[[ "$(host_os_kind)" == linux ]] \
  || test_skip 'needs a Linux host; GNU coreutils and dpkg behaviour cannot be simulated on macOS — see test_postflight.sh for the macOS checks'

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/linux-postflight-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT

HOME="$TEST_TMP/home"
OS_KIND=linux
SKIP_FONT=1
PATH="$HOME/.local/bin:$TEST_TMP/system:/usr/bin:/bin"
export HOME OS_KIND SKIP_FONT PATH
repo_dir() { printf '%s\n' "$TEST_ROOT"; }
. "$TEST_ROOT/lib/os.sh"
mkdir -p \
  "$HOME/.local/bin" "$HOME/.cargo/bin" "$HOME/.config/uv" \
  "$HOME/.opencode/bin" "$TEST_TMP/system"

# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/manifest.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/apt.sh"
. "$TEST_ROOT/lib/upstream.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_postflight.sh"

# GNU stat accepts `-f` with different semantics and exits successfully after
# printing filesystem statistics. The verifier must choose the Linux form
# explicitly or valid 0600 SSH files are reported as unsafe.
mode_probe="$TEST_TMP/mode-probe"
: > "$mode_probe"
chmod 0600 "$mode_probe"
[[ "$(postflight_mode "$mode_probe")" == 600 ]] || exit 1

# A desktop agent is independent of SSH sessions and cannot make a headless
# postflight fail. Matching the local OpenSSH socket remains a positive check.
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_desktop_ssh_agent /run/user/1000/openssh_agent \
  /run/user/1000/gcr/ssh >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 0 ]] || exit 1
postflight_desktop_ssh_agent /run/user/1000/openssh_agent '' >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 0 ]] || exit 1
postflight_desktop_ssh_agent /run/user/1000/openssh_agent \
  /run/user/1000/openssh_agent >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 1 ]] || exit 1

make_executable() {
  printf '%s\n' '#!/bin/sh' 'exit 0' > "$1"
  chmod +x "$1"
}

for tool in uv uvx claude codex copilot agy zmx ruff yazi ya himalaya yq cosign apex git-credential-manager; do
  make_executable "$HOME/.local/bin/$tool"
done
printf '#!/bin/sh\nprintf "yq (https://github.com/mikefarah/yq/) version v4.0.0\\n"\n' > "$HOME/.local/bin/yq"
printf '#!/bin/sh\nprintf "cosign: A tool for Container Signing\\nGitVersion: v3.0.0\\n"\n' > "$HOME/.local/bin/cosign"
make_executable "$HOME/.cargo/bin/rustup"
# shellcheck disable=SC2016 # literal content for the fixture's future shell
printf '%s\n' 'export PATH="$HOME/.cargo/bin:$PATH"' > "$HOME/.cargo/env"
printf '%s\n' '{}' > "$HOME/.config/uv/uv-receipt.json"
make_executable "$HOME/.opencode/bin/opencode"
ln -s "$HOME/.opencode/bin/opencode" "$HOME/.local/bin/opencode"
make_executable "$TEST_TMP/system/kubectl"
make_executable "$TEST_TMP/system/helm"
make_executable "$TEST_TMP/system/terraform"
# Node is verified by the version it reports, so the stub has to answer `-v`
# with the declared major rather than merely exist.
printf '%s\n' '#!/bin/sh' "printf 'v%s.0.0\\n' \"${NODE_MAJOR}\"" > "$TEST_TMP/system/node"
chmod +x "$TEST_TMP/system/node"
printf '#!/bin/sh\nprintf "Python %s.10\\n"\n' "$PYTHON_MINOR" > "$TEST_TMP/system/python3"
chmod +x "$TEST_TMP/system/python3"

# cmake and ninja are checked by resolving them and reading the version they
# report, so the stubs have to answer --version rather than merely exist.
printf '%s\n' '#!/bin/sh' "printf 'cmake version 4.4.2\\n'" > "$TEST_TMP/system/cmake"
printf '%s\n' '#!/bin/sh' "printf '1.13.2\\n'" > "$TEST_TMP/system/ninja"
chmod +x "$TEST_TMP/system/cmake" "$TEST_TMP/system/ninja"

# The architecture branch must answer too: the Claude Desktop and Codex app
# checks consult it, and a stub that only understands `-s` would silently skip
# those checks instead of exercising them.
installed_packages='kubectl helm terraform libreoffice claude-desktop chatgpt google-chrome-stable'
# The host's own Flatpaks would satisfy a GUI application these fixtures omit.
# shellcheck disable=SC2329 # called by libreoffice_installed
flatpak() { [[ "$1" != info ]] && command flatpak "$@"; }
snap() { return 1; }
dpkg() {
  case "$1" in
    -s) [[ " $installed_packages " == *" $2 "* ]] ;;
    --print-architecture) printf 'amd64\n' ;;
    *) return 1 ;;
  esac
}

# Node's provenance is read from the package database and from what apt would
# still offer, neither of which may come from the host running the suite.
nodejs_pkg_version="${NODE_MAJOR}.0.0-1nodesource1"
versioned_lo=0
dpkg-query() {
  if [[ "$2" == '-f=${db:Status-Status}' ]]; then
    [[ " $installed_packages " == *" $3 "* ]] || return 1
    printf installed
    return
  fi
  if [[ "$1" == -L ]]; then
    printf '%s\n' "$TEST_TMP/system/$2"
    return
  fi
  case "${3:-}" in
    libreoffice)
      [[ " $installed_packages " == *' libreoffice '* ]] || return 1
      printf 'install ok installed'
      ;;
    'libreoffice[0-9]*')
      (( versioned_lo )) || return 1
      printf 'libreoffice26.8\tinstall ok installed\n'
      ;;
    kubectl|helm|terraform) printf '1.0\n' ;;
    *)
      [[ "$*" == *nodejs* ]] || return 1
      printf '%s\n' "$nodejs_pkg_version"
      ;;
  esac
}
nodejs_extra_origin=''
apt-cache() {
  if [[ "$1" == show && "$2" == git-delta ]]; then
    printf 'Package: git-delta\n'
    return
  fi
  if [[ "$1" == madison ]]; then
    case "$2" in
      kubectl) printf 'kubectl | 1.0 | %s Packages\n' "$KUBERNETES_APT_URI" ;;
      helm) printf 'helm | 1.0 | %s Packages\n' "$HELM_APT_URI" ;;
      terraform) printf 'terraform | 1.0 | %s resolute/main amd64 Packages\n' "$HASHICORP_APT_URI" ;;
      *) return 1 ;;
    esac
    return
  fi
  [[ "$1" == policy && "$2" == nodejs ]] || return 1
  printf '%s\n' 'nodejs:' \
    "  Installed: $nodejs_pkg_version" \
    "  Candidate: $nodejs_pkg_version" \
    '  Version table:' \
    " *** $nodejs_pkg_version 600" \
    "        500 $NODESOURCE_APT_URI nodistro/main amd64 Packages" \
    '        100 /var/lib/dpkg/status'
  [[ -z "$nodejs_extra_origin" ]] || printf '%s\n' \
    "     22.22.1+dfsg-1ubuntu1 $nodejs_extra_origin" \
    '        500 http://archive.ubuntu.com/ubuntu resolute/universe amd64 Packages'
}

# An apt-backed tool can leave an older standalone copy installed.
printf '#!/bin/sh\ntouch "%s"\n' "$TEST_TMP/standalone-delta-ran" > "$HOME/.local/bin/delta"
chmod +x "$HOME/.local/bin/delta"
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_upstream_tools
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 19 ]] || exit 1
[[ ! -e "$TEST_TMP/standalone-delta-ran" ]] || exit 1
rm "$HOME/.local/bin/delta"

for python_release in 3.15.0 3.14.11rc1; do
  printf '#!/bin/sh\nprintf "Python %s\\n"\n' "$python_release" > "$TEST_TMP/system/python3"
  POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
  postflight_upstream_tools > "$TEST_TMP/python-check" 2>&1
  [[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
  grep -Fq 'expected stable 3.14' "$TEST_TMP/python-check"
done
printf '#!/bin/sh\nprintf "Python %s.10\\n"\n' "$PYTHON_MINOR" > "$TEST_TMP/system/python3"

installed_packages='kubectl helm terraform claude-desktop chatgpt google-chrome-stable'
versioned_lo=1
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_upstream_tools >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 19 ]] || exit 1
installed_packages='kubectl helm terraform libreoffice claude-desktop chatgpt google-chrome-stable'
versioned_lo=0

# A user already in the docker group can verify the engine without sudo.
(
  # shellcheck disable=SC2032 # postflight_containers calls it directly; sudo is stubbed too
  docker() { [[ "$*" == info || "$*" == 'compose version' ]]; }
  sudo() { return 1; }
  POSTFLIGHT_PASSES=0
  POSTFLIGHT_FAILURES=0
  postflight_containers >/dev/null
  [[ "$POSTFLIGHT_PASSES" == 2 && "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
)
(
  # shellcheck disable=SC2032 # postflight_containers calls it directly; sudo is stubbed too
  docker() { return 1; }
  sudo() { [[ "$*" == 'docker info' || "$*" == 'docker compose version' ]]; }
  POSTFLIGHT_PASSES=0
  POSTFLIGHT_FAILURES=0
  postflight_containers >/dev/null
  [[ "$POSTFLIGHT_PASSES" == 2 && "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
)

# Every GUI application is opt-out, and opting out must remove the check rather
# than fail it — a headless host is a supported configuration.
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
SKIP_LIBREOFFICE=1 SKIP_CLAUDE_DESKTOP=1 SKIP_CODEX_APP=1 SKIP_CHROME=1 postflight_upstream_tools
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 15 ]] || exit 1

# A missing GUI application on a host that expects it is a real failure.
installed_packages='kubectl helm terraform'
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_upstream_tools
[[ "$POSTFLIGHT_FAILURES" == 4 ]] || exit 1
installed_packages='kubectl helm terraform libreoffice claude-desktop chatgpt google-chrome-stable'

# ── Node.js must be NodeSource's, and nothing else may be able to supply it ──
# A distribution nodejs still installable at a non-negative priority is the
# failure the apt pin exists to prevent, and the version Node reports cannot
# reveal it: apt will hand over the distribution build at the next upgrade.
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
nodejs_extra_origin=500
postflight_upstream_tools
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1

# Pinned below zero, the same entry is unreachable and the host is compliant.
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
nodejs_extra_origin=-1
postflight_upstream_tools
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
nodejs_extra_origin=''

# A nodejs that did not come from NodeSource fails on provenance alone, however
# current the version it reports.
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
nodejs_pkg_version="${NODE_MAJOR}.0.0-1ubuntu1"
postflight_upstream_tools
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
nodejs_pkg_version="${NODE_MAJOR}.0.0-1nodesource1"

# ── A same-named different program must not satisfy the parity check ───────
# The distribution's yq is kislyuk's jq wrapper, not the mikefarah program
# Homebrew installs. Resolving the name proves nothing; resolving it to the
# upstream artifact is the whole assertion.
mkdir -p "$TEST_TMP/system"
make_executable "$TEST_TMP/system/yq"
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
mv "$HOME/.local/bin/yq" "$TEST_TMP/yq.hidden"
hash -r
postflight_upstream_tools
(( POSTFLIGHT_FAILURES >= 1 ))
mv "$TEST_TMP/yq.hidden" "$HOME/.local/bin/yq"
rm -f "$TEST_TMP/system/yq"
hash -r

# The verification must catch a partially missing upstream provider artifact.
rm "$HOME/.local/bin/ruff"
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_upstream_tools
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1

# ...and one that is there but cannot start, such as a build for a newer glibc.
printf '%s\n' '#!/bin/sh' 'exit 1' > "$HOME/.local/bin/ruff"
chmod +x "$HOME/.local/bin/ruff"
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_upstream_tools > "$TEST_TMP/unrunnable.log" 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
grep -q 'do not run on this host:.*/ruff' "$TEST_TMP/unrunnable.log"

# ── STM32CubeCLT must not shadow the system build tools ────────────────────
# The vendor profile script prepends its bundled CMake, Make and Ninja ahead of
# /usr/bin for every login shell. Resolution is stubbed rather than run against
# this host's /etc/profile.d so the check is exercised in both states.
postflight_stm32cubeclt_installed() { return 0; }

# Corrected: the cross toolchain and programmer resolve, the build tools do not.
postflight_login_path_resolve() {
  case "$1" in
    arm-none-eabi-gcc)    printf '/opt/st/stm32cubeclt_1.22.0/GNU-tools-for-STM32/bin/%s\n' "$1" ;;
    STM32_Programmer_CLI) printf '/opt/st/stm32cubeclt_1.22.0/STM32CubeProgrammer/bin/%s\n' "$1" ;;
    *)                    printf '/usr/bin/%s\n' "$1" ;;
  esac
}
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_vendor_toolchain_paths
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 2 ]] || exit 1

# Shadowed: every build tool resolves inside the vendor tree.
postflight_login_path_resolve() {
  case "$1" in
    cmake|make|ninja)     printf '/opt/st/stm32cubeclt_1.22.0/CMake/bin/%s\n' "$1" ;;
    arm-none-eabi-gcc)    printf '/opt/st/stm32cubeclt_1.22.0/GNU-tools-for-STM32/bin/%s\n' "$1" ;;
    STM32_Programmer_CLI) printf '/opt/st/stm32cubeclt_1.22.0/STM32CubeProgrammer/bin/%s\n' "$1" ;;
  esac
}
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_vendor_toolchain_paths >/dev/null 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1

# Removing the vendor directories entirely must not be reported as success for
# the cross toolchain — the programmer and arm-none-eabi-* still have to resolve.
postflight_login_path_resolve() {
  case "$1" in
    cmake|make|ninja) printf '/usr/bin/%s\n' "$1" ;;
  esac
}
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_vendor_toolchain_paths >/dev/null 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1

# A host without STM32CubeCLT is not a host with a problem.
postflight_stm32cubeclt_installed() { return 1; }
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_vendor_toolchain_paths
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 0 ]] || exit 1

# ── The pager ~/.gitconfig names must resolve ─────────────────────────────
git config --file "$HOME/.gitconfig" core.pager delta
git config --file "$HOME/.gitconfig" interactive.diffFilter 'delta --color-only'
postflight_login_path_resolve() { return 0; }
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_git_tools > "$TEST_TMP/git-tools.log" 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
grep -q 'login PATH: delta$' "$TEST_TMP/git-tools.log"
postflight_login_path_resolve() { printf '/usr/bin/%s\n' "$1"; }
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_git_tools >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 1 ]] || exit 1

# ── Two AppArmor profiles must not claim one executable ────────────────────
# A fixture directory rather than /etc/apparmor.d, so both states are exercised
# on any host, including one with no AppArmor.
apparmor_fixture="$TEST_TMP/apparmor.d"
mkdir -p "$apparmor_fixture/disable"

write_profile() {
  printf 'abi <abi/%s>,\ninclude <tunables/global>\n\nprofile %s %s flags=(unconfined) {\n  userns,\n}\n' \
    "$2" "$1" "$3" > "$apparmor_fixture/$1"
}

write_profile msedge 5.0 /opt/microsoft/msedge/msedge
write_profile chatgpt 4.0 /usr/lib/chatgpt/chatgpt
write_profile claude-desktop 4.0 /usr/lib/claude-desktop/claude-desktop

# Distinct executables: nothing to report.
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_apparmor_attachments "$apparmor_fixture" >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 1 ]] || exit 1

# The Edge case: a second profile under a different name for the same binary,
# copied into place from Edge's own package on every upgrade.
write_profile microsoft-edge-stable 4.0 /opt/microsoft/msedge/msedge
postflight_apparmor_profile_source() {
  [[ "$2" != microsoft-edge-stable ]] || printf '/opt/microsoft/msedge/apparmor.d/microsoft-edge-stable\n'
}
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
# To a file, not $(…): a subshell would discard the counters it increments.
postflight_apparmor_attachments "$apparmor_fixture" > "$TEST_TMP/collision.log" 2>&1
collision_report=$(cat "$TEST_TMP/collision.log")
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 0 ]] || exit 1
# Naming both claimants is the actionable half.
[[ "$collision_report" == *"/opt/microsoft/msedge/msedge"* ]] || exit 1
[[ "$collision_report" == *msedge* && "$collision_report" == *microsoft-edge-stable* ]] || exit 1
# Setup converges this supported collision; postflight names the failure.
[[ "$collision_report" == *"rerun setup"* ]] || exit 1
rm "$apparmor_fixture/microsoft-edge-stable"

# A disable/ symlink is not a second claim on the executable.
ln -s "../chatgpt" "$apparmor_fixture/disable/chatgpt"
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_apparmor_attachments "$apparmor_fixture" >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 1 ]] || exit 1

# A host with no AppArmor is not a host with a problem, and must not be scored.
POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0
postflight_apparmor_attachments "$TEST_TMP/nonexistent-apparmor.d" >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
[[ "$POSTFLIGHT_PASSES" == 0 ]] || exit 1

# A tool this release's apt does not carry must come from its upstream release.
(
  # shellcheck disable=SC1091
  . "$TEST_ROOT/lib/os.sh"
  # shellcheck disable=SC1091
  . "$TEST_ROOT/lib/apt.sh"
  # shellcheck disable=SC2030 # scoped to this subshell on purpose
  PKGMGR=apt
  PACKAGES_APT=(git-delta)
  # shellcheck disable=SC2030 # scoped to this subshell on purpose
  APT_UPSTREAM_FALLBACKS=(git-delta:delta)
  apt-cache() { return 1; }
  grep -q 'upstream releases are missing: delta' <<< "$(postflight_packages 2>&1)"
  make_executable "$HOME/.local/bin/delta"
  if grep -q 'upstream releases are missing' <<< "$(postflight_packages 2>&1)"; then
    printf 'FAIL: an installed upstream delta was reported missing\n' >&2
    exit 1
  fi
)

# SKIP_FLATPAK keeps flatpak off the host, so its absence is not a failure.
(
  # shellcheck disable=SC1091
  . "$TEST_ROOT/lib/os.sh"
  # shellcheck disable=SC1091
  . "$TEST_ROOT/lib/apt.sh"
  PKGMGR=apt
  PACKAGES_APT=(flatpak kubectl)
  apt-cache() { [[ "$1" == show ]]; }
  # The alias check in the same function reads this host's commands, so the
  # assertion is on the package message rather than the failure count.
  grep -q 'missing apt packages: flatpak' <<< "$(postflight_packages 2>&1)"
  if grep -q 'missing apt packages' <<< "$(SKIP_FLATPAK=1 postflight_packages 2>&1)"; then
    printf 'FAIL: SKIP_FLATPAK=1 still requires the flatpak package\n' >&2
    exit 1
  fi
)

# Workstation access a later change can undo: VS Code, Flathub, device groups.
(
  # shellcheck disable=SC1091
  . "$TEST_ROOT/scripts/stage_groups.sh"
  WORKSTATION_GROUPS=(dialout kvm)
  members=qa
  id() { [[ "$*" == -un ]] && printf 'qa\n'; }
  getent() {
    case "$*" in
      'group dialout') printf 'dialout:x:20:%s\n' "$members" ;;
      'group kvm') printf 'kvm:x:993:qa\n' ;;
      *) return 2 ;;
    esac
  }
  flatpak_remotes=flathub
  flatpak() { [[ "$1" == remotes ]] && printf '%s\n' "$flatpak_remotes"; }
  code_installed=1
  apt_package_installed() { [[ "$1" == code ]] && ((code_installed)); }
  apt_application_equivalent() { return 1; }
  POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
  postflight_linux_workstation >/dev/null
  [[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 3 ]] || exit 1
  members='' flatpak_remotes='' code_installed=0
  # Only the tools the check runs, so this host's own `code` cannot answer.
  mkdir -p "$TEST_TMP/no-code-bin"
  for tool in awk grep paste; do ln -sf "$(command -v "$tool")" "$TEST_TMP/no-code-bin/$tool"; done
  POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
  out=$(PATH="$TEST_TMP/no-code-bin" postflight_linux_workstation 2>&1)
  [[ "$out" == *'Visual Studio Code is missing'* && "$out" == *'Flathub remote is missing'* \
    && "$out" == *'qa is not in: dialout'* ]] || exit 1
  SKIP_VSCODE=1 SKIP_FLATPAK=1
  POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
  postflight_linux_workstation >/dev/null 2>&1
  [[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
) || { printf 'FAIL: the workstation access checks did not report what the host lacks\n' >&2; exit 1; }

# The Git and LibreOffice PPAs fall back to Ubuntu's packages; postflight names
# the source of what is installed.
(
  apt_package_installed() { [[ "$1" == git ]]; }
  dpkg-query() { printf '1:2.53.0-0ppa1~ubuntu26.04.1'; }
  apt-cache() { printf 'git | 1:2.53.0-0ppa1~ubuntu26.04.1 | https://ppa.launchpadcontent.net/git-core/ppa/ubuntu resolute/main amd64 Packages\n'; }
  [[ "$(postflight_ppa_sources 2>&1)" == *'git 1:2.53.0-0ppa1~ubuntu26.04.1 comes from ppa:git-core/ppa'* ]] || exit 1
  apt-cache() { printf 'git | 1:2.53.0-0ppa1~ubuntu26.04.1 | http://archive.ubuntu.com/ubuntu resolute/main amd64 Packages\n'; }
  [[ "$(postflight_ppa_sources 2>&1)" == *"comes from Ubuntu's archive, not ppa:git-core/ppa"* ]] || exit 1
) || { printf 'FAIL: postflight did not name the source of git\n' >&2; exit 1; }

printf 'Linux postflight tests: ok\n'
