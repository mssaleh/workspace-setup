#!/usr/bin/env bash
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/container-lifecycle-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT
OS_KIND=macos
export OS_KIND

# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
. "$TEST_ROOT/lib/manifest.sh"
. "$TEST_ROOT/lib/upstream.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_container.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_postflight.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_postflight.sh"

fail_test() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
calls="$TEST_TMP/calls"
state="$TEST_TMP/running"
container_stub="$TEST_TMP/container"
export CONTAINER_TEST_CALLS="$calls" CONTAINER_TEST_STATE="$state"

# Fresh hosts inherit Apple's resource defaults. Existing resource keys are
# covered separately by the semantic-merge test in test_config_convergence.sh.
container_config="$TEST_ROOT/dotfiles/config/container/config.toml"
grep -Eq '^rosetta[[:space:]]*=[[:space:]]*true$' "$container_config"
grep -Eq '^domain[[:space:]]*=[[:space:]]*"docker\.io"$' "$container_config"
if grep -Eq '^[[:space:]]*(cpus|memory)[[:space:]]*=' "$container_config"; then
  fail_test 'fresh Container baseline overrides Apple CPU or memory defaults'
fi

cat > "$container_stub" <<'CONTAINER'
#!/bin/sh
printf '%s\n' "$*" >> "$CONTAINER_TEST_CALLS"
case "$1:$2" in
  --version:) printf 'container 1.1.0\n' ;;
  system:status) [ -f "$CONTAINER_TEST_STATE" ] ;;
  system:start) : > "$CONTAINER_TEST_STATE" ;;
esac
CONTAINER
chmod +x "$container_stub"
PATH="$TEST_TMP:$PATH"
export PATH

apple_container_bin() { printf '%s\n' "$container_stub"; }
container_published=1.1.0
upstream_latest_version() { printf '%s\n' "$container_published"; }
pkgutil() { [[ "$*" == '--pkg-info com.apple.container-installer' ]]; }
install_apple_container_pkg() { printf 'install-package\n' >> "$calls"; }
uname() { [[ "${1:-}" == -m ]] && printf 'arm64\n' || printf 'Darwin\n'; }
sw_vers() { printf '27.0.1\n'; }
rosetta_installed() { return 0; }

# The signed package comes from the release redirect and the release view,
# never the rate-limited API, and is installed only after its signature checks.
(
  # shellcheck disable=SC1091
  . "$TEST_ROOT/scripts/stage_container.sh"
  curl() {
    local arg previous=""
    printf 'curl %s\n' "$*" >> "$calls"
    case "$*" in
      *-fsSI*releases/latest*) printf 'HTTP/2 302\r\nlocation: https://github.com/apple/container/releases/tag/1.7.1\r\n' ;;
      *expanded_assets/1.7.1*)
        printf '<a href="/apple/container/releases/download/1.7.1/container-1.7.1-installer-signed.pkg">\n'
        printf '<a href="/apple/container/releases/download/1.7.1/container-installer-unsigned.pkg">\n' ;;
      *' -o '*) for arg in "$@"; do [[ "$previous" != -o ]] || : > "$arg"; previous=$arg; done ;;
      *) return 22 ;;
    esac
  }
  pkgutil() { [[ "$1" == --check-signature ]] && printf 'Developer ID Installer: Apple Inc. (ABC)\n'; }
  sudo() { printf 'sudo %s\n' "$*" >> "$calls"; }
  : > "$calls"
  install_apple_container_pkg >/dev/null 2>&1 || true
  grep -q 'releases/download/1.7.1/container-1.7.1-installer-signed.pkg -o' "$calls"
  ! grep -q 'api.github.com' "$calls"
  grep -q '^sudo /usr/sbin/installer -pkg' "$calls"
) || fail_test 'the signed Apple Container package was not resolved from the release view'

# A second provider must be detected before inspecting or updating the package.
mkdir -p "$TEST_TMP/foreign"
cp "$container_stub" "$TEST_TMP/foreign/container"
: > "$calls"
if PATH="$TEST_TMP/foreign:$PATH" stage_container >/dev/null 2>&1; then
  fail_test 'Container stage accepted a conflicting PATH provider'
fi
[[ ! -s "$calls" ]] || fail_test 'Container stage inspected a shadowed package'

# Installed + stopped is healthy by default and must not start a service.
: > "$calls"
rm -f "$state"
unset CONTAINER_START CONTAINER_CONFIG_CHANGED
stage_container >/dev/null
if grep -Fq 'system start' "$calls"; then
  fail_test 'default container stage started the control plane'
fi
if grep -Fq 'install-package' "$calls"; then
  fail_test 'a current Container package was reinstalled'
fi

# Starting is available through one exact positive opt-in.
: > "$calls"
rm -f "$state"
CONTAINER_START=1 stage_container >/dev/null
grep -Fxq 'system start --enable-kernel-install' "$calls"
[[ -f "$state" ]] || exit 1

# A running system is never stopped, even when its config changed.
: > "$calls"
: > "$state"
CONTAINER_CONFIG_CHANGED=1 stage_container >/dev/null 2>&1
if grep -Fq 'system stop' "$calls"; then
  fail_test 'container stage stopped active workloads'
fi

# Apple's installer requires a stopped runtime.
container_published=1.2.0
: > "$calls"
: > "$state"
stage_container >/dev/null 2>&1
if grep -Fq 'install-package' "$calls"; then
  fail_test 'Container upgrade interrupted a running system'
fi
: > "$calls"
rm -f "$state"
CONTAINER_START='' stage_container >/dev/null
grep -Fxq 'install-package' "$calls"
if grep -Fq 'system start' "$calls"; then
  fail_test 'Container upgrade restarted an on-demand system without opt-in'
fi

# Postflight distinguishes installed readiness from the explicit residency
# request. A stopped on-demand installation passes; CONTAINER_START=1 does not.
PATH="$TEST_TMP:$PATH"
APPLE_CONTAINER_BIN="$container_stub"
export PATH APPLE_CONTAINER_BIN
container-compose() { :; }
rm -f "$state"
CONTAINER_START=
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
postflight_macos_containers >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
CONTAINER_START=1
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
postflight_macos_containers >/dev/null 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1

# Builder sizing delegates to Container and preserves every configuration key.
mkdir -p "$TEST_TMP/home/.config/container"
printf '[build]\ncpus = 2\n[registry]\ndomain = "registry.example"\n[machine]\nhomeMount = "ro"\n' \
  > "$TEST_TMP/home/.config/container/config.toml"
cp "$TEST_TMP/home/.config/container/config.toml" "$TEST_TMP/config.before"
: > "$calls"
HOME="$TEST_TMP/home" bash "$TEST_ROOT/dotfiles/agents/skills/apple-container-amd64/scripts/optimize-builder.sh" 4 8G
cmp "$TEST_TMP/config.before" "$TEST_TMP/home/.config/container/config.toml"
grep -Fxq 'builder start --cpus 4 --memory 8G' "$calls"
if grep -Eq '^(system stop|builder stop)' "$calls"; then
  fail_test 'builder sizing stopped services outside native resource reconciliation'
fi

printf 'container lifecycle tests: ok\n'
