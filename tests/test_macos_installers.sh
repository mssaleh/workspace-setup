#!/usr/bin/env bash
set -euo pipefail
TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/macos-installers.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT
HOME="$TEST_TMP/home"
OS_KIND=macos
export HOME OS_KIND
mkdir -p "$HOME/.local/bin" "$TEST_TMP/Applications"
. "$TEST_ROOT/lib/log.sh"
. "$TEST_ROOT/lib/manifest.sh"
. "$TEST_ROOT/lib/macos.sh"
. "$TEST_ROOT/scripts/stage_fonts_terminal.sh"
. "$TEST_ROOT/scripts/stage_macos_graphical.sh"
. "$TEST_ROOT/scripts/stage_toolchains.sh"
. "$TEST_ROOT/scripts/stage_macos_cli.sh"
MACOS_APP_ARTIFACTS=(
  "visual-studio-code:$TEST_TMP/Applications/Visual Studio Code.app"
  "libreoffice:$TEST_TMP/Applications/LibreOffice.app"
  "claude:$TEST_TMP/Applications/Claude.app"
  "maccy:$TEST_TMP/Applications/Maccy.app"
  "chatgpt:$TEST_TMP/Applications/ChatGPT.app"
)
calls="$TEST_TMP/calls"
fixture_arch=arm64
fixture_failure=''
fixture_app='Visual Studio Code.app'
uname() { printf '%s\n' "$fixture_arch"; }
curl() {
  printf 'download:%s\n' "$2" >> "$calls"
  [[ "$fixture_failure" != download ]] || return 22
  case "$2" in
    "$LIBREOFFICE_DOWNLOAD_BASE/")
      printf '%s\n' '<a href="26.2.6/">' '<a href="26.8.2/">' '<a href="26.8.1/">' ;;
    "$CLAUDE_MACOS_RELEASES_URL")
      printf '{"releases":[{"version":"4.0.1","updateTo":{"url":"https://downloads.claude.ai/releases/darwin/universal/4.0.1/Claude.zip"}}]}\n' ;;
    "$GOOGLE_CLOUD_MACOS_DOWNLOAD_BASE/"*) cp "$TEST_TMP/sdk.tar.gz" "$4" ;;
    *) : > "$4" ;;
  esac
}
ditto() {
  if [[ "$1" == -x ]]; then
    mkdir -p "$4/$fixture_app/Contents/MacOS"
  else
    mkdir -p "$(dirname "$2")"
    cp -R "$1" "$2"
  fi
}
diskutil() {
  case "$1 $2" in
    'image attach')
      [[ "$3 $4 $5" == '--readOnly --nobrowse --mountPoint' ]] || return 1
      printf 'attach\n' >> "$calls"
      [[ "$fixture_failure" != attach ]] || return 1
      mkdir -p "$6/$fixture_app/Contents/MacOS" ;;
    eject\ *)
      printf 'eject\n' >> "$calls"
      [[ "$fixture_failure" != detach ]] ;;
  esac
}
spctl() { [[ "$fixture_failure" != signature ]]; }

