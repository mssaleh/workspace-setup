#!/usr/bin/env bash
# scripts/stage_postflight.sh — one cross-stage verification pass.
# shellcheck disable=SC2153 # NODE_MAJOR and friends come from lib/manifest.sh

# shellcheck source=lib/agents/paths.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/agents/paths.sh"

POSTFLIGHT_PASSES=0
POSTFLIGHT_FAILURES=0

postflight_pass() {
  POSTFLIGHT_PASSES=$((POSTFLIGHT_PASSES + 1))
  ok "$*"
}

postflight_fail() {
  POSTFLIGHT_FAILURES=$((POSTFLIGHT_FAILURES + 1))
  warn "$*"
}

# Ubuntu headless setup verifies an actual Chrome launch. Elsewhere, report
# browser discovery without opening one.
postflight_agent_browser() {
  local tool status report
  if [[ "${OS_KIND:-}" == macos ]]; then tool="$BREW_PREFIX/bin/agent-browser"
  else tool="$HOME/.npm/packages/bin/agent-browser"; fi
  if ! "$tool" --version </dev/null >/dev/null 2>&1; then
    postflight_fail "agent-browser does not run from $tool"
    return 0
  fi
  if ubuntu_headless_browser; then
    # agent-browser 0.45 reports a completed launch under launch.elapsed.
    report=$("$tool" doctor --offline --json </dev/null) || true
    if jq -e 'any(.checks[]?; .id == "launch.elapsed" and .status == "pass")' <<< "$report" >/dev/null; then
      postflight_pass "agent-browser launched headless Chrome"
    else
      postflight_pass "agent-browser runs"
      warn "agent-browser could not launch headless Chrome"
      jq -r '.checks[]? | select((.id | startswith("launch.")) and .status == "fail") | .message' <<< "$report"
    fi
    return 0
  fi
  status=$("$tool" doctor --offline --quick --json </dev/null 2>/dev/null \
    | jq -r '.checks[]? | select(.id == "chrome.installed") | .status' 2>/dev/null)
  if [[ "$status" == pass ]]; then
    postflight_pass "agent-browser runs and finds a Chrome"
  else
    postflight_pass "agent-browser runs"
    warn "agent-browser finds no Chrome; run: agent-browser install"
  fi
}

# A line that explains or remedies the failure above it. Not counted: a check
# that has already failed should not fail twice for saying what to do about it.
postflight_note() {
  warn "$*"
}

# Duplicates config_file_mode; this stage is sourced and tested without lib/.
postflight_mode() {
  if [[ "${OS_KIND:-}" == macos ]]; then
    stat -f '%Lp' "$1" 2>/dev/null
  else
    stat -c '%a' "$1" 2>/dev/null
  fi
}

postflight_kitty_display_backend() {
  local config="$1" configured
  configured=$(awk '
    $1 == "linux_display_server" { value = $2 }
    END { print value }
  ' "$config" 2>/dev/null)
  configured=${configured:-auto}

  case "$configured" in
    auto|wayland|x11)
      postflight_pass "kitty Linux display backend is valid ($configured)"
      ;;
    *)
      postflight_fail "kitty platform.conf has an invalid linux_display_server value: $configured"
      ;;
  esac
}

