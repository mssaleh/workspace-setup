#!/usr/bin/env bash
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/macos-cli-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT
HOME="$TEST_TMP/home"
BREW_PREFIX="$TEST_TMP/brew"
export HOME BREW_PREFIX
. "$TEST_ROOT/lib/manifest.sh"
mkdir -p "$HOME" "$BREW_PREFIX/opt/node@$NODE_MAJOR/bin" "$BREW_PREFIX/bin" \
  "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin" "$BREW_PREFIX/opt/python@$PYTHON_MINOR/libexec/bin"
for command_name in "${BREW_CLI_COMMANDS[@]}"; do
  printf '#!/bin/sh\n' > "$BREW_PREFIX/bin/$command_name"
  chmod +x "$BREW_PREFIX/bin/$command_name"
done
cp "$BREW_PREFIX/bin/opencode" "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin/python$PYTHON_MINOR"
for command_name in python python3; do
  cp "$BREW_PREFIX/bin/opencode" "$BREW_PREFIX/opt/python@$PYTHON_MINOR/libexec/bin/$command_name"
done

for command_name in node npm npx; do
  printf '#!/bin/sh\n' > "$BREW_PREFIX/opt/node@$NODE_MAJOR/bin/$command_name"
  chmod +x "$BREW_PREFIX/opt/node@$NODE_MAJOR/bin/$command_name"
done
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# The stage links through the shared ensure_cli_symlink helper, exactly as
# setup.sh does — stage_fonts_terminal.sh defines only functions.
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_fonts_terminal.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_macos_cli.sh"

fail_test() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

# The stage is inert on Linux, including when called directly.
OS_KIND=linux stage_macos_cli >/dev/null
[[ ! -e "$HOME/.local/bin/node" ]] \
  || fail_test 'macOS CLI stage changed a Linux HOME'

OS_KIND=macos stage_macos_cli >/dev/null
for command_name in "${BREW_CLI_COMMANDS[@]}"; do
  [[ "$HOME/.local/bin/$command_name" -ef "$BREW_PREFIX/bin/$command_name" ]]
done
[[ "$HOME/.local/bin/python$PYTHON_MINOR" -ef "$BREW_PREFIX/opt/python@$PYTHON_MINOR/bin/python$PYTHON_MINOR" ]] || exit 1
for command_name in python python3; do
  [[ "$HOME/.local/bin/$command_name" -ef "$BREW_PREFIX/opt/python@$PYTHON_MINOR/libexec/bin/$command_name" ]]
done
for command_name in node npm npx; do
  [[ -L "$HOME/.local/bin/$command_name" ]] || exit 1
  [[ "$HOME/.local/bin/$command_name" -ef "$BREW_PREFIX/opt/node@$NODE_MAJOR/bin/$command_name" ]]
done

# Node 24 links migrate whether the old keg still exists or has been removed.
mkdir -p "$BREW_PREFIX/opt/node@24/bin"
cp "$BREW_PREFIX/bin/opencode" "$BREW_PREFIX/opt/node@24/bin/node"
cp "$BREW_PREFIX/bin/opencode" "$BREW_PREFIX/opt/node@24/bin/corepack"
for command_name in node npm npx corepack; do
  ln -sfn "$BREW_PREFIX/opt/node@24/bin/$command_name" "$HOME/.local/bin/$command_name"
done
OS_KIND=macos stage_macos_cli >/dev/null
for command_name in node npm npx; do
  [[ "$HOME/.local/bin/$command_name" -ef "$BREW_PREFIX/opt/node@$NODE_MAJOR/bin/$command_name" ]]
done
[[ ! -e "$HOME/.local/bin/corepack" && ! -L "$HOME/.local/bin/corepack" ]] || exit 1
# So do links into any other earlier keg.
ln -sfn "$BREW_PREFIX/opt/node@25/bin/node" "$HOME/.local/bin/node"
OS_KIND=macos stage_macos_cli >/dev/null
[[ "$HOME/.local/bin/node" -ef "$BREW_PREFIX/opt/node@$NODE_MAJOR/bin/node" ]] || exit 1

# Links to other providers are preserved.
ln -sfn /user/chosen/node "$HOME/.local/bin/node"
OS_KIND=macos stage_macos_cli >/dev/null 2>&1
[[ "$(readlink "$HOME/.local/bin/node")" == /user/chosen/node ]] || exit 1

# A user-owned command is preserved, never replaced by a keg link.
rm "$HOME/.local/bin/node"
printf '#!/bin/sh\n' > "$HOME/.local/bin/node"
chmod +x "$HOME/.local/bin/node"
OS_KIND=macos stage_macos_cli >/dev/null 2>&1
[[ ! -L "$HOME/.local/bin/node" ]] \
  || fail_test 'macOS CLI stage replaced a user-owned command'

printf 'macOS CLI tests: ok\n'
