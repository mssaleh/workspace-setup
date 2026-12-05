#!/usr/bin/env bash
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
. "$TEST_ROOT/tests/helpers.sh"
TEST_NAME='dotfiles stage tests'

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-stage-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT

REPO_DIR=$TEST_ROOT
HOME="$TEST_TMP/home"
USER='test'
# Almost everything this stage does is platform-neutral: legacy-link repair,
# the git config merge, the npm config merge, idempotency across reruns. Only
# the zsh dotfiles and the Apple Container skill are macOS-owned, and verifying
# those needs a real brew and zsh. Rather than refuse to run at all without
# them — which is what hardcoding OS_KIND=macos plus `BREW_BIN=$(command -v
# brew)` did, dying on `set -e` before the first assertion — run as the host
# this actually is and assert the macOS-owned artifacts only where they exist.
if macos_tools_available; then
  OS_KIND=macos
  BREW_BIN=$(command -v brew)
elif [[ "$(host_os_kind)" == macos ]]; then
  test_skip 'macOS host without Homebrew or zsh'
else
  OS_KIND=linux
  BREW_BIN=''
fi
export REPO_DIR HOME USER OS_KIND BREW_BIN
mkdir -p "$HOME"
repo_dir() { printf '%s\n' "$REPO_DIR"; }

# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/os.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/config.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_dotfiles.sh"
if [[ "$OS_KIND" == macos ]]; then
  # shellcheck disable=SC1091
  . "$TEST_ROOT/scripts/stage_macos_container_config.sh"
fi
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_postflight.sh"

stage_dotfiles
[[ "$CONFIG_CONFLICT_COUNT" == 0 ]] || exit 1

# A previous setup-owned config is removed on upgrade and stays absent. An
# unrelated user config remains untouched.
printf 'managed old config\n' > "$HOME/.tmux.conf"
legacy_hash=$(config_sha256 "$HOME/.tmux.conf")
printf 'dotfiles/tmux.conf\t%s\n' "$legacy_hash" > "$TEST_TMP/old-hashes.tsv"
KNOWN_CONFIG_HASHES_FILE="$TEST_TMP/old-hashes.tsv" stage_dotfiles >/dev/null
[[ ! -e "$HOME/.tmux.conf" ]] || exit 1
printf 'user config\n' > "$HOME/.tmux.conf"
KNOWN_CONFIG_HASHES_FILE="$TEST_TMP/old-hashes.tsv" stage_dotfiles >/dev/null
[[ "$(cat "$HOME/.tmux.conf")" == 'user config' ]] || exit 1
rm "$HOME/.tmux.conf"

mkdir -p "$HOME/.local/bin" "$HOME/.cargo/bin"
printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/bin/uv"
printf '#!/bin/sh\nexit 0\n' > "$HOME/.cargo/bin/rustup"
chmod +x "$HOME/.local/bin/uv" "$HOME/.cargo/bin/rustup"
printf '%s\n' 'export PATH="$HOME/.cargo/bin:$PATH"' > "$HOME/.cargo/env"

cat > "$TEST_TMP/old-ds" <<'OLD_DS'
# ds: durable remote session. tmux on the host keeps its shells running through
# a dropped connection (not a host reboot); `ds <host>` again reattaches.
# Plain ssh: the ssh kitten types its setup data into this shell when the
# connection fails. -S none: a shared connection whose link died hangs the
# reattach until its keepalive gives up.
# -t: ssh gives a remote command no terminal otherwise.
# -D: detach every other client, including one a dropped connection left behind.
function ds() {
  if [ -z "$1" ]; then
    echo "usage: ds <host>" >&2
    return 2
  fi
  command ssh -S none -t "$1" tmux new -A -D -s main
}
OLD_DS
awk -v replacement="$TEST_TMP/old-ds" '
  /^# ds: attach to a persistent remote shell/ {
    while ((getline line < replacement) > 0) print line
    close(replacement)
    skip = 1
    next
  }
  skip && /^}$/ { skip = 0; next }
  !skip { print }
