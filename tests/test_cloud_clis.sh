#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$repo/lib/log.sh"
. "$repo/lib/os.sh"
. "$repo/lib/manifest.sh"
. "$repo/lib/upstream.sh"
. "$repo/scripts/stage_toolchains.sh"
. "$repo/scripts/stage_postflight.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
HOME="$scratch/home"
OS_KIND=linux
export HOME OS_KIND
export CLI_TEST_LOG="$scratch/installs"
export CLI_TEST_HOME="$HOME"
export CLI_TEST_GDDY_INCOMPATIBLE=0
mkdir -p "$HOME/.local/bin" "$scratch/installers"
PATH="$HOME/.local/bin:$HOME/.npm/packages/bin:$PATH"
export PATH
printf 'user shell settings\n' > "$HOME/.bashrc"

cat > "$scratch/installers/aws" <<'SH'
#!/bin/bash
set -eu
printf 'aws\n' >> "$CLI_TEST_LOG"
test "$XDG_DATA_HOME" = "$HOME/.local/share"
test "$XDG_BIN_HOME" = "$HOME/.local/bin"
aws_dir="$XDG_DATA_HOME/aws-cli/v2/current/bin"
[[ "$OS_KIND" != macos ]] || aws_dir="$XDG_DATA_HOME/aws-cli"
[[ ! -x "$aws_dir/aws" ]] || exit 0
mkdir -p "$aws_dir"
printf '#!/bin/sh\nprintf "aws-cli/2.0.0\\n"\n' > "$aws_dir/aws"
printf '#!/bin/sh\nexit 0\n' > "$aws_dir/aws_completer"
chmod +x "$aws_dir/aws" "$aws_dir/aws_completer"
ln -sf "$aws_dir/aws" "$XDG_BIN_HOME/aws"
ln -sf "$aws_dir/aws_completer" "$XDG_BIN_HOME/aws_completer"
SH
cat > "$scratch/installers/gddy" <<'SH'
#!/bin/bash
set -eu
printf 'gddy\n' >> "$CLI_TEST_LOG"
test "$1" = --prefix
mkdir -p "$2"
if [[ "$CLI_TEST_GDDY_INCOMPATIBLE" == 1 ]]; then
  printf '#!/bin/sh\nexit 1\n' > "$2/gddy"
else
  printf '#!/bin/sh\nprintf "gddy 1.0.0\\n"\n' > "$2/gddy"
fi
chmod +x "$2/gddy"
[[ "$(command -v gddy)" -ef "$2/gddy" ]] || exit 1
SH

fixture_download_failure=''
curl() {
  local installer
  case "$2" in
    "$AWS_CLI_INSTALL_URL") installer=aws ;;
    "$GODADDY_INSTALL_URL") installer=gddy ;;
    "$NPM_REGISTRY_URL/-/package/npm/dist-tags") printf '{"latest":"12.2.3"}\n'; return ;;
    *) return 22 ;;
  esac
  [[ "$fixture_download_failure" != "$installer" ]] || return 22
  cp "$scratch/installers/$installer" "$4"
}
upstream_latest_version() { printf '1.0.0\n'; }
fixture_arch=x86_64
uname() { printf '%s\n' "$fixture_arch"; }
fixture_archive_failure=0
install_upstream_archive_tool() {
  ((fixture_archive_failure == 0)) || return 1
  printf '%s\n' "$*" >> "$scratch/archives"
  printf '#!/bin/sh\nprintf "%s 1.0.0\\n"\n' "$1" > "$HOME/.local/bin/$1"
  chmod +x "$HOME/.local/bin/$1"
}
fixture_npm_update_failure=0
npm() {
  local tool script_arg='' npm_prefix="$HOME/.npm/packages" command_name
  case "$1" in
    ls)
      tool=$7
      [[ -x "$HOME/.npm/packages/bin/$tool" ]] || return 1
      printf '{"dependencies":{"%s":{"version":"1.0.0"}}}\n' "$tool"
      ;;
    install)
      tool=${!#}
      if [[ "$tool" == npm@12.2.3 ]]; then
        [[ "$*" == "install --global --prefix $npm_prefix --registry=$NPM_REGISTRY_URL --engine-strict --ignore-scripts npm@12.2.3" ]] || return 1
        printf 'npm\n' >> "$CLI_TEST_LOG"
        mkdir -p "$npm_prefix/bin"
        for command_name in npm npx; do
          printf '#!/bin/sh\nprintf "12.2.3\\n"\n' > "$npm_prefix/bin/$command_name"
          chmod +x "$npm_prefix/bin/$command_name"
        done
        return
      fi
      tool=${tool%@latest}
      [[ "$tool" != bun ]] || script_arg=' --allow-scripts=bun'
      [[ "$*" == "install --global --prefix $HOME/.npm/packages$script_arg $tool@latest" ]] || return 1
      printf '%s\n' "$tool" >> "$CLI_TEST_LOG"
      mkdir -p "$HOME/.npm/packages/bin"
      printf '#!/bin/sh\nprintf "%s 1.0.0\\n"\n' "$tool" > "$HOME/.npm/packages/bin/$tool"
      chmod +x "$HOME/.npm/packages/bin/$tool"
      ;;
    update)
      tool=${!#}
      [[ "$tool" != bun ]] || script_arg=' --allow-scripts=bun'
      [[ "$*" == "update --global --prefix $HOME/.npm/packages --tag=latest$script_arg $tool" ]] || return 1
      ((fixture_npm_update_failure == 0)) || return 1
      printf '%s-update\n' "$tool" >> "$CLI_TEST_LOG"
      printf '#!/bin/sh\nprintf "%s 2.0.0\\n"\n' "$tool" > "$HOME/.npm/packages/bin/$tool"
      ;;
    *) return 1 ;;
  esac
}