postflight_kitty_desktop_entry() {
  [[ -f "$1" && -r "$1" ]] || return 1
  KITTY_EXEC="$2" awk '
    /^\[/ { main = ($0 == "[Desktop Entry]") }
    main && /^Exec=/ { executable = substr($0, 6) }
    END { exit(executable != ENVIRON["KITTY_EXEC"]) }
  ' "$1"
}

# True when apt offers no nodejs outside NodeSource. `apt-cache policy` prints
# one priority line per candidate version; anything not from deb.nodesource.com
# has to be below zero for the NodeSource build to be the only option apt will
# ever install or upgrade to.
postflight_nodejs_is_nodesource_only() {
  command -v apt-cache >/dev/null 2>&1 || return 1
  apt-cache policy nodejs 2>/dev/null | awk '
    /^ *(\*\*\*)? *[0-9]/ && $0 !~ /^ +[0-9]+ / { priority = ($1 == "***") ? $3 : $2; next }
    /deb\.nodesource\.com/ { next }
    /^ +[0-9]+ +http/ && priority + 0 >= 0 { rogue = 1 }
    END { exit rogue ? 1 : 0 }
  '
}

# postflight_parity_command <name> <expected artifact path>
# The command resolves, and it resolves to the upstream artifact this setup
# installs rather than a same-named program: check both path and publisher.
postflight_parity_command() {
  local name="$1" expected="$2" resolved
  resolved=$(cli_command_path "$name")
  if [[ -z "$resolved" ]]; then
    postflight_fail "$name is not on PATH"
  elif [[ -e "$expected" && "$resolved" -ef "$expected" ]]; then
    if upstream_binary_identifies "$name" "$expected"; then
      postflight_pass "$name resolves to the upstream artifact macOS also gets"
    else
      postflight_fail "$name at $expected does not identify itself as the declared publisher's tool"
    fi
  else
    postflight_fail "$name resolves to ${resolved}, not the upstream artifact at $expected"
  fi
}

postflight_xterm_kitty_terminfo() {
  # Ignore Kitty's private TERMINFO export. SSH, sudo, and detached sessions
  # must be able to resolve the entry from the ordinary ncurses search path.
  if command -v infocmp >/dev/null 2>&1 && (
      unset TERMINFO TERMINFO_DIRS
      infocmp xterm-kitty >/dev/null 2>&1
    ); then
    postflight_pass "xterm-kitty terminfo is available to headless SSH sessions"
  else
    postflight_fail "xterm-kitty terminfo is unavailable outside Kitty's private environment"
  fi
}

# postflight_apparmor_attachments [profile-dir] — no two profiles may claim the
# same executable.
#
# Vendor postinsts write profiles into /etc/apparmor.d themselves. A duplicate
# attachment leaves the executable unconfined even when both profiles load.
#
# Compares the `profile <name> <attachment>` form literally: brace alternations
# can overlap without matching textually, and a false pass beats a false alarm.
postflight_apparmor_attachments() {
  local dir="${1:-/etc/apparmor.d}"
  [[ "$OS_KIND" == linux ]] || return 0
  [[ -d "$dir" ]] || return 0

  # Top-level regular files only: disable/ holds symlinks to switched-off
  # profiles, which are not a second claim on the executable.
  local profile pairs collisions
  pairs=$(
    for profile in "$dir"/*; do
      [[ -f "$profile" && ! -L "$profile" && ! -e "$dir/disable/${profile##*/}" ]] || continue
      awk -v name="${profile##*/}" \
        '/^profile[ \t]/ && $3 ~ /^\// { print $3 "\t" name }' "$profile" 2>/dev/null
    done
  )

  collisions=$(printf '%s\n' "$pairs" | awk -F '\t' '
    NF == 2 && !seen[$1 FS $2]++ { claimants[$1] = claimants[$1] " " $2; count[$1]++ }
    END { for (a in count) if (count[a] > 1) print a "\t" substr(claimants[a], 2) }
  ' | sort)

  if [[ -z "$collisions" ]]; then
    postflight_pass "no two AppArmor profiles claim the same executable"
    return 0
  fi

  local attachment claimants
  while IFS=$'\t' read -r attachment claimants; do
    [[ -n "$attachment" ]] || continue
    postflight_fail "AppArmor profiles collide on $attachment: $claimants"
    postflight_note "  inspect package ownership and rerun setup to converge supported profiles"
  done <<< "$collisions"
}

postflight_apparmor_edge() {
  [[ "$OS_KIND" == linux ]] || return 0
  local native=${1:-/etc/apparmor.d/msedge}
  local copied=${2:-/etc/apparmor.d/microsoft-edge-stable}
  local source=${3:-/opt/microsoft/msedge/apparmor.d/microsoft-edge-stable}
  [[ -f "$native" ]] || return 0
  dpkg-query -W -f='${Status}' microsoft-edge-stable 2>/dev/null \
    | grep -Fxq 'install ok installed' || return 0
  local actual profiles native_label vendor_error
  actual=$(dpkg-divert --truename "$source") || {
    postflight_fail "cannot inspect Edge's AppArmor source diversion"
    return
  }
  if [[ "$actual" != "${source}.disabled" || -e "$copied" ]]; then
    postflight_fail "Edge's vendor profile can still conflict with Ubuntu's msedge profile"
    return
  fi
  if profiles=$(sudo -n aa-status --json 2>/dev/null); then
    if jq -e '.profiles.msedge and (.profiles["microsoft-edge-stable"] | not)' \
        <<< "$profiles" >/dev/null 2>&1; then
      postflight_pass "Ubuntu's msedge profile is loaded without the conflicting vendor profile"
    else
      postflight_fail "Edge's effective AppArmor profile is not Ubuntu's msedge profile alone"
    fi
    return
  fi

  # aa-exec can probe named loaded profiles without reading the privileged
  # profile list. Distinguish an absent vendor profile from a denied probe.
  if ! command -v aa-exec >/dev/null 2>&1; then
    postflight_fail "cannot inspect loaded AppArmor profiles"
    return
  fi
  native_label=$(aa-exec -p msedge -- /bin/cat /proc/self/attr/current 2>/dev/null) || native_label=
  if ! grep -Eq '(^|//&)msedge(//&|[[:space:]])' <<< "$native_label"; then
    postflight_fail "Ubuntu's msedge profile is not active"
    return
  fi
  if vendor_error=$(LC_ALL=C aa-exec -p microsoft-edge-stable -- /bin/true 2>&1); then
    postflight_fail "Edge's conflicting vendor profile is still loaded"
  elif [[ "$vendor_error" == *"profile 'microsoft-edge-stable' does not exist"* ]]; then
    postflight_pass "Ubuntu's msedge profile is loaded without the conflicting vendor profile"
  else
    postflight_fail "cannot inspect the loaded Edge vendor profile: $vendor_error"
  fi
}

postflight_legacy_tmux() {
  if [[ "$PKGMGR" == brew ]]; then
    if pkg_installed tmux; then
      postflight_fail "legacy tmux package is still installed"
    else
      postflight_pass "legacy tmux package is absent"
    fi
  elif apt_package_installed tmux; then
    if dpkg --get-selections tmux 2>/dev/null | awk '$2 == "hold" { found = 1 } END { exit !found }'; then
      postflight_pass "tmux is retained by an explicit package hold"
      return
    fi
    local removals
    if ! removals=$("$PKGMGR" -s remove tmux | apt_removal_names); then
      postflight_fail "could not inspect the retained tmux package's dependencies"
    elif [[ -n "$removals" && "$removals" != tmux ]]; then
      postflight_pass "tmux is retained to preserve its reverse dependencies"
    else
      postflight_fail "legacy tmux package is still installed"
    fi
  else
    postflight_pass "legacy tmux package is absent"
  fi
}

postflight_durable_ssh() {
  local definition
  definition=$(env -i HOME="$HOME" USER="${USER:-$(id -un)}" TERM=dumb \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/bash --noprofile --rcfile "$HOME/.bashrc" -ic 'declare -f ds' 2>/dev/null) || definition=""
  if grep -Eq 'zmx[[:space:]]+attach' <<< "$definition" \
      && ! grep -Eq '(^|[^[:alnum:]_])tmux([[:space:]]|$)' <<< "$definition"; then
    postflight_pass "bash ds attaches through zmx"
  else
    postflight_fail "bash ds does not attach through zmx"
  fi
  [[ "$OS_KIND" == macos ]] || return 0
  # shellcheck disable=SC2016 # expanded by the child zsh process
  definition=$(env -i HOME="$HOME" USER="${USER:-$(id -un)}" TERM=dumb \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/zsh -dfc 'source "$HOME/.zshenv"; source "$HOME/.zshrc"; functions ds' 2>/dev/null) \
    || definition=""
  if grep -Eq 'zmx[[:space:]]+attach' <<< "$definition" \
      && ! grep -Eq '(^|[^[:alnum:]_])tmux([[:space:]]|$)' <<< "$definition"; then
    postflight_pass "zsh ds attaches through zmx"
  else
    postflight_fail "zsh ds does not attach through zmx"
  fi
}

postflight_desktop_ssh_agent() {
  local expected_socket="$1" advertised_socket="$2"
  if [[ -z "$advertised_socket" ]]; then
    info "the desktop user manager advertises no SSH agent socket"
  elif [[ "$advertised_socket" == "$expected_socket" ]]; then
    postflight_pass "GUI applications inherit the OpenSSH agent socket"
  else
    info "desktop applications use a separate SSH agent ($advertised_socket); SSH sessions remain independent"
  fi
}

postflight_configs() {
  local claude_home codex_home copilot_home antigravity_home opencode_config opencode_json
  claude_home=$(claude_config_home)
  codex_home=$(agent_home codex)
  copilot_home=$(agent_home github-copilot)
  antigravity_home=$(agent_home antigravity)
  opencode_config=$(opencode_config_path opencode.jsonc)
  local files=(
    "$HOME/.bashrc"
    "$HOME/.bash_profile"
    "$HOME/.profile"
    "$HOME/.inputrc"
    "$HOME/.nanorc"
    "$HOME/.gitconfig"
    "$HOME/.npmrc"
    "$HOME/.ssh/config"
    "$HOME/.config/kitty/kitty.conf"
    "$HOME/.config/kitty/platform.conf"
    "$HOME/.config/kitty/current-theme.conf"
    "$HOME/.config/kitty/ssh.conf"
    "$HOME/.config/kitty/startup.session"
    "$HOME/.config/bat/config"
    "$HOME/.config/bat/themes/Catppuccin Mocha.tmTheme"
    "$HOME/.config/yazi/yazi.toml"
    "$HOME/.config/yazi/keymap.toml"
    "$HOME/.config/gh/config.yml"
    "$opencode_config"
    "$HOME/.config/direnv/direnvrc"
    "$HOME/.config/shell/README"
    "$HOME/.config/uv/uv.toml"
    "$claude_home/settings.json"
    "$claude_home/statusline.sh"
    "$codex_home/rules/default.rules"
    "$copilot_home/hooks/workspace-setup-guardrails.json"
    "$copilot_home/hooks/workspace-setup-guardrails.sh"
    "$antigravity_home/antigravity-cli/settings.json"
    "$HOME/.local/share/bash-completion/completions/himalaya"
  )
  if [[ "$OS_KIND" == macos ]]; then
    files+=(
      "$HOME/.zshenv"
      "$HOME/.zprofile"
      "$HOME/.zshrc"
      "$HOME/.local/share/zsh/site-functions/_himalaya"
    )
    [[ -z "${SKIP_CONTAINER:-}" ]] && files+=("$HOME/.config/container/config.toml")
  else
    files+=("$HOME/.config/environment.d/10-ssh-agent.conf")
  fi

  local bad=() file
  for file in "${files[@]}"; do
    if [[ ! -f "$file" || ! -r "$file" || -L "$file" ]]; then
      bad+=("$file")
    fi
  done
  if ((${#bad[@]} == 0)); then
    postflight_pass "all baseline configs are ordinary, readable files"
  else
    postflight_fail "configuration targets missing or still symlinked: ${bad[*]}"
  fi

  if git config -f "$HOME/.gitconfig" --list >/dev/null 2>&1; then
    postflight_pass "$HOME/.gitconfig parses"
  else
    postflight_fail "$HOME/.gitconfig does not parse"
  fi
  if opencode_json=$(config_json_read "$opencode_config") \
      && jq empty "$claude_home/settings.json" "$copilot_home/hooks/workspace-setup-guardrails.json" \
        "$antigravity_home/antigravity-cli/settings.json" >/dev/null 2>&1; then
    postflight_pass "agent JSON configuration parses"
  else
    postflight_fail "one or more agent JSON configs do not parse"
  fi
  if jq -e '
      (.permissions.deny | index("Bash(brew install *)")) != null and
      (.permissions.deny | index("Bash(apt-get install *)")) != null
    ' "$claude_home/settings.json" >/dev/null 2>&1 \
      && jq -e --slurpfile baseline "$(repo_dir)/dotfiles/config/opencode/opencode.jsonc" '
        # Every shipped command has a rule; one the user set is theirs to keep.
        ($baseline[0].permission.bash | keys) as $required |
        if has("permissions") then
          ((.permissions | type) == "array") and
          ($required - [.permissions[] | select(.action == "shell") | .resource] == [])
        else
          ((.permission.bash | type) == "object") and ($required - (.permission.bash | keys) == [])
        end
      ' <<< "$opencode_json" >/dev/null 2>&1 \
      && grep -Fq 'pattern = ["brew", "install"]' "$codex_home/rules/default.rules" \
      && grep -Fq 'pattern = ["apt-get", "install"]' "$codex_home/rules/default.rules" \
      && jq -e '[.hooks.preToolUse[]?.bash] | index("sh \"$COPILOT_HOOK_DIR/workspace-setup-guardrails.sh\"") != null' \
        "$copilot_home/hooks/workspace-setup-guardrails.json" >/dev/null 2>&1 \
      && jq -e '
        (.permissions.deny | index("command(brew install)")) != null and
        (.permissions.deny | index("command(apt-get install)")) != null
      ' "$antigravity_home/antigravity-cli/settings.json" >/dev/null 2>&1; then
    postflight_pass "agent package-mutation guardrails are present"
  else
    postflight_fail "one or more agent package-mutation guardrails are missing"
  fi
  if ssh -G -F "$HOME/.ssh/config" localhost >/dev/null 2>&1; then
    postflight_pass "SSH configuration parses"
  else
    postflight_fail "$HOME/.ssh/config does not parse"
  fi
  if [[ -z "${SKIP_SSH:-}" ]]; then
    if [[ -f "$HOME/.ssh/id_ed25519" && -f "$HOME/.ssh/id_ed25519.pub" \
          && "$(postflight_mode "$HOME/.ssh")" == 700 \
          && "$(postflight_mode "$HOME/.ssh/id_ed25519")" == 600 \
          && "$(postflight_mode "$HOME/.ssh/id_ed25519.pub")" == 600 \
          && "$(postflight_mode "$HOME/.ssh/config")" == 600 ]]; then
      postflight_pass "SSH keypair and permissions are complete"
    else
      postflight_fail "SSH keypair is missing or ~/.ssh permissions are unsafe"
    fi
  fi
  if [[ "$OS_KIND" == macos && -z "${SKIP_CONTAINER:-}" ]]; then
    if grep -Eq '^\[build\][[:space:]]*$' "$HOME/.config/container/config.toml" \
        && grep -Eq '^\[registry\][[:space:]]*$' "$HOME/.config/container/config.toml"; then
      postflight_pass "Apple Container configuration has build and registry sections"
    else
      postflight_fail "Apple Container configuration is incomplete"
    fi
  fi
  postflight_git_tools
}

# ~/.gitconfig hands paging and interactive diffs to delta. A command that does
# not resolve makes every `git log` and `git diff` in a terminal fail.
postflight_git_tools() {
  local key value missing=""
  for key in core.pager interactive.diffFilter; do
    value=$(git config --global --get "$key" 2>/dev/null || true)
    value=${value%% *}
    [[ -n "$value" ]] || continue
    [[ " $missing " == *" $value "* ]] && continue
    [[ -n "$(postflight_login_path_resolve "$value")" ]] || missing="$missing $value"
  done
  if [[ -z "$missing" ]]; then
    postflight_pass "the pager and diff filter ~/.gitconfig names are on the login PATH"
  else
    postflight_fail "$HOME/.gitconfig names commands that are not on the login PATH:$missing"
  fi
}

postflight_ssh_agent() {
  [[ -z "${SKIP_SSH:-}" ]] || return 0
  [[ "$OS_KIND" == linux ]] || return 0

  local unit expected_socket runtime_dir fingerprint
  if [[ -f /usr/lib/systemd/user/ssh-agent.socket ]]; then
    unit=ssh-agent.socket
  elif [[ -f /usr/lib/systemd/user/ssh-agent.service ]]; then
    unit=ssh-agent.service
  else
    postflight_fail "no systemd user OpenSSH agent unit is installed"
    return 0
  fi

  if systemctl --user is-enabled "$unit" >/dev/null 2>&1 \
      && systemctl --user is-active "$unit" >/dev/null 2>&1; then
    postflight_pass "$unit is enabled and active"
  else
    postflight_fail "$unit is not both enabled and active"
  fi

  runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  expected_socket="$runtime_dir/openssh_agent"
  if [[ -S "$expected_socket" ]]; then
    postflight_pass "OpenSSH agent socket exists at $expected_socket"
  else
    postflight_fail "OpenSSH agent socket is missing at $expected_socket"
  fi

  if loginctl show-user "$USER" 2>/dev/null | grep -q '^Linger=yes'; then
    postflight_pass "loginctl linger keeps the user agent available after logout"
  else
    postflight_fail "loginctl linger is disabled for $USER"
  fi

  # A desktop session can advertise a separate agent to GUI applications. That
  # manager environment is independent of incoming SSH sessions: sshd supplies
  # forwarded sockets directly, and the shell startup files preserve them.
  local advertised_socket
  advertised_socket=$(systemctl --user show-environment 2>/dev/null \
    | sed -n 's/^SSH_AUTH_SOCK=//p')
  postflight_desktop_ssh_agent "$expected_socket" "$advertised_socket"

  fingerprint=$(ssh-keygen -lf "$HOME/.ssh/id_ed25519.pub" 2>/dev/null \
    | awk 'NR == 1 { print $2; exit }')
  if [[ -n "$fingerprint" ]] \
      && SSH_AUTH_SOCK="$expected_socket" ssh-add -l 2>/dev/null \
        | awk -v wanted="$fingerprint" '$2 == wanted { found = 1 } END { exit !found }'; then
    postflight_pass "default SSH identity is loaded in the OpenSSH agent"
  else
    postflight_fail "default SSH identity is not loaded in the OpenSSH agent"
  fi
}

# Homebrew formulae and casks are verified by postflight_macos_packages, which
# also knows the host role and the narrow macOS skip controls.
postflight_packages() {
  [[ "$OS_KIND" == linux ]] || return 0

  local missing=() pkg
  for pkg in "${PACKAGES_APT[@]}"; do
    apt_manifest_package_wanted "$pkg" || continue
    # Only require a manifest package when this distro release advertises it.
    if apt-cache show "$pkg" >/dev/null 2>&1 && ! pkg_installed "$pkg"; then
      missing+=("$pkg")
    fi
  done
  if ((${#missing[@]} == 0)); then
    postflight_pass "all available apt packages in the provider manifest are installed"
  else
    postflight_fail "missing apt packages: ${missing[*]}"
  fi

  local entry fallback_missing=""
  for entry in "${APT_UPSTREAM_FALLBACKS[@]}"; do
    apt-cache show "${entry%%:*}" >/dev/null 2>&1 && continue
    [[ -x "$HOME/.local/bin/${entry#*:}" ]] || fallback_missing="$fallback_missing ${entry#*:}"
  done
  if [[ -z "$fallback_missing" ]]; then
    postflight_pass "tools this release's apt does not carry come from their upstream releases"
  else
    postflight_fail "apt does not carry these tools and their upstream releases are missing:$fallback_missing"
  fi

  local alias_name provider_name alias_failures=()
  for entry in "${APT_COMMAND_ALIASES[@]}"; do
    alias_name=${entry%%:*}
    provider_name=${entry#*:}
    if command -v "$provider_name" >/dev/null 2>&1 \
        && ! command -v "$alias_name" >/dev/null 2>&1; then
      alias_failures+=("$alias_name→$provider_name")
    fi
  done
  if ((${#alias_failures[@]} == 0)); then
    postflight_pass "Linux package command names are usable"
  else
    postflight_fail "unusable Linux command aliases: ${alias_failures[*]}"
  fi
}

postflight_shell_paths() {
  local clean_path=/usr/bin:/bin:/usr/sbin:/sbin current_user output brew_path uv_path rustup_path existing_brew
  current_user="${USER:-$(id -un)}"
  # shellcheck disable=SC2016 # expansions belong to the clean child shell
  output=$(env -i HOME="$HOME" USER="$current_user" PATH="$clean_path" \
    /bin/bash --noprofile --norc -c \
    '. "$HOME/.bashrc"; printf "%s|%s|%s\n" "$(command -v brew 2>/dev/null || true)" "$(command -v uv 2>/dev/null || true)" "$(command -v rustup 2>/dev/null || true)"' \
    2>/dev/null | tail -n 1)
  brew_path=${output%%|*}
  output=${output#*|}
  uv_path=${output%%|*}
  rustup_path=${output#*|}

  if [[ "$OS_KIND" == macos && "$brew_path" == "$BREW_BIN" ]]; then
    postflight_pass "bash discovers Homebrew from a bare ssh-style PATH"
  elif [[ "$OS_KIND" == linux ]]; then
    existing_brew=$(find_brew 2>/dev/null || true)
    if [[ -n "$existing_brew" && "$brew_path" == "$existing_brew" ]]; then
      postflight_pass "bash preserves the existing Linuxbrew installation"
    elif [[ -z "$existing_brew" && -z "$brew_path" ]]; then
      postflight_pass "bash does not synthesize a Homebrew path on Linux"
    else
      postflight_fail "bash Linuxbrew resolution is wrong (got '${brew_path:-missing}')"
    fi
  else
    postflight_fail "bash Homebrew resolution is wrong (got '${brew_path:-missing}')"
  fi
  local expected_uv="$HOME/.local/bin/uv"
  if [[ -n "$uv_path" && "$uv_path" -ef "$expected_uv" ]]; then
    postflight_pass "bash resolves the declared uv provider"
  else
    postflight_fail "bash uv PATH winner is wrong (got '${uv_path:-missing}')"
  fi
  if [[ -n "$rustup_path" && "$rustup_path" -ef "$HOME/.cargo/bin/rustup" ]]; then
    postflight_pass "bash resolves the rustup-owned Rust toolchain"
  else
    postflight_fail "bash rustup PATH resolution is wrong (got '${rustup_path:-missing}')"
  fi

  if [[ "$OS_KIND" == macos ]]; then
    # shellcheck disable=SC2016 # expansions belong to the clean child shell
    output=$(env -i HOME="$HOME" USER="$current_user" PATH="$clean_path" \
      /bin/zsh -dfc \
      'source "$HOME/.zshenv"; source "$HOME/.zprofile"; printf "%s|%s|%s\n" "$(command -v brew 2>/dev/null || true)" "$(command -v uv 2>/dev/null || true)" "$(command -v rustup 2>/dev/null || true)"' \
      2>/dev/null | tail -n 1)
    brew_path=${output%%|*}
    output=${output#*|}
    uv_path=${output%%|*}
    rustup_path=${output#*|}
    if [[ "$brew_path" == "$BREW_BIN" ]]; then
      postflight_pass "zsh discovers Homebrew from a bare ssh-style PATH"
    else
      postflight_fail "zsh Homebrew resolution is wrong (got '${brew_path:-missing}')"
    fi
    if [[ -n "$uv_path" && "$uv_path" -ef "$expected_uv" ]]; then
      postflight_pass "zsh resolves the declared uv provider"
    else
      postflight_fail "zsh uv PATH winner is wrong (got '${uv_path:-missing}')"
    fi
    if [[ -n "$rustup_path" && "$rustup_path" -ef "$HOME/.cargo/bin/rustup" ]]; then
      postflight_pass "zsh resolves the rustup-owned Rust toolchain"
    else
      postflight_fail "zsh rustup PATH resolution is wrong (got '${rustup_path:-missing}')"
    fi
  fi

  postflight_vendor_toolchain_paths
  postflight_command_providers
}

postflight_command_providers() {
  local directory="$HOME/.local/share/workspace-setup/bin" shell startup output
  [[ -d "$directory" ]] || return 0
  for shell in bash sh zsh; do
    case "$shell" in
      bash) startup='. "$HOME/.bashrc" >/dev/null' ;;
      sh) startup='. "$HOME/.profile" >/dev/null' ;;
      zsh)
        [[ "$OS_KIND" == macos ]] || continue
        startup='setopt nonomatch; source "$HOME/.zshenv" >/dev/null; source "$HOME/.zprofile" >/dev/null' ;;
    esac
    if output=$(shell_cli_provider_conflicts "/bin/$shell" "$startup") && [[ -z "$output" ]]; then
      postflight_pass "$shell resolves the selected command providers"
    else
      postflight_fail "$shell could not resolve the selected providers: ${output:-startup failed}"
    fi
  done
}

# Source one installed dotfile from a throwaway HOME and print the probe
# variable. The dotfile is an argument, so $HOME picks the fixture, not it.
postflight_env_snippet_probe() {
  local home="$1" shell_bin="$2" rc="$3"
  shift 3
  # shellcheck disable=SC2016 # the expansion belongs to the clean child shell
  env -i HOME="$home" USER="${USER:-$(id -un)}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    "$shell_bin" "$@" '. "$1"; printf "%s" "${WORKSPACE_SETUP_ENV_PROBE:-}"' \
    "$shell_bin" "$rc"
}

# A candidate may deliver env.d indirectly, as ~/.bash_profile does.
postflight_seed_probe_home() {
  local home="$1" companion
  for companion in "$HOME/.bashrc" "$HOME/.profile"; do
    [[ -f "$companion" && ! -L "$companion" ]] || continue
    cp "$companion" "$home/$(basename "$companion")" 2>/dev/null || true
  done
}

# Returns 1 when the environment never arrives, 2 when an empty env.d makes the
# file complain, 3 when both. The empty case compares the two runs rather than
# demanding silence, so a file noisy for its own reasons is not blamed on env.d.
postflight_env_loader_status() {
  local probe_home="$1" empty_home="$2" rc="$3" shell_bin="$4"
  shift 4
  local status=0 loaded quiet_err noisy_err
  # stderr kept beside stdout rather than costing a second identical run.
  loaded=$(postflight_env_snippet_probe "$probe_home" "$shell_bin" "$rc" "$@" \
    2>"$probe_home/.probe-stderr")
  quiet_err=$(cat "$probe_home/.probe-stderr" 2>/dev/null || true)
  [[ "$loaded" == loaded ]] || status=$((status + 1))
  noisy_err=$(postflight_env_snippet_probe "$empty_home" "$shell_bin" "$rc" "$@" 2>&1 >/dev/null)
  quiet_err=${quiet_err//"$probe_home"/HOME}
  noisy_err=${noisy_err//"$empty_home"/HOME}
  [[ -z "$noisy_err" || "$noisy_err" == "$quiet_err" ]] || status=$((status + 2))
  return "$status"
}

# Three things can be wrong and only one is visible in a file: the modes, the
# parents above them included; whether the snippets still parse, which the
# probes cannot see because they never read a real one; and whether each
# startup file delivers env.d to a non-interactive shell.
postflight_shell_env() {
  local dir="$HOME/.config/shell" env_dir="$HOME/.config/shell/env.d"
  local file mode probe_home empty_home parent shell_bin status rc tmp_base
  local bashrc_status=0
  local exposed=() unsupported=() unreadable=() unparsable=()
  local broken=() noisy=() writable=() probes=()
  local shells=(/bin/bash /bin/sh)
  [[ "$OS_KIND" == macos ]] && shells+=(/bin/zsh)

  if [[ -d "$dir" && ! -L "$dir" && "$(postflight_mode "$dir")" == 700 \
      && -d "$env_dir" && ! -L "$env_dir" \
      && "$(postflight_mode "$env_dir")" == 700 ]]; then
    postflight_pass "host-local environment directories are ordinary and private"
  else
    postflight_fail "$dir and $env_dir must be ordinary mode-700 directories"
  fi

  # A mode holds only while nothing above it can be renamed out from under it.
  for parent in "$HOME" "$HOME/.config"; do
    mode=$(postflight_mode "$parent")
    if [[ "$mode" =~ ^[0-7]+$ ]] && (( 8#$mode & 8#22 )); then
      writable+=("$parent (mode $mode)")
    fi
  done
  if ((${#writable[@]} == 0)); then
    postflight_pass "no directory above the environment directory is group- or world-writable"
  else
    postflight_fail "another account could replace the environment directory through: ${writable[*]}"
    postflight_note "  chmod go-w <path>"
  fi

  # Every entry, not only *.sh: an unsupported object keeps the host red.
  while IFS= read -r -d '' file; do
    if [[ -L "$file" || ! -f "$file" ]]; then
      unsupported+=("$file")
      continue
    fi
    mode=$(postflight_mode "$file")
    # Mask the bits: stat drops leading zeros, so 0000 reads back as "0".
    if ! [[ "$mode" =~ ^[0-7]+$ ]] || (( 8#$mode & 8#77 )); then
      exposed+=("$file (mode ${mode:-unknown})")
    fi
    # Private but dead: every loader's readability gate skips it.
    if [[ "$mode" =~ ^[0-7]+$ ]] && ! (( 8#$mode & 8#400 )); then
      unreadable+=("$file (mode ${mode:-unknown})")
    fi
  done < <(find "$env_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)

  # A snippet that stops parsing breaks every shell at once. -n parses without
  # executing; its message is dropped because bash quotes the bad line back.
  while IFS= read -r -d '' file; do
    [[ -f "$file" && ! -L "$file" && -r "$file" ]] || continue
    for shell_bin in "${shells[@]}"; do
      [[ -x "$shell_bin" ]] || continue
      "$shell_bin" -n "$file" >/dev/null 2>&1 \
        || unparsable+=("$file (rejected by $shell_bin)")
    done
  done < <(find "$env_dir" -mindepth 1 -maxdepth 1 -name '*.sh' -print0 2>/dev/null)
  if ((${#unsupported[@]} == 0)); then
    postflight_pass "all environment entries are ordinary files"
  else
    postflight_fail "environment entries contain unsupported filesystem objects: ${unsupported[*]}"
  fi
  if ((${#exposed[@]} == 0)); then
    postflight_pass "no environment snippet is readable by group or other"
  else
    postflight_fail "environment snippets are not private: ${exposed[*]}"
  fi
  if ((${#unreadable[@]} == 0)); then
    postflight_pass "every environment snippet is readable by its owner"
  else
    postflight_fail "environment snippets the owner cannot read never load: ${unreadable[*]}"
  fi
  if ((${#unparsable[@]} == 0)); then
    postflight_pass "every environment snippet parses in the shells that source it"
  else
    postflight_fail "environment snippets break every shell that sources them: ${unparsable[*]}"
  fi

  # TMPDIR ends in a slash on macOS and these paths reach the report.
  tmp_base="${TMPDIR:-/tmp}"
  tmp_base=${tmp_base%/}
  if ! probe_home=$(mktemp -d "$tmp_base/workspace-setup-envprobe.XXXXXX"); then
    postflight_fail "could not create the shell-environment probe directory"
    return 0
  fi
  if ! empty_home=$(mktemp -d "$tmp_base/workspace-setup-envempty.XXXXXX"); then
    rm -rf "$probe_home"
    postflight_fail "could not create the empty shell-environment probe directory"
    return 0
  fi
  mkdir -p "$probe_home/.config/shell/env.d" "$empty_home/.config/shell/env.d"
  printf 'export WORKSPACE_SETUP_ENV_PROBE=loaded\n' \
    > "$probe_home/.config/shell/env.d/00-probe.sh"
  postflight_seed_probe_home "$probe_home"
  postflight_seed_probe_home "$empty_home"

  # ~/.bash_profile too: it is the only file an interactive login bash reads.
  probes=("$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile")
  [[ "$OS_KIND" == macos ]] && probes+=("$HOME/.zshenv")
  for rc in "${probes[@]}"; do
    status=0
    case "$rc" in
      "$HOME/.profile")
        postflight_env_loader_status "$probe_home" "$empty_home" "$rc" \
          /bin/sh -c || status=$?
        ;;
      "$HOME/.zshenv")
        postflight_env_loader_status "$probe_home" "$empty_home" "$rc" \
          /bin/zsh -dfc || status=$?
        ;;
      *)
        postflight_env_loader_status "$probe_home" "$empty_home" "$rc" \
          /bin/bash --noprofile --norc -c || status=$?
        ;;
    esac
    # ~/.bash_profile reaches env.d through ~/.bashrc, so when that is the file
    # at fault, naming both hides which one has to change. It is probed after
    # ~/.bashrc, so the verdict on the root file is already known.
    if [[ "$rc" == "$HOME/.bash_profile" ]]; then
      if (( bashrc_status & 1 )); then status=$(( status & ~1 )); fi
      if (( bashrc_status & 2 )); then status=$(( status & ~2 )); fi
    fi
    if [[ "$rc" == "$HOME/.bashrc" ]]; then bashrc_status=$status; fi
    if (( status & 1 )); then broken+=("$rc"); fi
    if (( status & 2 )); then noisy+=("$rc"); fi
  done
  rm -rf "$probe_home" "$empty_home"

  if ((${#broken[@]} == 0)); then
    postflight_pass "environment snippets reach every login path, ssh commands included"
  else
    postflight_fail "environment snippets never reach a shell through: ${broken[*]}"
  fi
  if ((${#noisy[@]} == 0)); then
    postflight_pass "an empty ~/.config/shell/env.d starts a shell silently"
  else
    postflight_fail "an empty ~/.config/shell/env.d complains at every startup of: ${noisy[*]}"
  fi
}

# The bash-completion compat directory is sourced eagerly by every interactive
# shell, so one corrupt file there greets every new terminal with a syntax
# error. The himalaya Homebrew formula ships exactly that: himalaya's
# completion command writes files and prints a status line, and the formula
# captures the status line. The probe runs the shell a login actually gets and
# looks for complaints from the compat directory, so it also notices the next
# formula that ships a broken file — whatever ~/.bashrc's ignore list says.
postflight_completions() {
  local probe_bash=/bin/bash noise
  # bash-completion@2 needs bash ≥ 4.2; on macOS that is the brew bash the
  # login shell actually is, never Apple's 3.2 at /bin/bash.
  [[ "$OS_KIND" == macos && -x "$BREW_PREFIX/bin/bash" ]] \
    && probe_bash="$BREW_PREFIX/bin/bash"
  # -i satisfies ~/.bashrc's interactivity gate. Without a tty bash also emits
  # job-control warnings, so only compat-directory complaints count.
  # shellcheck disable=SC2016 # expansions belong to the clean child shell
  noise=$(env -i HOME="$HOME" USER="${USER:-$(id -un)}" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    "$probe_bash" --noprofile --norc -i -c '. "$HOME/.bashrc"' 2>&1 >/dev/null \
    | grep -F 'bash_completion.d' || true)
  if [[ -z "$noise" ]]; then
    postflight_pass "interactive bash startup sources no broken completion files"
  else
    postflight_fail "bash startup reports broken completion files: $noise"
  fi

  # The himalaya loader must produce a completion, not merely exist — this is
  # what actually exercises `himalaya completion bash --dir` end to end.
  if command -v himalaya >/dev/null 2>&1; then
    # shellcheck disable=SC2016 # expansions belong to the clean child shell
    if "$probe_bash" --noprofile --norc -c \
        '. "$HOME/.local/share/bash-completion/completions/himalaya" && complete -p himalaya' \
        >/dev/null 2>&1; then
      postflight_pass "himalaya bash completion regenerates from the installed binary"
    else
      # The loader calls `himalaya completion bash --dir <dir>`, which 2.x
      # supports and 1.x does not, so the installed version is the diagnosis.
      postflight_fail "himalaya completion loader produced no completion (installed: $(himalaya --version 2>/dev/null | head -1 || echo unknown))"
      postflight_note "  the loader needs \`himalaya completion bash --dir\`, added in himalaya 2.0"
      postflight_note "  re-run setup to upgrade, or: curl -fsSL https://raw.githubusercontent.com/pimalaya/himalaya/master/install.sh | PREFIX=\"\$HOME/.local\" sh"
    fi
  fi
}

# STM32CubeCLT ships /etc/profile.d/cubeclt-bin-path_<version>.sh, which
# prepends its bundled CMake, Make, Ninja and LLVM ahead of /usr/bin for every
# login shell — and therefore for every GUI application, because the systemd
# user manager inherits the login environment. system/profile.d/zz-*.sh corrects
# that, but the vendor file is package-managed and returns under a new
# version-suffixed name on each upgrade, so the shadowing can come back without
# anyone touching a config file. This is the check that notices.
#
# A login shell is required: /etc/profile.d is not read by the bare
# --noprofile --norc shells the checks above use.

# Where a login shell would find a command. Split out so the check below can be
# exercised against a fixture instead of this host's real /etc/profile.d.
postflight_login_path_resolve() {
  bash -lc "command -v $1" 2>/dev/null || true
}

postflight_stm32cubeclt_installed() {
  compgen -G '/opt/st/stm32cubeclt_*' >/dev/null 2>&1
}

postflight_vendor_toolchain_paths() {
  [[ "$OS_KIND" == linux ]] || return 0
  postflight_stm32cubeclt_installed || return 0

  local tool resolved shadowed=()
  for tool in cmake make ninja; do
    resolved=$(postflight_login_path_resolve "$tool")
    [[ "$resolved" == /opt/st/* ]] && shadowed+=("$tool")
  done

  if ((${#shadowed[@]} == 0)); then
    postflight_pass "STM32CubeCLT does not shadow the system build tools"
  else
    postflight_fail "STM32CubeCLT shadows ${shadowed[*]} for every login shell — install system/profile.d/zz-stm32cubeclt-path.sh"
  fi

  # The half that must keep working: the cross toolchain and the programmer.
  local missing=()
  for tool in arm-none-eabi-gcc STM32_Programmer_CLI; do
    [[ -n "$(postflight_login_path_resolve "$tool")" ]] || missing+=("$tool")
  done
  if ((${#missing[@]} == 0)); then
    postflight_pass "STM32 cross toolchain and programmer are on the login PATH"
  else
    postflight_fail "STM32CubeCLT is installed but ${missing[*]} is not on the login PATH"
  fi
}

postflight_upstream_tools() {
  local python_version python_patch
  python_version=$(python3 --version 2>/dev/null || true)
  python_patch=${python_version#"Python $PYTHON_MINOR."}
  if [[ "$python_version" == "Python $PYTHON_MINOR."* && "$python_patch" =~ ^[0-9]+$ ]]; then
    postflight_pass "$python_version matches the declared $PYTHON_MINOR line"
  else
    postflight_fail "Python on PATH is ${python_version:-unavailable}; expected stable $PYTHON_MINOR"
  fi
  if [[ -x "$HOME/.cargo/bin/rustup" && -f "$HOME/.cargo/env" ]] \
      && "$HOME/.cargo/bin/rustup" which rustc >/dev/null 2>&1; then
    postflight_pass "rustup native artifact, environment, and active compiler are usable"
  else
    postflight_fail "rustup or its active compiler is unavailable"
  fi
  if [[ -x "$HOME/.local/bin/uv" && -x "$HOME/.local/bin/uvx" \
        && -f "$HOME/.config/uv/uv-receipt.json" ]]; then
    postflight_pass "uv standalone binaries and receipt exist"
  else
    postflight_fail "Astral standalone uv/uvx install is incomplete"
  fi
  local agent resolved artifact
  local agents=(claude codex copilot agy)
  [[ "$OS_KIND" != macos ]] || agents+=(opencode ruff pre-commit)
  for agent in "${agents[@]}"; do
    artifact="$HOME/.local/bin/$agent"
    if [[ "$OS_KIND" == macos && "$agent" == opencode ]]; then
      artifact="$BREW_PREFIX/bin/$agent"
    fi
    resolved=$(cli_command_path "$agent")
    if [[ -x "$artifact" && -n "$resolved" && "$resolved" -ef "$artifact" ]] \
        && "$artifact" --version </dev/null >/dev/null 2>&1; then
      postflight_pass "$agent native artifact runs and resolves on PATH"
    else
      postflight_fail "$agent native installation is missing, unusable, or shadowed: $artifact"
    fi
  done
  if [[ "$OS_KIND" == macos ]]; then
    :
  elif [[ -x "$HOME/.opencode/bin/opencode" && -x "$HOME/.local/bin/opencode" ]] \
      && { [[ "$HOME/.local/bin/opencode" -ef "$HOME/.opencode/bin/opencode" ]] \
        || cmp -s "$HOME/.opencode/bin/opencode" "$HOME/.local/bin/opencode"; } \
      && [[ "$(cli_command_path opencode)" -ef "$HOME/.local/bin/opencode" ]] \
      && "$HOME/.local/bin/opencode" --version </dev/null >/dev/null 2>&1; then
    postflight_pass "OpenCode native artifact runs and resolves on PATH"
  else
    postflight_fail "OpenCode native installation is missing, unusable, or shadowed"
  fi
  if [[ "$OS_KIND" == linux ]]; then
    local linux_upstream_missing=() artifact name probe entry unrunnable=""
    local upstream_names=(zmx ruff himalaya yq cosign apex git-credential-manager)
    for entry in "${APT_UPSTREAM_FALLBACKS[@]}"; do
      apt-cache show "${entry%%:*}" >/dev/null 2>&1 && continue
      [[ -e "$HOME/.local/bin/${entry#*:}" ]] && upstream_names+=("${entry#*:}")
    done
    for name in "${upstream_names[@]}"; do
      artifact="$HOME/.local/bin/$name"
      if [[ ! -x "$artifact" ]]; then
        linux_upstream_missing+=("$artifact")
        continue
      fi
      # A release built against a newer glibc than the host has installs
      # cleanly and then fails every time it starts.
      probe=--version
      [[ "$name" == cosign ]] && probe=version
      [[ "$name" == zmx ]] && probe=version
      "$artifact" "$probe" </dev/null >/dev/null 2>&1 || unrunnable="$unrunnable $artifact"
    done
    if ((${#linux_upstream_missing[@]})); then
      postflight_fail "missing Linux upstream toolbox artifacts: ${linux_upstream_missing[*]}"
    fi
    if [[ -n "$unrunnable" ]]; then
      postflight_fail "Linux upstream toolbox artifacts that do not run on this host:$unrunnable"
      postflight_note "  remove them and re-run setup to install a build this host can run"
    elif ((${#linux_upstream_missing[@]} == 0)); then
      postflight_pass "Linux upstream toolbox artifacts exist at their declared paths and run"
    fi

    local repo_tool_missing=() repo_tool repo_uri
    for repo_tool in kubectl helm terraform; do
      case "$repo_tool" in
        kubectl) repo_uri=$KUBERNETES_APT_URI ;;
        helm) repo_uri=$HELM_APT_URI ;;
        terraform) repo_uri=$HASHICORP_APT_URI ;;
      esac
      if [[ "$(vendor_command_state "$repo_tool" "$repo_tool" "$repo_uri")" != managed ]]; then
        repo_tool_missing+=("$repo_tool")
      fi
    done
    if ((${#repo_tool_missing[@]} == 0)); then
      postflight_pass "official kubectl, helm and terraform apt packages are usable"
    else
      postflight_fail "missing or unrecognized official-repository tools: ${repo_tool_missing[*]}"
    fi

    # Node.js must be the NodeSource build of the declared major, not whatever
    # the distribution ships. Checking the reported version rather than the
    # package origin keeps this honest on a host where node came from somewhere
    # else entirely — the version is what every tool downstream actually sees.
    local node_version node_major
    node_version=$(node -v 2>/dev/null || true)
    node_major=${node_version#v}
    node_major=${node_major%%.*}
    if [[ -z "$node_version" ]]; then
      postflight_fail "Node.js is not on PATH (expected the NodeSource ${NODE_MAJOR}.x build)"
    elif [[ "$node_major" == "${NODE_MAJOR:-}" ]]; then
      postflight_pass "Node.js $node_version matches the declared ${NODE_MAJOR}.x line"
    else
      postflight_fail "Node.js $node_version is not the declared ${NODE_MAJOR}.x line"
    fi

    # ...and it must be the NodeSource package, with the distribution's build
    # pinned out of reach. Version alone cannot show that: the check that
    # matters is that apt has no distribution candidate left to fall back to.
    local node_pkg_version
    node_pkg_version=$(dpkg-query -W -f='${Version}' nodejs 2>/dev/null || true)
    if [[ "$node_pkg_version" != *nodesource* ]]; then
      postflight_fail "the installed nodejs package (${node_pkg_version:-none}) is not the NodeSource build"
    elif postflight_nodejs_is_nodesource_only; then
      postflight_pass "NodeSource is the only apt source that can supply Node.js"
    else
      postflight_fail "the distribution Node.js is still installable; $NODESOURCE_PREFERENCES_FILE does not pin it out"
    fi

    # yq and cosign exist under the same command name on both platforms but
    # would be different software if they came from the distribution: Ubuntu's
    # yq is kislyuk's jq wrapper rather than the mikefarah program Homebrew
    # installs, and its cosign is a major behind. Resolving the name is not
    # enough — what answers to it has to be the same thing macOS gets.
    postflight_parity_command yq "$HOME/.local/bin/yq"
    postflight_parity_command cosign "$HOME/.local/bin/cosign"

    # A distribution build left installed alongside is not an error — PATH puts
    # ~/.local/bin first — but it is an ambiguity worth naming, because a script
    # that calls /usr/bin/yq by absolute path gets the other program.
    local shadowed=() shadowed_pkg
    for shadowed_pkg in yq cosign; do
      if apt_package_installed "$shadowed_pkg"; then
        shadowed+=("$shadowed_pkg")
      fi
    done
    if ((${#shadowed[@]})); then
      info "a distribution build of ${shadowed[*]} is also installed; ~/.local/bin wins on PATH, absolute paths do not"
    fi

    # cmake and ninja are build tools, not GUI extras: a host missing either
    # cannot configure or build the C/C++ projects this toolbox exists for.
    local build_tool_missing=() build_tool
    for build_tool in cmake ninja; do
      command -v "$build_tool" >/dev/null 2>&1 || build_tool_missing+=("$build_tool")
    done
    if ((${#build_tool_missing[@]} == 0)); then
      postflight_pass "cmake $(cmake --version 2>/dev/null | awk 'NR==1{print $3}') and ninja $(ninja --version 2>/dev/null) are usable"
    else
      postflight_fail "missing build tools: ${build_tool_missing[*]}"
    fi

    # The Codex app is optional (GUI app, amd64/arm64 only), so its absence is
    # only a failure when this host was expected to install it.
    if [[ -n "${SKIP_CODEX_APP:-}" ]]; then
      :
    elif apt_package_installed "$CODEX_APP_PACKAGE"; then
      postflight_pass "Codex app official apt package is installed"
    else
      case "$(dpkg --print-architecture 2>/dev/null || true)" in
        amd64|arm64)
          postflight_fail "Codex app apt package is missing (set SKIP_CODEX_APP=1 on a headless host)" ;;
      esac
    fi

    if [[ -n "${SKIP_CHROME:-}" ]]; then
      :
    elif apt_package_installed "$GOOGLE_CHROME_PACKAGE"; then
      postflight_pass "Google Chrome apt package is installed"
    else
      case "$(dpkg --print-architecture 2>/dev/null || true)" in
        amd64|arm64)
          postflight_fail "Google Chrome apt package is missing (SKIP_CHROME=1 leaves it out)" ;;
      esac
    fi

    if [[ -z "${SKIP_LIBREOFFICE:-}" ]]; then
      if libreoffice_installed; then
        postflight_pass "LibreOffice is installed"
      else
        postflight_fail "LibreOffice is missing (set SKIP_LIBREOFFICE=1 on a headless host)"
      fi
    fi

    # Claude Desktop is optional (GUI app, beta, amd64/arm64 only), so its
    # absence is only a failure when this host was expected to install it.
    if [[ -n "${SKIP_CLAUDE_DESKTOP:-}" ]]; then
      :
    elif apt_package_installed claude-desktop; then
      postflight_pass "Claude Desktop official apt package is installed"
    else
      case "$(dpkg --print-architecture 2>/dev/null || true)" in
        amd64|arm64)
          postflight_fail "Claude Desktop apt package is missing (set SKIP_CLAUDE_DESKTOP=1 on a headless host)" ;;
      esac
    fi
  fi

  if [[ -z "${SKIP_FONT:-}" ]]; then
    local kitty_bin kitten_bin
    if [[ "$OS_KIND" == macos ]]; then
      kitty_bin=/Applications/kitty.app/Contents/MacOS/kitty
      kitten_bin=/Applications/kitty.app/Contents/MacOS/kitten
    else
      kitty_bin="$HOME/.local/kitty.app/bin/kitty"
      kitten_bin="$HOME/.local/kitty.app/bin/kitten"
    fi
    if [[ -x "$kitty_bin" && -x "$kitten_bin" \
          && -L "$HOME/.local/bin/kitty" && -L "$HOME/.local/bin/kitten" \
          && "$HOME/.local/bin/kitty" -ef "$kitty_bin" \
          && "$HOME/.local/bin/kitten" -ef "$kitten_bin" ]]; then
      postflight_pass "declared kitty provider and CLI links are complete"
    else
      postflight_fail "declared kitty installation or CLI links are incomplete"
    fi
    if [[ "$OS_KIND" == linux ]]; then
      if ls "$HOME/.local/share/fonts"/JetBrainsMonoNerdFontMono-*.ttf >/dev/null 2>&1; then
        postflight_pass "JetBrainsMono Nerd Font Mono files are installed"
      else
        postflight_fail "JetBrainsMono Nerd Font Mono files are missing"
      fi

      # Binaries on PATH are not the same as an installed application. Check the
      # desktop entry exists *and* points at the real binary — a stock `Exec=kitty`
      # copied straight from the app tree launches nothing from GNOME, which looks
      # identical to no integration at all from the user's side.
      local kitty_entry="$HOME/.local/share/applications/kitty.desktop" kitty_command
      kitty_command=$(kitty_desktop_command "$kitty_bin")
      if postflight_kitty_desktop_entry "$kitty_entry" "$kitty_command" \
          && postflight_kitty_desktop_entry "${kitty_entry%/*}/kitty-open.desktop" "$kitty_command +open %U"; then
        postflight_pass "kitty desktop launchers point at the installed binary"
      else
        postflight_fail "kitty desktop launchers are missing or do not point at the installed binary"
      fi
      # GNOME can only match a window back to its launcher, offer right-click
      # actions, and render a crisp dock icon when the entry and icon theme say
      # so. Each of these is invisible when missing — the app still starts.
      if grep -q '^StartupWMClass=' "$kitty_entry" 2>/dev/null \
          && grep -q '^\[Desktop Action new-window\]' "$kitty_entry" 2>/dev/null; then
        postflight_pass "kitty desktop entry declares its window class and actions"
      else
        postflight_fail "kitty desktop entry is missing StartupWMClass or its New Window action"
      fi
      if [[ -f "$HOME/.local/share/icons/hicolor/scalable/apps/kitty.svg" ]]; then
        postflight_pass "kitty scalable icon is installed in the hicolor theme"
      else
        postflight_fail "kitty scalable icon is missing (dock and overview downscale the 256px bitmap)"
      fi

      # The failure this guards against is silent by construction: kitty accepts
      # `cmd+` on Linux as an alias for Super, logs nothing, and then never fires
      # the binding because GNOME Shell has already grabbed Super. A Linux host
      # holding the macOS platform layer looks perfectly converged.
      local kitty_platform="$HOME/.config/kitty/platform.conf"
      if [[ -f "$kitty_platform" ]] && ! grep -qE '^[[:space:]]*map[[:space:]]+[^#]*\bcmd\+' "$kitty_platform"; then
        postflight_pass "kitty platform layer is the Linux keymap"
      else
        postflight_fail "kitty platform.conf is missing or still carries Cmd-based bindings"
      fi

      postflight_kitty_display_backend "$kitty_platform"
    fi
  fi
}

# A macOS login Keychain is unusable for secret material from an ssh session:
# reading or storing a secret needs an authorization prompt that no GUI session
# can display, so the Security framework returns errSecInteractionNotAllowed
# (-25308). Item metadata still reads fine, which is why a tool can report that
# it is signed in while being unable to produce the token.
#
# The consequence is a property of the platform, not of any one tool, so this
# checks where each credential actually lives rather than whether some command
# happens to succeed in the session running the setup. A secret in the Keychain
# is a secret the same machine cannot use over ssh.
#
# Set SKIP_HEADLESS_CREDENTIALS=1 on a Mac only ever used at its own keyboard.
postflight_headless_credentials() {
  [[ "$OS_KIND" == macos ]] || return 0
  [[ -z "${SKIP_HEADLESS_CREDENTIALS:-}" ]] || return 0

  # git: an ssh push URL authenticates with the key, so no credential helper —
  # and therefore no Keychain — is consulted for GitHub at all.
  if [[ "$(git config --global --get 'url.git@github.com:.pushInsteadOf' 2>/dev/null)" == 'https://github.com/' ]]; then
    postflight_pass "git pushes to GitHub use ssh, not a Keychain-backed helper"
  else
    postflight_fail "git pushes to GitHub would use a credential helper; an ssh session cannot read one from the Keychain"
  fi

  # gh has no key-based mode, so its token has to live in a file to be
  # reachable. hosts.yml listing an account but carrying no token means the
  # token is in the Keychain, where `gh auth token` returns nothing over ssh.
  local gh_hosts="$HOME/.config/gh/hosts.yml"
  if [[ -f "$gh_hosts" ]] && grep -q 'users:' "$gh_hosts" 2>/dev/null; then
    if grep -q 'oauth_token:' "$gh_hosts" 2>/dev/null; then
      postflight_pass "gh token is in a file store and readable without a GUI session"
    else
      postflight_fail "gh token is Keychain-only — unusable over ssh; re-run: gh auth login --insecure-storage"
    fi
  fi

  # Claude Code prefers its file store when present and falls back to the
  # Keychain otherwise. A login performed at the desk writes only the Keychain.
  if [[ -x "$HOME/.local/bin/claude" ]]; then
    local credentials_file credentials_argument remedy credential_status=0
    credentials_file="$(claude_config_home)/.credentials.json"
    printf -v credentials_argument '%q' "$credentials_file"
    # Writes only after a successful read: a plain redirect empties the file
    # first, and an ssh session cannot read the item.
    remedy="in a terminal on the Mac itself, not over ssh, run: (umask 077; c=\$(security find-generic-password -a \"\$USER\" -s 'Claude Code-credentials' -w) && printf '%s\\n' \"\$c\" > $credentials_argument)"
    if [[ -s "$credentials_file" ]] && claude_keychain_newer_than "$credentials_file"; then
      postflight_fail "Claude Code's file credentials predate its Keychain login, so ssh sessions use an expired sign-in; $remedy"
    elif [[ -s "$credentials_file" ]]; then
      postflight_pass "Claude Code credentials are in its file store"
    else
      security find-generic-password -a "${USER:-$(id -un)}" -s 'Claude Code-credentials' \
        >/dev/null 2>&1 </dev/null || credential_status=$?
      # SecurityTool maps an unconfirmed search to errSecItemNotFound (-25300,
      # shell status 44), including some search errors. Do not infer a login.
      # https://github.com/apple-oss-distributions/Security/blob/main/SecurityTool/macOS/keychain_find.c
      case "$credential_status" in
        0)
          postflight_fail "Claude Code credentials are Keychain-only — unusable over ssh; $remedy"
          ;;
        44) info "Claude Code login is unconfirmed; authenticate and verify its file credentials before remote use" ;;
        *) postflight_fail "cannot inspect Claude Code credential storage (security status $credential_status)" ;;
      esac
    fi
  fi
}

# A desk login refreshes the Keychain item and leaves the file store as it was,
# so an ssh session reads an older sign-in. The item's modification date is
# metadata, which an ssh session can read.
claude_keychain_newer_than() {
  local mdat keychain file
  mdat=$(security find-generic-password -a "${USER:-$(id -un)}" -s 'Claude Code-credentials' 2>/dev/null </dev/null \
    | sed -n 's/.*"mdat"<timedate>=[^"]*"\([0-9]\{14\}\)Z.*/\1/p' | head -1)
  [[ -n "$mdat" ]] || return 1
  keychain=$(date -j -u -f %Y%m%d%H%M%S "$mdat" +%s 2>/dev/null \
    || date -u -d "${mdat:0:8} ${mdat:8:2}:${mdat:10:2}:${mdat:12:2}" +%s 2>/dev/null) || return 1
  # GNU stat reads -f as "file system", so its form is tried first.
  file=$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null) || return 1
  [[ "$keychain" =~ ^[0-9]+$ && "$file" =~ ^[0-9]+$ ]] && ((keychain > file))
}

# Apple Container is verified by postflight_macos_containers, which also knows
# whether the system was asked to be resident or left stopped on demand.
postflight_containers() {
  [[ "$OS_KIND" == linux ]] || return 0
  [[ -n "${SKIP_DOCKER:-}" ]] && return 0

  if command -v docker >/dev/null 2>&1 \
      && { docker info >/dev/null 2>&1 || sudo docker info >/dev/null 2>&1; }; then
    postflight_pass "Docker Engine responds"
  else
    postflight_fail "Docker Engine does not respond"
  fi
  if command -v docker >/dev/null 2>&1 \
      && { docker compose version >/dev/null 2>&1 || sudo docker compose version >/dev/null 2>&1; }; then
    postflight_pass "Docker Compose v2 responds"
  else
    postflight_fail "Docker Compose v2 does not respond"
  fi
}

postflight_cloud_clis() {
  local tool expected resolved target output
  for tool in gh aws gcloud az kubectl cf gddy openai ant; do
    resolved=$(command -v "$tool" 2>/dev/null || true)
    if [[ -z "$resolved" ]]; then
      postflight_fail "missing CLI: $tool"
      continue
    fi
    expected=''
    case "$tool" in
      openai|ant)
        expected="$HOME/.local/bin/$tool"
        [[ "$OS_KIND" != macos ]] || expected="$BREW_PREFIX/bin/$tool" ;;
      gddy) expected="$HOME/.local/bin/$tool" ;;
      cf) expected="$HOME/.npm/packages/bin/cf" ;;
      aws) expected="$HOME/.local/bin/aws" ;;
      gcloud) [[ "$OS_KIND" != macos ]] || expected="$HOME/.local/share/google-cloud-sdk/bin/gcloud" ;;
      az) [[ "$OS_KIND" != macos ]] || expected="$BREW_PREFIX/bin/az" ;;
    esac
    target=$(cli_provider_target "$resolved")
    if [[ -n "$expected" && ! "$target" -ef "$expected" ]]; then
      postflight_fail "$tool resolves to $resolved; expected $expected"
      continue
    fi
    if [[ "$tool" == kubectl ]]; then
      output=$(kubectl version --client 2>/dev/null) || output=''
    else
      output=$("$resolved" --version 2>/dev/null) || output=''
    fi
    if [[ -z "$output" ]]; then
      postflight_fail "$tool version check failed"
    elif [[ "$tool" == aws && "$output" != aws-cli/2.* ]]; then
      postflight_fail "aws must provide AWS CLI v2"
    else
      postflight_pass "$tool is available and its version command runs"
    fi
  done
  if [[ "$OS_KIND" == linux ]]; then
    if [[ "$(vendor_command_state google-cloud-cli gcloud "$GOOGLE_CLOUD_APT_URI")" == managed ]]; then
      postflight_pass "Google Cloud CLI uses its official apt package"
    else
      postflight_fail "Google Cloud CLI is missing or uses an unrecognized provider"
    fi
    if apt_repo_is_configured "$AZURE_CLI_APT_URI"; then
      if [[ "$(vendor_command_state azure-cli az "$AZURE_CLI_APT_URI")" == managed ]]; then
        postflight_pass "Azure CLI uses its official apt package"
      else
        postflight_fail "Azure CLI does not resolve to its official apt package"
      fi
    elif "$HOME/.local/bin/uv" tool list 2>/dev/null | awk '$1 == "azure-cli" { found = 1 } END { exit !found }'; then
      postflight_pass "Azure CLI uses uv on a host without a Microsoft apt suite"
    else
      postflight_fail "Azure CLI fallback is missing from uv"
    fi
  fi
}

postflight_toolbox_commands() {
  local tool failures=()
  for tool in bun yazi ya rtk; do
    "$tool" --version </dev/null >/dev/null 2>&1 || failures+=("$tool")
  done
  bunx --help </dev/null >/dev/null 2>&1 || failures+=(bunx)
  if [[ "$OS_KIND" == linux ]] && ! apt_package_installed yazi; then
    failures+=("Yazi apt package")
  fi
  # Rust Type Kit also publishes an rtk command. Token Killer provides gain.
  # https://www.rtk-ai.app/docs/getting-started/installation/#name-collision-warning
  if command -v rtk >/dev/null 2>&1 \
      && ! rtk gain --help </dev/null 2>/dev/null | grep '^Usage: rtk gain' >/dev/null; then
    failures+=("RTK Token Killer")
  fi
  if ((${#failures[@]})); then
    postflight_fail "unusable toolbox commands: ${failures[*]}"
  else
    postflight_pass "Bun, bunx, Yazi, ya, and RTK Token Killer run"
  fi
}

postflight_npm_cli() {
  [[ -n "${MANAGED_NPM_VERSION:-}" ]] || return 0
  local tool resolved prefix="$HOME/.npm/packages/bin"
  for tool in npm npx; do
    resolved=$(cli_command_path "$tool")
    if [[ ! "$resolved" -ef "$prefix/$tool" || "$(upstream_installed_version "$tool" --version)" != "$MANAGED_NPM_VERSION" ]]; then
      postflight_fail "$tool does not resolve to the registry-installed npm $MANAGED_NPM_VERSION"
      return 0
    fi
  done
  postflight_pass "npm and npx resolve to the registry-installed $MANAGED_NPM_VERSION"
}

# Linux workstation access that a later change on the host can undo: VS Code,
# the Flathub remote, and device-group membership.
postflight_linux_workstation() {
  [[ "$OS_KIND" == linux ]] || return 0
  local arch user unresolved
  arch=$(dpkg --print-architecture 2>/dev/null || true)
  if [[ -z "${SKIP_VSCODE:-}" && ( "$arch" == amd64 || "$arch" == arm64 ) ]]; then
    if apt_package_installed code || apt_application_equivalent code >/dev/null || command -v code >/dev/null 2>&1; then
      postflight_pass "Visual Studio Code is installed"
    else
      postflight_fail "Visual Studio Code is missing (SKIP_VSCODE=1 leaves it out)"
    fi
  fi
  if [[ -z "${SKIP_FLATPAK:-}" ]] && command -v flatpak >/dev/null 2>&1; then
    if flatpak remotes --system --columns=name 2>/dev/null | grep -qx flathub; then
      postflight_pass "the Flathub remote is enabled"
    elif flatpak remotes --system --show-disabled --columns=name 2>/dev/null | grep -qx flathub; then
      info "the Flathub remote is disabled, as chosen"
    else
      postflight_fail "the Flathub remote is missing"
    fi
  fi
  if user=$(device_group_user); then
    unresolved=$(device_groups_unresolved "$user")
    if [[ -z "$unresolved" ]]; then
      postflight_pass "$user is in every device group this host defines"
    else
      postflight_fail "$user is not in: $(printf '%s\n' "$unresolved" | paste -sd' ' -)"
    fi
  fi
}

# Git and LibreOffice fall back to Ubuntu's packages when their PPAs cannot be
# added, so the source of each installed package is reported.
postflight_ppa_sources() {
  [[ "$OS_KIND" == linux ]] || return 0
  local entry pkg ppa version
  for entry in git:git-core/ppa libreoffice:libreoffice/ppa; do
    pkg=${entry%%:*} ppa=${entry#*:}
    apt_package_installed "$pkg" || continue
    version=$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null) || continue
    if apt_version_from_archive "$pkg" "$version" "ppa.launchpadcontent.net/$ppa"; then
      info "$pkg $version comes from ppa:$ppa"
    else
      info "$pkg $version comes from Ubuntu's archive, not ppa:$ppa"
    fi
  done
}

stage_postflight() {
  POSTFLIGHT_PASSES=0
  POSTFLIGHT_FAILURES=0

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
  postflight_npm_cli
  postflight_cloud_clis
  postflight_headless_credentials
  postflight_containers

  if ((CONFIG_CONFLICT_COUNT > 0)); then
    postflight_fail "$CONFIG_CONFLICT_COUNT ambiguous user-owned configuration file(s) were preserved"
    while IFS= read -r conflict; do
      [[ -n "$conflict" ]] && warn "  conflict: $conflict"
    done <<< "$CONFIG_CONFLICT_PATHS"
  fi

  info "postflight summary: passed=$POSTFLIGHT_PASSES failed=$POSTFLIGHT_FAILURES"
  ((POSTFLIGHT_FAILURES == 0))
}