' "$HOME/.bashrc" > "$TEST_TMP/custom-bashrc"
printf '\n# user preference\n' >> "$TEST_TMP/custom-bashrc"
mv "$TEST_TMP/custom-bashrc" "$HOME/.bashrc"
stage_dotfiles >/dev/null
grep -Fq 'command ssh -S none -t -- "$1" zmx attach "$session"' "$HOME/.bashrc"
grep -Fq '# user preference' "$HOME/.bashrc"
! grep -Fq 'tmux new -A -D -s main' "$HOME/.bashrc"
cp "$TEST_ROOT/dotfiles/bashrc" "$HOME/.bashrc"
rm "$HOME/.local/bin/uv" "$HOME/.cargo/bin/rustup" "$HOME/.cargo/env"

# Bundled skills reach agents through the shared skill store. The copies
# earlier runs put in each agent's directory are removed when they are a
# shipped version and kept when the user edited them.
[[ ! -e "$HOME/.claude/skills/workspace-tools" ]] || exit 1
for agent_home in "$HOME/.claude" "$HOME/.codex" "$HOME/.config/opencode" "$HOME/.copilot"; do
  mkdir -p "$agent_home/skills/workspace-tools"
  cp "$TEST_ROOT/dotfiles/agents/skills/workspace-tools/SKILL.md" "$agent_home/skills/workspace-tools/SKILL.md"
done
printf '\nmy notes\n' >> "$HOME/.copilot/skills/workspace-tools/SKILL.md"
stage_dotfiles >/dev/null
for agent_home in "$HOME/.claude" "$HOME/.codex" "$HOME/.config/opencode"; do
  [[ ! -e "$agent_home/skills/workspace-tools" ]]
done
grep -Fq 'my notes' "$HOME/.copilot/skills/workspace-tools/SKILL.md"
rm -rf "$HOME/.copilot/skills/workspace-tools"

# Claude gets the shipped status line, and a user's own settings beside their
# profiles join the settings without replacing what is there.
[[ -x "$HOME/.claude/statusline.sh" ]] || exit 1
cmp "$TEST_ROOT/dotfiles/claude/statusline.sh" "$HOME/.claude/statusline.sh"
# A status line the user wrote is kept without counting as a conflict.
printf '#!/bin/sh\necho mine\n' > "$HOME/.claude/statusline.sh"
CONFIG_CONFLICT_COUNT=0
stage_dotfiles >/dev/null
[[ "$CONFIG_CONFLICT_COUNT" == 0 && "$(cat "$HOME/.claude/statusline.sh")" == "$(printf '#!/bin/sh\necho mine')" ]] || exit 1
cp "$TEST_ROOT/dotfiles/claude/statusline.sh" "$HOME/.claude/statusline.sh"
jq -e '.statusLine.command | contains("/statusline.sh")' "$HOME/.claude/settings.json" >/dev/null
mkdir -p "$HOME/.config/workspace-setup/agents"
printf '%s\n' '{"sandbox":{"network":{"allowedDomains":["*.example.com"]}},"theme":"light"}' \
  > "$HOME/.config/workspace-setup/agents/claude-settings.json"
