#!/usr/bin/env bash
# tests/test_plan.sh — the plan turns apt's and Homebrew's simulations into
# items, and names the build dependency a baseline source build adds.
# shellcheck disable=SC2329 # stubs are called through sourced plan functions
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/manifest.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/upstream.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/plan.sh"

# apt-get -s, as apt 3.1 prints a transaction.
apt_output='NOTE: This is only a simulation!
Remv tmux [3.6a-1]
Inst libfoo1 (1.2-1 Ubuntu:26.04/resolute [amd64])
Inst git [1:2.50.1-1] (1:2.51.0-1 LP-PPA-git-core:26.04/resolute [amd64])
Conf libfoo1 (1.2-1 Ubuntu:26.04/resolute [amd64])'
[[ "$(plan_simulation_items "$apt_output")" \
  == $'remove\ttmux\ninstall\tlibfoo1 1.2-1\nupgrade\tgit 1:2.50.1-1 → 1:2.51.0-1' ]] || exit 1

# brew --dry-run, as Homebrew 7.0 prints formula and cask transactions.
brew_output='Warning: jq 1.8.2 is already installed and up-to-date.
To reinstall 1.8.2, run:
  brew reinstall jq
xz 5.8.4 is already installed but outdated (so it will be upgraded).
==> Would install 1 formula:
tmux 3.8 (626.8KB)
==> Downloading https://ghcr.io/v2/homebrew/core/tmux/manifests/sha256:4b77
Already downloaded: /cache/tmux.bottle_manifest.json
==> Would install 2 dependencies for tmux:
libevent  2.1.13_1
utf8proc  2.12.0
==> Would upgrade 1 formulae:
xz     5.8.4  -> 5.8.5   (809.4KB)
==> Would install 1 cask:
font-fira-code-nerd-font
==> Would upgrade 1 outdated package:
azure-cli 2.80.0 -> 2.81.0'
expected=$'install\ttmux 3.8
install\tlibevent 2.1.13_1 (dependency of tmux)
install\tutf8proc 2.12.0 (dependency of tmux)
upgrade\txz 5.8.4 → 5.8.5
install\tfont-fira-code-nerd-font
upgrade\tazure-cli 2.80.0 → 2.81.0'
[[ "$(plan_simulation_items "$brew_output")" == "$expected" ]] || exit 1

# Below x86-64-v3, a planned Apex install names the build dependency it adds.
linux_x86_64_v3_unavailable() { return 0; }
apt_package_installed() { return 1; }
[[ "$(plan_baseline_build apex)" == *"installs $APEX_YAML_BUILD_PACKAGE"*"removes it"* ]] || exit 1
apt_package_installed() { return 0; }
[[ "$(plan_baseline_build apex)" != *"$APEX_YAML_BUILD_PACKAGE"* ]] || exit 1

printf 'plan tests: ok\n'