install_cloud_clis >/dev/null
[[ "$(cat "$HOME/.bashrc")" == 'user shell settings' ]] || exit 1
grep -Fxq 'openai openai_{version}_linux_amd64.tar.gz openai' "$scratch/archives"
grep -Fxq 'ant ant_{version}_linux_amd64.tar.gz ant' "$scratch/archives"
[[ "$HOME/.local/bin/aws" -ef "$HOME/.local/share/aws-cli/v2/current/bin/aws" ]] || exit 1
[[ "$(cat "$CLI_TEST_LOG")" == $'gddy\naws\nnpm\ncf\nbun\nagent-browser' ]] || exit 1
[[ "$("$HOME/.npm/packages/bin/npm" --version)" == 12.2.3 ]] || exit 1
[[ "$("$HOME/.npm/packages/bin/npx" --version)" == 12.2.3 ]] || exit 1

# Existing declared npm tools advance through npm's native updater.
: > "$CLI_TEST_LOG"
install_cloud_clis >/dev/null
[[ "$(cat "$CLI_TEST_LOG")" == $'aws\ncf-update\nbun-update\nagent-browser-update' ]] || exit 1
[[ "$("$HOME/.npm/packages/bin/cf" --version)" == 'cf 2.0.0' ]] || exit 1
fixture_npm_update_failure=1
if install_cloud_clis >/dev/null 2>&1; then exit 1; fi
fixture_npm_update_failure=0

fixture_download_failure=aws
rm "$HOME/.local/bin/aws"
install_cloud_clis >/dev/null 2>&1
[[ "$HOME/.local/bin/aws" -ef "$HOME/.local/share/aws-cli/v2/current/bin/aws" ]] || exit 1
mv "$HOME/.local/share/aws-cli/v2/current/bin/aws" "$scratch/aws-saved"
if install_cloud_clis >/dev/null 2>&1; then exit 1; fi
mv "$scratch/aws-saved" "$HOME/.local/share/aws-cli/v2/current/bin/aws"
fixture_download_failure=''
fixture_archive_failure=1
if install_cloud_clis >/dev/null 2>&1; then exit 1; fi
fixture_archive_failure=0

# A foreign launcher must not be replaced by AWS's symlink installer.
rm "$HOME/.local/bin/aws"
printf 'user-owned\n' > "$HOME/.local/bin/aws"
if install_cloud_clis >/dev/null 2>&1; then exit 1; fi
[[ "$(cat "$HOME/.local/bin/aws")" == user-owned ]] || exit 1
rm "$HOME/.local/bin/aws"
install_cloud_clis >/dev/null

rm "$HOME/.local/bin/aws_completer"
printf 'user completer\n' > "$HOME/.local/bin/aws_completer"
if install_cloud_clis >/dev/null 2>&1; then exit 1; fi
[[ "$(cat "$HOME/.local/bin/aws_completer")" == 'user completer' ]] || exit 1
rm "$HOME/.local/bin/aws_completer"
# A current native payload makes the installer exit before exposing commands.
rm "$HOME/.local/bin/aws"
printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/share/aws-cli/v2/current/bin/aws_completer"
chmod +x "$HOME/.local/share/aws-cli/v2/current/bin/aws_completer"
install_cloud_clis >/dev/null
[[ "$HOME/.local/bin/aws" -ef "$HOME/.local/share/aws-cli/v2/current/bin/aws" ]] || exit 1
[[ "$HOME/.local/bin/aws_completer" -ef "$HOME/.local/share/aws-cli/v2/current/bin/aws_completer" ]] || exit 1

# Postflight checks commands, execution failure, resolution, and apt ownership.
for tool in gh gcloud az kubectl; do
  cp "$HOME/.local/bin/openai" "$HOME/.local/bin/$tool"