# The settings.json here is still a shipped version, so the user's settings
# outrank its values; a value written into settings.json outranks both.
stage_dotfiles >/dev/null
jq -e '.sandbox.network.allowedDomains == ["*.example.com"] and .theme == "light"' "$HOME/.claude/settings.json" >/dev/null
jq '.theme = "dark"' "$HOME/.claude/settings.json" > "$TEST_TMP/settings.json" && mv "$TEST_TMP/settings.json" "$HOME/.claude/settings.json"
stage_dotfiles >/dev/null
jq -e '.theme == "dark"' "$HOME/.claude/settings.json" >/dev/null
# CONFIG_ADOPT gives the user's settings, then the shipped ones, precedence
# again, and a second run writes nothing.
CONFIG_ADOPT=all stage_dotfiles >/dev/null
jq -e '.theme == "light" and .model == "opus"' "$HOME/.claude/settings.json" >/dev/null
cp "$HOME/.claude/settings.json" "$TEST_TMP/settings.adopted"
CONFIG_ADOPT=all stage_dotfiles >/dev/null
cmp -s "$TEST_TMP/settings.adopted" "$HOME/.claude/settings.json"
[[ "$(find "$HOME/.claude" -maxdepth 1 -name 'settings.json.superseded.*' | wc -l | tr -d ' ')" == 1 ]] || exit 1
find "$HOME" -name '*.superseded.*' -prune -exec rm -rf {} +
# On a new settings.json the user's settings outrank the shipped ones.
mv "$HOME/.claude/settings.json" "$TEST_TMP/settings.json"
printf '%s\n' '{"model":"sonnet"}' > "$HOME/.config/workspace-setup/agents/claude-settings.json"
stage_dotfiles >/dev/null
jq -e '.model == "sonnet" and .effortLevel == "xhigh" and (.permissions.deny | index("Bash(pkill *)") != null)' \
  "$HOME/.claude/settings.json" >/dev/null
mv "$TEST_TMP/settings.json" "$HOME/.claude/settings.json"
rm -r "$HOME/.config/workspace-setup"

# Copilot takes the package-manager rules as a user hook, Antigravity as deny rules.
guard="$HOME/.copilot/hooks/workspace-setup-guardrails.sh"
jq -e '.hooks.preToolUse[0].matcher == "bash"' "$HOME/.copilot/hooks/workspace-setup-guardrails.json" >/dev/null
jq -e '.permissions.deny | index("command(apt-get install)") != null' \
  "$HOME/.gemini/antigravity-cli/settings.json" >/dev/null