[[ "$(macos_app_download_url visual-studio-code)" == */darwin-arm64/stable ]] || exit 1
[[ "$(macos_app_download_url libreoffice)" == */26.8.2/mac/aarch64/LibreOffice_26.8.2_MacOS_aarch64.dmg ]] || exit 1
[[ "$(macos_app_download_url claude)" == https://downloads.claude.ai/releases/darwin/universal/4.0.1/Claude.zip ]] || exit 1
[[ "$(macos_app_download_url maccy)" == https://github.com/p0deje/Maccy/releases/latest/download/Maccy.app.zip ]] || exit 1
[[ "$(macos_app_download_url google-chrome)" == https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg ]] || exit 1
[[ "$(macos_app_download_url chatgpt)" == "$CHATGPT_MACOS_DOWNLOAD_URL" ]] || exit 1

install_macos_app visual-studio-code >/dev/null
[[ -d "$TEST_TMP/Applications/Visual Studio Code.app/Contents/MacOS" ]] || exit 1
: > "$calls"
install_macos_app visual-studio-code >/dev/null
[[ ! -s "$calls" ]] || exit 1

fixture_app=LibreOffice.app
install_macos_app libreoffice >/dev/null
grep -Fxq attach "$calls"
grep -Fxq eject "$calls"
rm -rf "$TEST_TMP/Applications/LibreOffice.app"
for fixture_failure in download attach signature; do
  : > "$calls"
  if install_macos_app libreoffice >/dev/null 2>&1; then
    printf 'FAIL: %s failure installed LibreOffice\n' "$fixture_failure" >&2
    exit 1
  fi
  [[ ! -e "$TEST_TMP/Applications/LibreOffice.app" ]] || exit 1
  [[ "$fixture_failure" != signature ]] || grep -Fxq eject "$calls"
done
fixture_failure=''
fixture_app=Claude.app
install_macos_app claude >/dev/null
[[ -d "$TEST_TMP/Applications/Claude.app/Contents/MacOS" ]] || exit 1

fixture_app=Maccy.app
install_macos_app maccy >/dev/null
[[ -d "$TEST_TMP/Applications/Maccy.app/Contents/MacOS" ]] || exit 1
: > "$calls"
install_macos_app maccy >/dev/null
[[ ! -s "$calls" ]] || exit 1

# The SDK installer receives explicit noninteractive, profile-preserving flags.
mkdir -p "$TEST_TMP/payload/google-cloud-sdk/bin"
for tool in gcloud bq gsutil git-credential-gcloud.sh docker-credential-gcloud; do
  printf '#!/bin/sh\nprintf "Google Cloud SDK 591.0.0\\n"\n' > "$TEST_TMP/payload/google-cloud-sdk/bin/$tool"
  chmod +x "$TEST_TMP/payload/google-cloud-sdk/bin/$tool"
done
cat > "$TEST_TMP/payload/google-cloud-sdk/install.sh" <<'SH'
#!/bin/sh
test "$*" = '--quiet --path-update=false --command-completion=false --install-python=false'
SH
chmod +x "$TEST_TMP/payload/google-cloud-sdk/install.sh"
export GCLOUD_TEST_CALLS="$TEST_TMP/gcloud-calls"
cat > "$TEST_TMP/payload/google-cloud-sdk/bin/gcloud" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$GCLOUD_TEST_CALLS"
case "$*" in
  'components update --quiet') exit 0 ;;
  --version) printf 'Google Cloud SDK 591.0.0\n' ;;
  *) exit 1 ;;
esac
SH
tar -czf "$TEST_TMP/sdk.tar.gz" -C "$TEST_TMP/payload" google-cloud-sdk
printf 'user shell settings\n' > "$HOME/.zshrc"
install_google_cloud_macos >/dev/null
[[ "$HOME/.local/bin/gcloud" -ef "$HOME/.local/share/google-cloud-sdk/bin/gcloud" ]] || exit 1
[[ "$HOME/.local/bin/git-credential-gcloud" -ef "$HOME/.local/share/google-cloud-sdk/bin/git-credential-gcloud.sh" ]] || exit 1
[[ "$(cat "$HOME/.zshrc")" == 'user shell settings' ]] || exit 1
: > "$calls"
install_google_cloud_macos >/dev/null
[[ ! -s "$calls" ]] || exit 1

[[ "$(cat "$GCLOUD_TEST_CALLS")" == "$(printf 'components update --quiet\n--version\ncomponents update --quiet\n--version')" ]] || exit 1

# An Azure formula migrates only after its replacement is downloadable.
PKGMGR=brew
BREW_BIN=brew_fixture
. "$TEST_ROOT/scripts/stage_packages.sh"
BREW_TAPS=(fixture/tap)
PACKAGES_BREW=(fixture "node@$NODE_MAJOR" "python@$PYTHON_MINOR" container-compose)
PACKAGES_BREW_CLI_CASK=(azure-cli)
SKIP_CONTAINER=1
: > "$calls"
fixture_formula=1
fixture_cask=0
fixture_failure=''
brew_fixture() {
  printf '%s\n' "$*" >> "$calls"
  case "$*" in
    tap) printf 'fixture/tap\n' ;;
    'list --formula azure-cli') [[ "$fixture_formula" == 1 ]] ;;
    'fetch --cask azure-cli') [[ "$fixture_failure" != fetch ]] ;;
    'uninstall --formula azure-cli') fixture_formula=0 ;;
    'list --cask azure-cli') [[ "$fixture_cask" == 1 ]] ;;
    'install --cask azure-cli') fixture_cask=1 ;;
    "install --formula fixture node@$NODE_MAJOR python@$PYTHON_MINOR")
      [[ "${HOMEBREW_NO_ASK:-}" == 1 && "${HOMEBREW_NO_INSTALL_CLEANUP:-}" == 1 \
        && "${HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK:-}" == 1 && "$fixture_failure" != runtime ]] ;;
    *) return 1 ;;
  esac
}
ensure_xterm_kitty_terminfo() { :; }
remove_legacy_tmux() { :; }
stage_command_providers() { :; }
stage_packages >/dev/null
[[ "$fixture_formula" == 0 && "$fixture_cask" == 1 ]] || exit 1
[[ "$(sed -n '/^fetch /p; /^uninstall /p; /^install --cask /p' "$calls")" == $'fetch --cask azure-cli\nuninstall --formula azure-cli\ninstall --cask azure-cli' ]] || exit 1
fixture_formula=1 fixture_cask=0 fixture_failure=fetch
if stage_packages >/dev/null 2>&1; then exit 1; fi
[[ "$fixture_formula" == 1 && "$fixture_cask" == 0 ]] || exit 1

# Every declared formula resolves current versions on a normal rerun.
fixture_failure=''
PACKAGES_BREW_CLI_CASK=()
: > "$calls"
stage_packages >/dev/null
grep -Fxq "install --formula fixture node@$NODE_MAJOR python@$PYTHON_MINOR" "$calls"
fixture_failure=runtime
if stage_packages >/dev/null 2>&1; then exit 1; fi
printf 'macOS installer tests: ok\n'