done
fixture_provider_state=managed
vendor_command_state() { printf '%s\n' "$fixture_provider_state"; }
apt_repo_is_configured() { return 0; }
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
postflight_cloud_clis >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
printf '#!/bin/sh\nexit 1\n' > "$HOME/.local/bin/ant"
POSTFLIGHT_FAILURES=0
postflight_cloud_clis >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 1 ]] || exit 1
cp "$HOME/.local/bin/openai" "$HOME/.local/bin/ant"
fixture_provider_state=foreign
POSTFLIGHT_FAILURES=0
postflight_cloud_clis >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 2 ]] || exit 1

OS_KIND=macos
BREW_PREFIX="$scratch/brew"
mkdir -p "$BREW_PREFIX/bin"
for tool in openai ant az; do
  cp "$HOME/.local/bin/$tool" "$BREW_PREFIX/bin/$tool"
  rm "$HOME/.local/bin/$tool"
  ln -s "$BREW_PREFIX/bin/$tool" "$HOME/.local/bin/$tool"
done
install_google_cloud_macos() {
  mkdir -p "$HOME/.local/share/google-cloud-sdk/bin"
  cp "$BREW_PREFIX/bin/openai" "$HOME/.local/share/google-cloud-sdk/bin/gcloud"
  rm -f "$HOME/.local/bin/gcloud"
  ln -s "$HOME/.local/share/google-cloud-sdk/bin/gcloud" "$HOME/.local/bin/gcloud"
}
rm "$HOME/.local/bin/aws" "$HOME/.local/bin/aws_completer"
: > "$scratch/archives"
: > "$CLI_TEST_LOG"
install_cloud_clis >/dev/null
[[ ! -s "$scratch/archives" ]] || exit 1
[[ "$(cat "$CLI_TEST_LOG")" == $'aws\ncf-update' ]] || exit 1
[[ "$HOME/.local/bin/aws" -ef "$HOME/.local/share/aws-cli/aws" ]] || exit 1
[[ "$HOME/.local/bin/gcloud" -ef "$HOME/.local/share/google-cloud-sdk/bin/gcloud" ]] || exit 1
POSTFLIGHT_FAILURES=0
postflight_cloud_clis >/dev/null
[[ "$POSTFLIGHT_FAILURES" == 0 ]] || exit 1
fixture_arch=arm64
install_cloud_clis >/dev/null
[[ ! -s "$scratch/archives" ]] || exit 1
for tool in aws aws_completer; do
  rm "$HOME/.local/bin/$tool"
  ln -s "$HOME/.local/share/aws-cli/v2/current/bin/$tool" "$HOME/.local/bin/$tool"
done
OS_KIND=linux fixture_arch=aarch64 install_cloud_clis >/dev/null
grep -Fxq 'openai openai_{version}_linux_arm64.tar.gz openai' "$scratch/archives"
grep -Fxq 'ant ant_{version}_linux_arm64.tar.gz ant' "$scratch/archives"

# A failed candidate must not replace a working older release.
OS_KIND=linux
printf '#!/bin/sh\nprintf "gddy 0.9.0\\n"\n' > "$HOME/.local/bin/gddy"
CLI_TEST_GDDY_INCOMPATIBLE=1
if install_cloud_clis >/dev/null 2>&1; then exit 1; fi
[[ "$("$HOME/.local/bin/gddy" --version)" == 'gddy 0.9.0' ]] || exit 1
CLI_TEST_GDDY_INCOMPATIBLE=0
install_cloud_clis >/dev/null
[[ "$("$HOME/.local/bin/gddy" --version)" == 'gddy 1.0.0' ]] || exit 1

# The Linux installer's layout: versioned releases and a `current` link. Only
# the release `current` names survives.
aws_root="$HOME/.local/share/aws-cli/v2"
rm -rf "$aws_root"
mkdir -p "$aws_root/2.0.0/bin" "$aws_root/1.9.0/bin"
printf '#!/bin/sh\nprintf "aws-cli/2.0.0\\n"\n' > "$aws_root/2.0.0/bin/aws"
printf '#!/bin/sh\nexit 0\n' > "$aws_root/2.0.0/bin/aws_completer"
chmod +x "$aws_root/2.0.0/bin/aws" "$aws_root/2.0.0/bin/aws_completer"
ln -s "$aws_root/2.0.0" "$aws_root/current"
for tool in aws aws_completer; do
  ln -sfn "$aws_root/current/bin/$tool" "$HOME/.local/bin/$tool"
done
install_cloud_clis >/dev/null
[[ ! -e "$aws_root/1.9.0" && "$aws_root/current" -ef "$aws_root/2.0.0" ]] || exit 1
[[ "$("$HOME/.local/bin/aws" --version)" == aws-cli/2.0.0 ]] || exit 1
printf 'cloud CLI tests: ok\n'