# Both documented input shapes: toolArgs as a JSON string, and Claude-style tool_input.
[[ "$(printf '%s' '{"toolName":"bash","toolArgs":"{\"command\":\"cd app && brew install foo\"}"}' \
  | sh "$guard" | jq -r .permissionDecision)" == deny ]]
[[ "$(printf '%s' '{"tool_name":"bash","tool_input":{"command":"snap refresh foo"}}' \
  | sh "$guard" | jq -r .permissionDecision)" == deny ]]
[[ -z "$(printf '%s' '{"toolName":"bash","toolArgs":"{\"command\":\"brew list\"}"}' | sh "$guard")" ]] || exit 1
first_mutations=$((CONFIG_INSTALLED_COUNT + CONFIG_MIGRATED_COUNT + CONFIG_UPGRADED_COUNT + CONFIG_MERGED_COUNT))
((first_mutations > 0))

while IFS= read -r path; do
  [[ ! -L "$path" ]]
done < <(find "$HOME" -type l -o -type f)

# A second run must make no further file-install mutations and no conflicts.
stage_dotfiles
second_mutations=$((CONFIG_INSTALLED_COUNT + CONFIG_MIGRATED_COUNT + CONFIG_UPGRADED_COUNT + CONFIG_MERGED_COUNT))
[[ "$second_mutations" == "$first_mutations" ]] || exit 1
[[ "$CONFIG_CONFLICT_COUNT" == 0 ]] || exit 1

# Reproduce the failed temporary-checkout layout across the complete config
# tree, including generated Git/Container files, then verify one-run repair.
legacy_count=0
while IFS= read -r -d '' path; do
  rm -f "$path"
  ln -s /tmp/workspace-setup/dotfiles/broken "$path"
  legacy_count=$((legacy_count + 1))
done < <(find "$HOME" -type f -print0)
stage_dotfiles
[[ "$CONFIG_MIGRATED_COUNT" == "$legacy_count" ]] || exit 1
while IFS= read -r -d '' path; do
  [[ ! -L "$path" ]]
done < <(find "$HOME" -type l -print0)

# A byte-different shell file that already provides the required clean-shell
# PATH behavior is semantically compliant and remains user-owned.
mkdir -p "$HOME/.local/bin"
mkdir -p "$HOME/.cargo/bin"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$HOME/.local/bin/uv"
chmod +x "$HOME/.local/bin/uv"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$HOME/.cargo/bin/rustup"
chmod +x "$HOME/.cargo/bin/rustup"
# shellcheck disable=SC2016 # literal content for the fixture's future shell
printf '%s\n' 'export PATH="$HOME/.cargo/bin:$PATH"' > "$HOME/.cargo/env"
printf '\n# user customization\n' >> "$HOME/.bashrc"
stage_dotfiles
[[ "$CONFIG_CONFLICT_COUNT" == 0 ]] || exit 1
grep -Fq '# user customization' "$HOME/.bashrc"

# ~/.npmrc must go through the semantic merge, not a rewrite. Asserting on the
# merge function alone would not catch the stage forgetting to pass it, which
# is the mistake that silently destroys a user's registry and auth token.
printf '%s\n' 'registry=https://npm.example.com/' '//npm.example.com/:_authToken=secret' > "$HOME/.npmrc"
CONFIG_CONFLICT_COUNT=0
stage_dotfiles
[[ "$CONFIG_CONFLICT_COUNT" == 0 ]] || exit 1
grep -Fxq 'registry=https://npm.example.com/' "$HOME/.npmrc"
grep -Fxq '//npm.example.com/:_authToken=secret' "$HOME/.npmrc"
grep -Eq '^prefix=' "$HOME/.npmrc"
grep -Eq '^cache=' "$HOME/.npmrc"
# The prefix ~/.bashrc exports and the prefix npm is configured with must agree,
# or `npm i -g` installs somewhere that is not on PATH.
npmrc_prefix=$(sed -n 's/^prefix=//p' "$HOME/.npmrc")
[[ "$npmrc_prefix" == "$HOME/.npm/packages" ]] || exit 1
# Re-running appends nothing.
stage_dotfiles
[[ "$(grep -c '^prefix=' "$HOME/.npmrc")" == 1 ]] || exit 1
[[ "$(grep -c '^cache=' "$HOME/.npmrc")" == 1 ]] || exit 1
[[ "$(grep -c '^registry=' "$HOME/.npmrc")" == 1 ]] || exit 1

# A caller's Git environment must not redirect inspection or writes away from
# the concrete ~/.gitconfig target this stage promises to converge.
redirected_gitconfig="$TEST_TMP/redirected.gitconfig"
git config -f "$redirected_gitconfig" user.name 'External Config'
redirected_before=$(config_sha256 "$redirected_gitconfig")
export GIT_CONFIG_GLOBAL="$redirected_gitconfig"
git config -f "$HOME/.gitconfig" --unset init.defaultBranch
stage_dotfiles
[[ "$(git config -f "$HOME/.gitconfig" --get init.defaultBranch)" == main ]] || exit 1
[[ "$(config_sha256 "$redirected_gitconfig")" == "$redirected_before" ]] || exit 1
unset GIT_CONFIG_GLOBAL

# Pushes are rewritten onto SSH so a session that cannot reach the macOS
# Keychain can still authenticate. Only the push URL: rewriting fetch too would
# break anonymous cloning on a host whose key is not on GitHub yet.
[[ "$(git config -f "$HOME/.gitconfig" --get 'url.git@github.com:.pushInsteadOf')" == 'https://github.com/' ]] || exit 1
[[ -z "$(git config -f "$HOME/.gitconfig" --get 'url.git@github.com:.insteadOf' 2>/dev/null || true)" ]] || exit 1

# Reapplying must not accumulate duplicate rewrite rules.
stage_dotfiles
[[ "$(git config -f "$HOME/.gitconfig" --get-all 'url.git@github.com:.pushInsteadOf' | wc -l | tr -d ' ')" == 1 ]] || exit 1

# The merge path matters more than the generate path here: an already-configured
# machine is exactly the one that has been failing to push over ssh. Removing
# the rule from an existing ~/.gitconfig must restore it.
git config -f "$HOME/.gitconfig" --unset-all 'url.git@github.com:.pushInsteadOf'
stage_dotfiles
[[ "$(git config -f "$HOME/.gitconfig" --get 'url.git@github.com:.pushInsteadOf')" == 'https://github.com/' ]] || exit 1

# A rewrite the user chose for themselves is left alone rather than replaced.
git config -f "$HOME/.gitconfig" --unset-all 'url.git@github.com:.pushInsteadOf'
git config -f "$HOME/.gitconfig" 'url.git@github.com:.pushInsteadOf' 'https://github.com/mssaleh/'
stage_dotfiles
[[ "$(git config -f "$HOME/.gitconfig" --get 'url.git@github.com:.pushInsteadOf')" == 'https://github.com/mssaleh/' ]] || exit 1
# CONFIG_ADOPT gives it setup's value, also when the key holds several values.
git config -f "$HOME/.gitconfig" --add 'url.git@github.com:.pushInsteadOf' 'https://github.com/other/'
CONFIG_ADOPT=all stage_dotfiles >/dev/null
[[ "$(git config -f "$HOME/.gitconfig" --get-all 'url.git@github.com:.pushInsteadOf')" == 'https://github.com/' ]] || exit 1
git config -f "$HOME/.gitconfig".superseded.* --get-all 'url.git@github.com:.pushInsteadOf' | grep -Fxq 'https://github.com/other/'
find "$HOME" -name '*.superseded.*' -prune -exec rm -rf {} +

# gh writes GitHub's helper itself, naming its provider path. The same gh
# reached through the command-selection link is a second spelling, which
# converges into that one entry instead of accumulating beside it.
if gh_provider=$(command -v gh 2>/dev/null); then
  selection="$HOME/.local/share/workspace-setup/bin"
  mkdir -p "$selection"
  ln -s "$gh_provider" "$selection/gh"
  for host in github.com gist.github.com; do
    git config -f "$HOME/.gitconfig" --add "credential.https://$host.helper" "!$selection/gh auth git-credential"
  done
  PATH="$selection:$PATH" stage_git_config "$REPO_DIR" >/dev/null
  for host in github.com gist.github.com; do
    [[ "$(git config -f "$HOME/.gitconfig" --get-all "credential.https://$host.helper")" \
      == "$(printf '\n!%s auth git-credential' "$gh_provider")" ]]
  done
  rm -r "$selection"
else
  printf 'SKIP: GitHub credential helper (gh is not installed)\n'
fi

# ── Linux is bash-only ─────────────────────────────────────────────────────
# Checked by running the Linux path rather than by reading the guards, and run
# on every host — a Mac has to be able to catch a change that would ship zsh to
# Linux. Nothing here needs zsh to be installed, because the assertion is that
# no zsh file is produced. A zsh dotfile on a Linux host would be worse than
# none: the shell would exist with no configuration behind it.
(
  linux_home="$TEST_TMP/linux-only-home"
  mkdir -p "$linux_home"
  HOME="$linux_home"
  # shellcheck disable=SC2030 # confined to this subshell on purpose
  OS_KIND=linux
  BREW_BIN=''
  export HOME OS_KIND BREW_BIN
  stage_dotfiles >/dev/null 2>&1

  # The names are collected rather than counted. BSD wc pads its number to a
  # fixed width, so a count compared as a string is never equal to 0 on macOS
  # and this assertion fails on every Mac regardless of what the stage did.
  # Holding the list also means the failure can name the files without running
  # find a second time.
  produced=$(find "$linux_home" \( -name '.zsh*' -o -name 'zsh*' \) -print)
  if [[ -n "$produced" ]]; then
    printf 'FAIL: the Linux path produced zsh files:\n' >&2
    printf '%s\n' "$produced" >&2
    exit 1
  fi
  # It must still have done its real work, or the check above passes vacuously.
  [[ -f "$linux_home/.bashrc" && -f "$linux_home/.profile" ]] || {
    printf 'FAIL: the Linux path produced no bash dotfiles either\n' >&2
    exit 1
  }

  # Postflight must not go looking for zsh files on Linux; each one it lists is
  # a file it will report as missing.
  #
  # The output is captured before being searched, rather than piped into
  # `grep -q`. Under `set -o pipefail` that pipeline reports failure even on a
  # match: grep closes the pipe as soon as it matches, postflight_configs dies
  # of SIGPIPE, and pipefail takes the pipeline's status from it — so the `if`
  # never fires and the check silently passes no matter what.
  # shellcheck disable=SC2034 # counters read by the sourced postflight function
  POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
  configs_report=$(postflight_configs 2>&1 || true)
  if grep -qi 'zsh' <<< "$configs_report"; then
    printf 'FAIL: Linux postflight checks for zsh configuration:\n' >&2
    grep -i 'zsh' <<< "$configs_report" >&2
    exit 1
  fi
) || exit 1

(
  HOME="$TEST_TMP/native-agent-homes"
  CLAUDE_CONFIG_DIR="$HOME/claude"
  CODEX_HOME="$HOME/codex"
  XDG_CONFIG_HOME="$HOME/config"
  OPENCODE_CONFIG="$XDG_CONFIG_HOME/opencode/opencode.json"
  SKIP_SSH=1
  CLAUDE_HOME="$HOME/plugin-and-skill-home"
  export HOME CLAUDE_CONFIG_DIR CLAUDE_HOME CODEX_HOME XDG_CONFIG_HOME OPENCODE_CONFIG SKIP_SSH
  mkdir -p "$(dirname "$OPENCODE_CONFIG")"
  printf '{"user_setting":true}\n' > "$OPENCODE_CONFIG"
  CONFIG_CONFLICT_COUNT=0
  stage_dotfiles >/dev/null
  [[ "$CONFIG_CONFLICT_COUNT" == 0 ]] || exit 1
  [[ -f "$CLAUDE_CONFIG_DIR/settings.json" && -f "$CODEX_HOME/rules/default.rules" ]] || exit 1
  [[ ! -e "$HOME/.claude/settings.json" && ! -e "$HOME/.codex/rules/default.rules" ]] || exit 1
  [[ ! -e "$CLAUDE_HOME/settings.json" ]] || exit 1
  [[ ! -e "$HOME/.config/opencode/opencode.jsonc" ]] || exit 1
  jq -e '.user_setting == true and .permission.bash["apt-get install *"] == "deny"' \
    "$OPENCODE_CONFIG" >/dev/null
  configs_report=$(postflight_configs 2>&1)
  grep -Fq 'agent package-mutation guardrails are present' <<< "$configs_report"
) || exit 1

# The shared store, reached through a linked skill or a linked skills
# directory, is never mistaken for a copy to retire.
SHARED_HOME="$TEST_TMP/shared-home"
HOME="$SHARED_HOME"
export HOME
shared_store="$SHARED_HOME/.agents/skills/apple-container-amd64"
mkdir -p "$shared_store/scripts" "$SHARED_HOME/.claude/skills" "$SHARED_HOME/.config/opencode"
cp "$TEST_ROOT/dotfiles/agents/skills/apple-container-amd64/SKILL.md" "$shared_store/SKILL.md"
cp "$TEST_ROOT/dotfiles/agents/skills/apple-container-amd64/scripts/optimize-builder.sh" \
  "$shared_store/scripts/optimize-builder.sh"
ln -s "$shared_store" "$SHARED_HOME/.claude/skills/apple-container-amd64"
mkdir -p "$SHARED_HOME/.codex"
ln -s "$SHARED_HOME/.agents/skills" "$SHARED_HOME/.codex/skills"
CONFIG_CONFLICT_COUNT=0
stage_dotfiles >/dev/null
[[ "$CONFIG_CONFLICT_COUNT" == 0 ]] || exit 1
[[ -L "$SHARED_HOME/.claude/skills/apple-container-amd64" ]] || exit 1
[[ -x "$shared_store/scripts/optimize-builder.sh" ]] || exit 1

printf 'dotfiles stage tests: ok\n'
