#!/usr/bin/env bash
# scripts/stage_dotfiles.sh — converge ordinary configuration files into HOME.
#
# The payload can disappear immediately after setup: no target is linked back
# to the repository. Unknown user-owned files are preserved, while JSON/TOML
# formats with a safely expressible policy use narrow semantic merges.
# shellcheck disable=SC2034,SC2016 # cross-file globals; child-shell expressions

# shellcheck source=lib/agents/paths.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/agents/paths.sh"

# True when sourcing <file> in a bare non-interactive <shell> exports a snippet
# from ~/.config/shell/env.d. The probe HOME is a throwaway, so no real snippet
# is read, and it is seeded with the startup files a candidate may deliver
# through indirectly, as ~/.bash_profile does via ~/.bashrc.
shell_env_loader_delivers() {
  local file="$1" shell_bin="$2" probe_home output tmp_base companion
  shift 2
  tmp_base="${TMPDIR:-/tmp}"
  tmp_base=${tmp_base%/}
  probe_home=$(mktemp -d "$tmp_base/workspace-setup-envcandidate.XXXXXX") || return 1
  if ! mkdir -p "$probe_home/.config/shell/env.d" \
      || ! printf 'export WORKSPACE_SETUP_ENV_PROBE=loaded\n' \
        > "$probe_home/.config/shell/env.d/00-probe.sh"; then
    rm -rf -- "$probe_home"
    return 1
  fi
  for companion in "$HOME/.bashrc" "$HOME/.profile"; do
    [[ -f "$companion" && ! -L "$companion" ]] || continue
    cp "$companion" "$probe_home/$(basename "$companion")" 2>/dev/null || true
  done
  # shellcheck disable=SC2016 # the expansion belongs to the clean child shell
  output=$(env -i HOME="$probe_home" USER="${USER:-$(id -un)}" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    "$shell_bin" "$@" '. "$1"; printf "%s" "${WORKSPACE_SETUP_ENV_PROBE:-}"' \
    "$shell_bin" "$file" 2>/dev/null) || true
  rm -rf -- "$probe_home"
  [[ "$output" == loaded ]]
}

# The loader as the shipped file spells it, from its header through the unset
# that closes it. Read from a file rather than passed to awk, because the POSIX
# loader carries a line continuation that -v would eat.
shell_env_loader_block() {
  awk '
    /^# Host-local environment/ { collecting = 1 }
    collecting { print }
    collecting && /^unset _(profile_)?env_file$/ { exit }
  ' "$1"
}

# A startup file that resolves PATH but never loads env.d is repaired, not
# refused. Refusing leaves a host that cannot converge without someone hand-
# running CONFIG_ADOPT, which replaces the whole file and keeps the user's own
# lines only as a backup; inserting the block keeps them.
#
# Nothing is written until the candidate bytes satisfy both properties: the
# caller's own PATH probe, so a bad insertion cannot smuggle in a broken file,
# and the env.d probe it was made for.
shell_env_loader_converge() {
  local dst="$1" loader_src="$2" mode="$3" verify_fn="$4" shell_bin="$5"
  shift 5
  local block_file candidate tmp_base
  shell_env_loader_delivers "$dst" "$shell_bin" "$@" && return 0

  tmp_base="${TMPDIR:-/tmp}"
  tmp_base=${tmp_base%/}
  block_file=$(mktemp "$tmp_base/workspace-setup-loader.XXXXXX") || return 1
  candidate=$(mktemp "$tmp_base/workspace-setup-candidate.XXXXXX") || {
    rm -f "$block_file"; return 1; }
  shell_env_loader_block "$loader_src" > "$block_file"
  # Before the interactivity gate, or at the end when there is none: a loader
  # after that gate never runs in the shell `ssh host cmd` gets.
  if [[ -s "$block_file" ]] && awk -v blockfile="$block_file" '
      BEGIN {
        while ((getline line < blockfile) > 0) block = block line "\n"
        sub(/\n$/, "", block)
      }
      !placed && /return/ && ($0 ~ /\$-/ || $0 ~ /PS1/) { print block; print ""; placed = 1 }
      { print }
      END { if (!placed) { print ""; print block } }
    ' "$dst" > "$candidate" \
      && "$verify_fn" "$candidate" \
      && shell_env_loader_delivers "$candidate" "$shell_bin" "$@" \
      && config_atomic_replace "$candidate" "$dst" "$mode"; then
    rm -f "$block_file" "$candidate"
    CONFIG_MERGE_ACTION=merged
    info "added the host-local environment loader to: $dst"
    return 0
  fi
  rm -f "$block_file" "$candidate"
  CONFIG_MERGE_REASON="$dst does not load ~/.config/shell/env.d into a non-interactive shell"
  return 1
}

# From a bare sshd-style PATH the file must resolve the declared provider
# artifacts. Chained with && so the status reflects all of them: as separate
# statements only the last would count, and on Linux (empty EXPECTED_BREW) that
# last test is always true, which would pass a pristine distro skeleton.
bash_path_probe() {
  local expected_brew=""
  [[ "$OS_KIND" == macos ]] && expected_brew="$BREW_BIN"
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" \
    EXPECTED_BREW="$expected_brew" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/bash --noprofile --norc -c '
      . "$1"
      [[ "$(command -v uv 2>/dev/null)" -ef "$HOME/.local/bin/uv" ]] &&
      [[ "$(command -v rustup 2>/dev/null)" -ef "$HOME/.cargo/bin/rustup" ]] &&
      [[ -z "$EXPECTED_BREW" || "$(command -v brew 2>/dev/null)" == "$EXPECTED_BREW" ]]
    ' bash "$1" >/dev/null 2>&1
}

# Both ~/.bashrc and ~/.bash_profile are judged by the same observable result.
# ~/.bash_profile is asked about env.d too: it is the only file an interactive
# login bash reads, so one that sets PATH itself and never chains to ~/.bashrc
# would leave those shells without the environment.
#
# Under CONFIG_ADOPT a startup file is replaced whole, so these callbacks report
# it as kept, which routes it to adoption, without probing or repairing it.
bash_path_semantically_compliant() {
  local src="$1" dst="$2" mode="$3"
  config_adopt_requested "$dst" && { CONFIG_MERGE_ACTION=kept; return 0; }
  bash_path_probe "$dst" || return 1
  shell_env_loader_converge "$dst" "$(dirname "$src")/bashrc" "$mode" \
    bash_path_probe /bin/bash --noprofile --norc -c || return 1
  if [[ "$dst" == "$HOME/.bashrc" ]]; then
    shell_legacy_ds_converge "$src" "$dst" "$mode" bash || return 1
  fi
  CONFIG_MERGE_ACTION=${CONFIG_MERGE_ACTION:-kept}
  return 0
}

shell_legacy_ds_converge() {
  local src="$1" dst="$2" mode="$3" shell_name="$4" expected tmp
  grep -Fq 'tmux new -A -D -s main' "$dst" || return 0
  case "$shell_name" in
    bash) expected=c8fbba482cdb03604ff59910e03807e344d349a50d224e5429152fc45571b238 ;;
    zsh) expected=94cca7e3d55bdf084efcdd6d4dd59a5a2d385f5c591b0ab7a8451eb6bce2c160 ;;
    *) return 1 ;;
  esac
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/legacy-ds.XXXXXX") || return 1
  sed -n '/^# ds: durable remote session/,/^}/p' "$dst" > "$tmp/old"
  if [[ "$(config_sha256 "$tmp/old")" != "$expected" ]]; then
    CONFIG_MERGE_REASON="legacy ds definition differs from the shipped version"
    rm -rf -- "$tmp"
    return 1
  fi
  sed -n '/^# ds: attach to a persistent remote shell/,/^}/p' "$src" > "$tmp/new"
  awk -v replacement="$tmp/new" '
    /^# ds: durable remote session/ {
      while ((getline line < replacement) > 0) print line
      close(replacement)
      skip = 1
      next
    }
    skip && /^}$/ { skip = 0; next }
    !skip { print }
  ' "$dst" > "$tmp/merged"
  if ! "$shell_name" -n "$tmp/merged" >/dev/null 2>&1 \
      || ! config_atomic_replace "$tmp/merged" "$dst" "$mode"; then
    rm -rf -- "$tmp"
    return 1
  fi
  rm -rf -- "$tmp"
  CONFIG_MERGE_ACTION=merged
}

profile_path_probe() {
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/sh -c '. "$1"; [ "$(command -v uv 2>/dev/null)" -ef "$HOME/.local/bin/uv" ] && [ "$(command -v rustup 2>/dev/null)" -ef "$HOME/.cargo/bin/rustup" ]' \
    sh "$1" >/dev/null 2>&1
}

profile_cli_paths_converge() {
  local dst="$1" mode candidate conflicts
  local startup='. "$1" >/dev/null'
  [[ -d "$HOME/.local/share/workspace-setup/bin" ]] || return 0
  if conflicts=$(shell_cli_provider_conflicts /bin/sh "$startup" "$dst") && [[ -z "$conflicts" ]]; then
    return 0
  fi

  mode=$(config_file_mode "$dst") || return 1
  candidate=$(mktemp "${TMPDIR:-/tmp}/workspace-setup-profile.XXXXXX") || return 1
  if cat "$dst" > "$candidate" && config_profile_cli_paths_block >> "$candidate"; then
    if conflicts=$(shell_cli_provider_conflicts /bin/sh "$startup" "$candidate") && [[ -z "$conflicts" ]] \
        && config_atomic_replace "$candidate" "$dst" "$mode"; then
      rm -f "$candidate"
      CONFIG_MERGE_ACTION=merged
      info "reapplied the workspace CLI paths after profile PATH changes in: $dst"
      return 0
    fi
  fi
  rm -f "$candidate"
  CONFIG_MERGE_REASON="$dst overrides the selected workspace CLI providers"
  return 1
}

profile_path_semantically_compliant() {
  local src="$1" dst="$2" mode="$3"
  config_adopt_requested "$dst" && { CONFIG_MERGE_ACTION=kept; return 0; }
  profile_path_probe "$dst" || return 1
  shell_env_loader_converge "$dst" "$src" "$mode" \
    profile_path_probe /bin/sh -c || return 1
  profile_cli_paths_converge "$dst" || return 1
  CONFIG_MERGE_ACTION=${CONFIG_MERGE_ACTION:-kept}
  return 0
}

zsh_path_probe() {
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" EXPECTED_BREW="$BREW_BIN" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/zsh -dfc '
      [[ "$1" == "$HOME/.zshenv" ]] || source "$HOME/.zshenv"
      source "$1"
      [[ "$(command -v uv 2>/dev/null)" -ef "$HOME/.local/bin/uv" ]] &&
      [[ "$(command -v rustup 2>/dev/null)" -ef "$HOME/.cargo/bin/rustup" ]] &&
      [[ "$(command -v brew 2>/dev/null)" == "$EXPECTED_BREW" ]]
    ' zsh "$1" >/dev/null 2>&1
}

zsh_path_semantically_compliant() {
  local src="$1" dst="$2" mode="$3"
  config_adopt_requested "$dst" && { CONFIG_MERGE_ACTION=kept; return 0; }
  zsh_path_probe "$dst" || return 1
  # ~/.zshenv only: zsh reads it before ~/.zprofile and ~/.zshrc always.
  if [[ "$dst" == "$HOME/.zshenv" ]]; then
    shell_env_loader_converge "$dst" "$src" "$mode" \
      zsh_path_probe /bin/zsh -dfc || return 1
  fi
  CONFIG_MERGE_ACTION=${CONFIG_MERGE_ACTION:-kept}
  return 0
}

zshrc_semantically_compliant() {
  local src="$1" dst="$2" mode="$3"
  config_adopt_requested "$dst" && { CONFIG_MERGE_ACTION=kept; return 0; }
  if env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
      /bin/zsh -dfc '
        source "$HOME/.zshenv"
        source "$1"
        [[ "$EDITOR" == nano ]] &&
          (( $+functions[y] && $+functions[ds] && $+functions[s] && $+functions[ks] ))
      ' zsh "$dst" >/dev/null 2>&1; then
    shell_legacy_ds_converge "$src" "$dst" "$mode" zsh || return 1
    CONFIG_MERGE_ACTION=${CONFIG_MERGE_ACTION:-kept}
    return 0
  fi
  return 1
}

# A status line script is often the user's own at the path Claude documents;
# one that is not a shipped version is kept rather than reported as a conflict.
keep_user_statusline() { CONFIG_MERGE_ACTION=kept; }

# Codex's workspace-write sandbox leaves $HOME read-only, so `docker buildx`
# cannot record builder activity in its state directory. That directory, and
# nothing else under ~/.docker, whose config.json can hold registry
# credentials, joins sandbox_workspace_write.writable_roots. The write goes
# through Codex's app server (0.172: config/read, config/value/write), which
# keeps the user's comments and other keys.
codex_allow_buildx_state() (
  local codex="$HOME/.local/bin/codex" dir scratch reply request
  [[ -x "$codex" ]] && command -v docker >/dev/null 2>&1 || exit 0
  dir="${BUILDX_CONFIG:-${DOCKER_CONFIG:-$HOME/.docker}/buildx}"
  (umask 077 && mkdir -p "$dir") || { warn "could not create $dir"; exit 0; }
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/codex-config.XXXXXX") || exit 0
  trap 'exec 3>&- 4<&-; kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; rm -rf -- "$scratch"' EXIT
  mkfifo "$scratch/in" "$scratch/out" || exit 0
  "$codex" app-server < "$scratch/in" > "$scratch/out" 2>/dev/null &
  server=$!
  # The server opens its input first, so the writer end must open first.
  exec 3> "$scratch/in" 4< "$scratch/out"
  rpc() {
    local line
    printf '%s\n' "$2" >&3 || return 1
    while IFS= read -r -t 30 line <&4; do
      [[ "$(jq -r '.id // empty' <<< "$line" 2>/dev/null)" == "$1" ]] && { printf '%s\n' "$line"; return 0; }
    done
    return 1
  }
  if ! rpc 1 '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"workspace-setup","version":"1"}}}' >/dev/null \
      || ! printf '%s\n' '{"method":"initialized"}' >&3 \
      || ! reply=$(rpc 2 '{"id":2,"method":"config/read","params":{"includeLayers":true}}'); then
    warn "codex: could not read its configuration to let its sandbox write $dir"
    exit 0
  fi
  jq -e --arg d "$dir" '.result.config.sandbox_workspace_write.writable_roots // [] | index($d)' \
    <<< "$reply" >/dev/null && exit 0
  request=$(jq -c --arg d "$dir" '
    ([.result.layers[]? | select(.name.type == "user")][0] // {}) as $user
    | {id: 3, method: "config/value/write", params: {
        keyPath: "sandbox_workspace_write.writable_roots",
        value: (($user.config.sandbox_workspace_write.writable_roots // []) + [$d]),
        mergeStrategy: "replace", expectedVersion: ($user.version // null)}}' <<< "$reply")
  reply=$(rpc 3 "$request") || { warn "codex: no answer to the configuration write for $dir"; exit 0; }
  case "$(jq -r '.result.status // empty' <<< "$reply")" in
    ok) info "codex: its workspace-write sandbox may now write $dir (sandbox_workspace_write.writable_roots)" ;;
    okOverridden) warn "codex: added $dir to writable_roots, but another configuration layer overrides it" ;;
    *) warn "codex: could not add $dir to writable_roots: $(jq -r '.error.message // "no status"' <<< "$reply")" ;;
  esac
)

# Claude Code and Antigravity settings: shipped keys are added where the file
# lacks them, values the file already holds are kept, and permissions.deny
# becomes the union of both lists.
# settings_json_merge <existing> <incoming> <incoming-wins> — print the two
# settings objects merged in <existing>'s key order. Existing values win unless
# <incoming-wins> is 1; the deny lists are combined either way.
settings_json_merge() {
  jq -s --argjson incoming_wins "$3" '
      .[0] as $old | .[1] as $new |
      # ($new * $old) keeps existing values; merging it into $old keeps their order.
      (if $incoming_wins == 1 then $old * $new else $old * ($new * $old) end) |
      if ($old.permissions.deny // $new.permissions.deny) == null then . else
        .permissions.deny = ((($old.permissions.deny // []) + ($new.permissions.deny // [])) | unique)
      end
    ' "$1" "$2"
}

# Under CONFIG_ADOPT the shipped values replace the ones the file holds.
merge_settings_json() {
  local src="$1" dst="$2" mode="$3" tmp wins=0 status=0
  command -v jq >/dev/null 2>&1 || return 1
  jq empty "$src" >/dev/null 2>&1 || return 1
  jq empty "$dst" >/dev/null 2>&1 || return 1
  config_adopt_requested "$dst" && wins=1
  tmp=$(mktemp "${TMPDIR:-/tmp}/agent-settings.XXXXXX") || return 1
  if ! settings_json_merge "$dst" "$src" "$wins" > "$tmp" \
      || ! config_merge_commit "$tmp" "$dst" "$mode"; then
    status=1
  fi
  rm -f "$tmp"
  return "$status"
}

# The shipped deny rules are added where the user has no rule for that command;
# under CONFIG_ADOPT they replace the user's.
merge_opencode_settings() {
  local src="$1" dst="$2" mode="$3" tmp adopt=''
  command -v jq >/dev/null 2>&1 || return 1
  jq empty "$src" >/dev/null 2>&1 || return 1
  config_adopt_requested "$dst" && adopt=adopt
  tmp=$(mktemp "${TMPDIR:-/tmp}/opencode-settings.XXXXXX") || return 1
  if ! jq -e '
      (has("permissions") | not) and
      (.permission // {} | type) == "object" and
      (.permission.bash // {} | type) == "object"
    ' "$dst" >/dev/null 2>&1; then
    if ! config_jsonc merge "$dst" "$src" ${adopt:+"$adopt"} > "$tmp"; then
      rm -f "$tmp"
      return 1
    fi
  elif ! jq -s --arg adopt "$adopt" '
      .[0] as $old | .[1] as $new |
      ($old.permission.bash // {}) as $mine |
      ($new.permission.bash // {}) as $shipped |
      $old |
      if has("$schema") then . else . + {"$schema": $new["$schema"]} end |
      .permission = (($old.permission // {}) + {
        bash: (if $adopt == "" then $mine + ($shipped | with_entries(select(.key as $k | $mine | has($k) | not)))
               else $mine + $shipped end)
      })
    ' "$dst" "$src" > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  if cmp -s "$tmp" "$dst"; then
    CONFIG_MERGE_ACTION=unchanged
  else
    config_atomic_replace "$tmp" "$dst" "$mode" || { rm -f "$tmp"; return 1; }
    CONFIG_MERGE_ACTION=merged
  fi
  rm -f "$tmp"
}

# ~/.ssh/config is a file this setup asks you to edit — the shipped version
# carries an example Host block and says so — which makes its content yours,
# not ours. The baseline adds host-key privacy, key rotation, and a portable
# terminal type. Connection tuning and explicit TERM assignments are preserved.
#
# A directive already written, with any value, is a decision and is left alone,
# unless CONFIG_ADOPT names the file: then the shipped `Host *` directives
# replace the same ones before any Host or Match line and in `Host *` blocks,
# and host blocks stay.
ssh_config_declares() {
  grep -Eiq "^[[:space:]]*$1([[:space:]]|=)" "$2"
}

ssh_config_parses() {
  ssh -G -F "$1" localhost >/dev/null 2>&1
}

# ssh does not normalise its booleans consistently: HashKnownHosts resolves to
# yes/no while UpdateHostKeys resolves to true/false, so read the effective
# value rather than comparing against the literal that was written.
ssh_config_is_enabled() {
  local value
  value=$(ssh -G -F "$1" localhost 2>/dev/null \
    | awk -v key="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')" \
        '$1 == key { print $2; exit }')
  [[ "$value" == yes || "$value" == true ]]
}

# ssh_config_adopt_defaults <shipped> <file> — rewrite <file> so the shipped
# `Host *` directives, other than SetEnv, are the global ones. The block is
# read from a file: BSD awk rejects a newline in a -v value.
ssh_config_adopt_defaults() {
  local src="$1" file="$2"
  awk '
      /^[[:space:]]*Host[[:space:]]+\*[[:space:]]*$/ { inside = 1; next }
      tolower($1) == "host" || tolower($1) == "match" { inside = 0 }
      inside && $0 !~ /^[[:space:]]*(#|$)/ && tolower($1) != "setenv" { print }
    ' "$src" > "$file.block" || { rm -f "$file.block"; return 1; }
  grep -Eq '^[[:space:]]*Host[[:space:]]+\*[[:space:]]*$' "$file" || printf '\nHost *\n' >> "$file"
  awk -v blockfile="$file.block" '
      BEGIN {
        while ((getline line < blockfile) > 0) {
          block = block line "\n"
          k = line; sub(/^[[:space:]]+/, "", k); sub(/[[:space:]=].*/, "", k); shipped[tolower(k)] = 1
        }
        global = 1
      }
      {
        k = $0; sub(/^[[:space:]]+/, "", k); sub(/[[:space:]=].*/, "", k); k = tolower(k)
        if (k == "host" || k == "match") global = k == "host" && $2 == "*" && (NF == 2 || $3 ~ /^#/)
        else if (global && (k in shipped)) next
        print
        if (!placed && $0 ~ /^[[:space:]]*Host[[:space:]]+\*[[:space:]]*$/) { printf "%s", block; placed = 1 }
      }
    ' "$file" > "$file.next" && mv -f "$file.next" "$file"
  local status=$?
  rm -f "$file.block"
  return "$status"
}

merge_ssh_config() {
  local src="$1" dst="$2" mode="$3" tmp keyword value terminal_env adopt=0
  local -a added=()
  config_adopt_requested "$dst" && adopt=1

  # An unparseable file is not something to merge into; postflight reports it.
  ssh_config_parses "$dst" || return 1
  ((adopt)) || grep -Eq '^[[:space:]]*Host[[:space:]]+\*[[:space:]]*$' "$dst" || return 1

  tmp=$(mktemp "${TMPDIR:-/tmp}/ssh-config.XXXXXX") || return 1
  if ! cp "$dst" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  if ((adopt)) && ! ssh_config_adopt_defaults "$src" "$tmp"; then
    rm -f "$tmp" "$tmp.next"
    return 1
  fi

  while read -r keyword value; do
    [[ -n "$keyword" ]] || continue
    ssh_config_declares "$keyword" "$tmp" && continue
    # Insert inside the `Host *` block instead of appending: a Host or Match
    # line further down would otherwise capture the directive.
    if ! awk -v line="    $keyword $value" '
        { print }
        !inserted && /^[[:space:]]*Host[[:space:]]+\*[[:space:]]*$/ {
          print line
          inserted = 1
        }
      ' "$tmp" > "$tmp.next"; then
      rm -f "$tmp" "$tmp.next"
      return 1
    fi
    mv -f "$tmp.next" "$tmp"
    added+=("$keyword")
  done <<'BASELINE'
HashKnownHosts yes
UpdateHostKeys yes
BASELINE

  terminal_env=$(ssh -G -F "$src" localhost 2>/dev/null \
    | awk '$1 == "setenv" { for (i = 2; i <= NF; i++) if ($i ~ /^TERM=/) { print $i; exit } }') || {
    rm -f "$tmp"
    return 1
  }
  # SetEnv is a first-value-wins list. Extend existing lists and keep the
  # fallback last so host-specific environment settings retain precedence.
  if [[ -n "$terminal_env" ]]; then
    if ! awk -v terminal_env="$terminal_env" -v adopt="$adopt" '
        BEGIN { top = 1 }
        tolower($1) == "host" || tolower($1) == "match" {
          global = tolower($1) == "host" && $2 == "*" && (NF == 2 || $3 ~ /^#/)
          top = 0
        }
        tolower($0) ~ /^[[:space:]]*setenv([[:space:]]|=)/ {
          if (global) has_global = 1
          if ($0 !~ /[[:space:]"=]TERM=/) {
            match($0, /^[[:space:]]*[^[:space:]=]+[[:space:]=]+/)
            $0 = substr($0, 1, RLENGTH) terminal_env " " substr($0, RLENGTH + 1)
          } else if (adopt && (global || top) && match($0, /[[:space:]"=]TERM=[^[:space:]"]*/)) {
            $0 = substr($0, 1, RSTART) terminal_env substr($0, RSTART + RLENGTH)
          }
        }
        { print }
        END { if (!has_global) printf "\nHost *\n    SetEnv %s\n", terminal_env }
      ' "$tmp" > "$tmp.next"; then
      rm -f "$tmp" "$tmp.next"
      return 1
    fi
    mv -f "$tmp.next" "$tmp" || { rm -f "$tmp" "$tmp.next"; return 1; }
  fi

  if cmp -s "$tmp" "$dst"; then
    rm -f "$tmp"
    CONFIG_MERGE_ACTION=unchanged
    return 0
  fi

  # Prove the result before it replaces anything: it must still parse, and
  # every directive added must actually be in force.
  if ! ssh_config_parses "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  for keyword in ${added[@]+"${added[@]}"}; do
    if ! ssh_config_is_enabled "$tmp" "$keyword"; then
      rm -f "$tmp"
      return 1
    fi
  done

  if ! config_merge_commit "$tmp" "$dst" "$mode"; then
    rm -f "$tmp"
    return 1
  fi
  rm -f "$tmp"
}

# ~/.npmrc is npm's own config, not something this setup owns outright: a user
# may legitimately have set a registry, a proxy, or their own prefix. Only the
# keys that are absent are filled in, so a second run writes nothing and a
# user-chosen prefix survives. Rewriting the whole file — the `cat > ~/.npmrc`
# that the NodeSource instructions suggest — would silently drop the rest.
npmrc_has_key() {
  grep -Eq "^[[:space:]]*$1[[:space:]]*=" "$2"
}

merge_npmrc() {
  local src="$1" dst="$2" mode="$3" tmp changed=0 key
  tmp=$(mktemp "${TMPDIR:-/tmp}/npmrc.XXXXXX") || return 1
  cp "$dst" "$tmp" || { rm -f "$tmp"; return 1; }
  # npm tolerates a missing trailing newline; appending to a file without one
  # would otherwise splice the new key onto the last line.
  [[ -s "$tmp" ]] && [[ -n "$(tail -c1 "$tmp")" ]] && printf '\n' >> "$tmp"

  # Under CONFIG_ADOPT the generated keys take the generated values.
  if config_adopt_requested "$dst"; then
    if ! config_apply_keys "$src" "$tmp" > "$tmp.next" || ! mv -f "$tmp.next" "$tmp" \
        || ! config_merge_commit "$tmp" "$dst" "$mode"; then
      rm -f "$tmp" "$tmp.next"
      return 1
    fi
    rm -f "$tmp"
    return 0
  fi
  if ! npmrc_has_key prefix "$tmp"; then
    printf 'prefix=%s\n' "$NPM_PACKAGES" >> "$tmp"
    changed=1
  fi

  # A cache inside the prefix buries hundreds of megabytes of throwaway data
  # in the tree `npm ls -g` walks, and hides it from anything clearing caches
  # under ~/.cache. Only that exact value is rewritten — it is this project's
  # to set; any other cache line is the user's and is left alone.
  if npmrc_has_key cache "$tmp"; then
    # Compared as an exact string, never as a pattern: a prefix under $HOME can
    # contain regex metacharacters, and `.` in a path would otherwise match any
    # character and rewrite a cache line the user chose. awk is used for the
    # same reason, and because `sed -i` differs between GNU and BSD.
    if awk -v want="$NPM_PACKAGES/cache" '
        match($0, /^[[:space:]]*cache[[:space:]]*=[[:space:]]*/) {
          val = substr($0, RLENGTH + 1)
          sub(/[[:space:]]+$/, "", val)
          if (val == want) { found = 1 }
        }
        END { exit !found }' "$tmp"; then
      if ! awk -v want="$NPM_PACKAGES/cache" -v repl="$NPM_CACHE" '
        match($0, /^[[:space:]]*cache[[:space:]]*=[[:space:]]*/) {
          val = substr($0, RLENGTH + 1)
          sub(/[[:space:]]+$/, "", val)
          if (val == want) { print "cache=" repl; next }
        }
        { print }' "$tmp" > "$tmp.new"; then
        rm -f "$tmp" "$tmp.new"
        return 1
      fi
      if ! mv -f "$tmp.new" "$tmp"; then
        rm -f "$tmp" "$tmp.new"
        return 1
      fi
      changed=1
    fi
  else
    printf 'cache=%s\n' "$NPM_CACHE" >> "$tmp"
    changed=1
  fi

  # Quality-of-life defaults, each filled in only when absent so an explicit
  # choice survives. fund/audit remove a network round trip and a sponsorship
  # banner from every install; engine-strict refuses a package whose declared
  # engines exclude this Node instead of failing later at runtime.
  for key in 'fund=false' 'audit=false' 'engine-strict=true'; do
    npmrc_has_key "${key%%=*}" "$tmp" && continue
    printf '%s\n' "$key" >> "$tmp"
    changed=1
  done

  if ((changed)); then
    config_atomic_replace "$tmp" "$dst" "$mode" || { rm -f "$tmp"; return 1; }
    CONFIG_MERGE_ACTION=merged
  else
    CONFIG_MERGE_ACTION=unchanged
  fi
  rm -f "$tmp"
}

# The prefix is an absolute path under $HOME, so this file is host-specific and
# generated rather than shipped. ~/.bashrc and ~/.profile export the same
# NPM_PACKAGES and put its bin directory on PATH.
stage_npm_config() {
  local tmp dst="$HOME/.npmrc"
  # Derived from $HOME, deliberately not from an inherited NPM_PACKAGES.
  # ~/.bashrc exports that variable, so honouring it would make a setup run
  # from an already-configured shell take its prefix from the invoking
  # environment rather than from the home directory being converged — wrong
  # the moment the two differ, as under `sudo -H` or when provisioning another
  # account. A prefix the user genuinely chose is preserved by merge_npmrc
  # reading the existing ~/.npmrc, which is the right place to express it.
  NPM_PACKAGES="$HOME/.npm/packages"
  # The cache is throwaway data, so it belongs in ~/.cache and not inside the
  # prefix, which is a tree of installed packages that `npm ls -g` walks.
  NPM_CACHE="$HOME/.cache/npm"
  # bin/ and lib/node_modules/ are created here rather than left to npm's first
  # global install: ~/.bashrc adds a PATH entry only for a directory that
  # exists, so without them the prefix would not be on PATH until the shell
  # after the one that installed the first package.
  mkdir -p "$NPM_PACKAGES/bin" "$NPM_PACKAGES/lib/node_modules"
  tmp=$(mktemp "${TMPDIR:-/tmp}/npmrc-desired.XXXXXX") || return 1
  printf 'prefix=%s\ncache=%s\nfund=false\naudit=false\nengine-strict=true\n' \
    "$NPM_PACKAGES" "$NPM_CACHE" > "$tmp"
  install_regular_file "$tmp" "$dst" generated/npmrc 0644 merge_npmrc
  rm -f "$tmp"
}

# Keep host-local snippets private and install setup's PATH snippet.
stage_shell_env() {
  local dir="$HOME/.config/shell" env_dir="$HOME/.config/shell/env.d"
  local repo="$1" file mode

  # Never follow a symlink here: it would apply modes outside the directory.
  if [[ -L "$dir" || ( -e "$dir" && ! -d "$dir" ) ]]; then
    config_record_conflict "$dir"
    warn "  expected an ordinary directory; no environment path was changed"
    return 0
  fi
  mkdir -p "$dir"
  if [[ -L "$env_dir" || ( -e "$env_dir" && ! -d "$env_dir" ) ]]; then
    config_record_conflict "$env_dir"
    warn "  expected an ordinary directory; no environment path was changed"
    return 0
  fi
  mkdir -p "$env_dir"
  chmod 0700 "$dir" "$env_dir" 2>/dev/null \
    || warn "could not set mode 0700 on $dir and $env_dir"

  # Anything else becomes a conflict, so no credential path leaves this dir.
  while IFS= read -r -d '' file; do
    if [[ -L "$file" || ! -f "$file" ]]; then
      config_record_conflict "$file"
      warn "  environment entries must be ordinary files; preserving this object"
      continue
    fi
    mode=$(config_file_mode "$file")
    # Mask the bits: stat drops leading zeros, so 0000 reads back as "0".
    if [[ "$mode" =~ ^[0-7]+$ ]] && ! (( 8#$mode & 8#77 )); then
      continue
    fi
    if chmod go-rwx "$file" 2>/dev/null; then
      info "made environment snippet private: $file (was mode ${mode:-unknown})"
    else
      warn "could not make environment snippet private: $file (mode ${mode:-unknown})"
    fi
  done < <(find "$env_dir" -mindepth 1 -maxdepth 1 -print0)

  if [[ -d "$HOME/.local/share/workspace-setup/bin" ]]; then
    install_repo_config "$repo" dotfiles/config/shell/workspace-setup-path.sh \
      "$env_dir/99-workspace-setup-path.sh" 0600 || return 1
  fi
  install_repo_config "$repo" dotfiles/config/shell/README "$dir/README"
}

install_repo_config() {
  local repo="$1" relative="$2" dst="$3" mode="${4:-0644}" merge_fn="${5:-}"
  install_regular_file "$repo/$relative" "$dst" "$relative" "$mode" "$merge_fn"
}

remove_legacy_tmux_config() {
  local dst="$HOME/.tmux.conf"
  [[ -e "$dst" || -L "$dst" ]] || return 0
  if [[ -L "$dst" ]]; then
    case "$(readlink "$dst")" in
      workspace-setup/dotfiles/*|*/workspace-setup/dotfiles/*) ;;
      *) warn "preserving user-owned tmux config: $dst"; return 0 ;;
    esac
    if [[ -e "$dst" ]] && ! config_file_is_known dotfiles/tmux.conf "$dst"; then
      config_atomic_replace "$dst" "$dst" 0644 || return 1
      warn "preserving user-edited tmux config as a regular file: $dst"
      return 0
    fi
  elif ! config_file_is_known dotfiles/tmux.conf "$dst"; then
    warn "preserving user-owned tmux config: $dst"
    return 0
  fi
  rm -- "$dst"
  info "removed managed tmux config: $dst"
}

# The bundled skills reach agents through manifests/skills.tsv and the shared
# store. Earlier runs copied them into each agent's own directory: a copy whose
# every file is a version this repository shipped is removed, and anything
# else is preserved, or moved to ~/.agents/superseded/ under CONFIG_ADOPT.
# A directory linked to the store is the store itself.
retire_bundled_skill_copies() {
  local store="${AGENTS_STORE:-${AGENTS_HOME:-$HOME/.agents}/skills}" skill dir copy file known saved
  for skill in workspace-tools apple-container-amd64; do
    for dir in "$(agent_home claude-code)/skills" "$(agent_home codex)/skills" \
        "${XDG_CONFIG_HOME:-$HOME/.config}/opencode/skills" "$(agent_home github-copilot)/skills"; do
      copy="$dir/$skill"
      [[ -d "$copy" && ! -L "$copy" && ! "$copy" -ef "$store/$skill" ]] || continue
      known=1
      while IFS= read -r -d '' file; do
        config_file_is_known "dotfiles/agents/skills/$skill/${file#"$copy/"}" "$file" \
          || { known=""; break; }
      done < <(find "$copy" -type f -print0)
      if [[ -n "$known" ]]; then
        rm -rf -- "$copy" || return 1
        info "removed the copied $skill skill from $dir; the shared skill store provides it"
      elif config_adopt_requested "$copy"; then
        saved="${AGENTS_HOME:-$HOME/.agents}/superseded/$(date -u +%Y%m%dT%H%M%SZ)/$(basename "${dir%/skills}")"
        { mkdir -p "$saved" && mv -- "$copy" "$saved/$skill"; } || return 1
        info "moved the edited $skill skill from $dir to $saved; the shared skill store provides it"
      else
        warn "preserving $copy: it differs from every version this repository shipped"
      fi
    done
  done
}

# Under CONFIG_ADOPT a default replaces the value the user set.
git_config_set_default() {
  local dst="$1" key="$2" value="$3"
  if config_adopt_requested "$dst"; then
    git_config_set_value "$@"
    return
  fi
  if ! git config -f "$dst" --get "$key" >/dev/null 2>&1; then
    git config -f "$dst" "$key" "$value"
    GIT_CONFIG_CHANGED=1
  fi
}

git_config_set_value() {
  local dst="$1" key="$2" value="$3" current
  current=$(git config -f "$dst" --get-all "$key" 2>/dev/null || true)
  if [[ "$current" != "$value" ]]; then
    git config -f "$dst" --replace-all "$key" "$value"
    GIT_CONFIG_CHANGED=1
  fi
}

stage_git_config() {
  local repo="$1" dst="$HOME/.gitconfig" gh_bin git_name git_email tmp backup=''
  local name_was_set=0 email_was_set=0
  [[ ${GIT_NAME+x} ]] && name_was_set=1
  [[ ${GIT_EMAIL+x} ]] && email_was_set=1

  gh_bin=$(command -v gh 2>/dev/null || true)
  git_name="${GIT_NAME:-$(git config --global user.name 2>/dev/null || true)}"
  git_email="${GIT_EMAIL:-$(git config --global user.email 2>/dev/null || true)}"
  git_name="${git_name:-Your Name}"
  git_email="${git_email:-you@example.com}"

  # Under CONFIG_ADOPT a link of any origin is detached like a legacy one.
  if [[ -L "$dst" ]] && ! config_is_legacy_link "$dst" "$repo/setup.sh" \
      && ! config_adopt_requested "$dst"; then
    config_record_conflict "$dst"
    warn "  refusing to write through a non-setup ~/.gitconfig symlink"
    return 0
  fi

  if [[ -L "$dst" && -e "$dst" ]]; then
    if [[ -f "$dst" ]]; then
      config_atomic_replace "$dst" "$dst" 0644
      CONFIG_MIGRATED_COUNT=$((CONFIG_MIGRATED_COUNT + 1))
      info "detached legacy ~/.gitconfig link while preserving its content"
    else
      config_record_conflict "$dst"
      warn "  legacy ~/.gitconfig link resolves to a non-file object"
      return 0
    fi
  fi

  if [[ ! -e "$dst" || -L "$dst" ]]; then
    tmp=$(mktemp "${TMPDIR:-/tmp}/gitconfig.XXXXXX") || return 1
    git config -f "$tmp" user.name "$git_name"
    git config -f "$tmp" user.email "$git_email"
    git config -f "$tmp" core.pager delta
    git config -f "$tmp" interactive.diffFilter 'delta --color-only'
    git config -f "$tmp" delta.navigate true
    git config -f "$tmp" delta.line-numbers true
    git config -f "$tmp" delta.hyperlinks true
    git config -f "$tmp" delta.syntax-theme 'Catppuccin Mocha'
    git config -f "$tmp" merge.conflictStyle zdiff3
    git config -f "$tmp" diff.colorMoved default
    git config -f "$tmp" init.defaultBranch main
    git config -f "$tmp" url."git@github.com:".pushInsteadOf https://github.com/
    git config -f "$tmp" url."git@gist.github.com:".pushInsteadOf https://gist.github.com/
    install_regular_file "$tmp" "$dst" generated/gitconfig 0644
    rm -f "$tmp"
  fi

  [[ -f "$dst" && ! -L "$dst" ]] || return 0
  if ! git config -f "$dst" --list >/dev/null 2>&1; then
    config_record_conflict "$dst"
    warn "  ~/.gitconfig is not parseable; no semantic merge was attempted"
    return 0
  fi

  if config_adopt_requested "$dst"; then
    backup=$(config_backup_path "$dst")
    cp -p "$dst" "$backup" || { warn "could not copy $dst before adopting setup's Git settings"; return 1; }
  fi
  GIT_CONFIG_CHANGED=0
  if (( name_was_set )); then
    git_config_set_value "$dst" user.name "$git_name"
  else
    git_config_set_default "$dst" user.name "$git_name"
  fi
  if (( email_was_set )); then
    git_config_set_value "$dst" user.email "$git_email"
  else
    git_config_set_default "$dst" user.email "$git_email"
  fi
  git_config_set_default "$dst" core.pager delta
  git_config_set_default "$dst" interactive.diffFilter 'delta --color-only'
  git_config_set_default "$dst" delta.navigate true
  git_config_set_default "$dst" delta.line-numbers true
  git_config_set_default "$dst" delta.hyperlinks true
  git_config_set_default "$dst" delta.syntax-theme 'Catppuccin Mocha'
  git_config_set_default "$dst" merge.conflictStyle zdiff3
  git_config_set_default "$dst" diff.colorMoved default
  git_config_set_default "$dst" init.defaultBranch main

  # Push over SSH, fetch over HTTPS. A credential helper that stores its secret
  # in the macOS Keychain cannot be read from an ssh session — the Security
  # Server refuses to authorize a process with no GUI session and git fails
  # with "Interaction with the Security Server is not allowed" — so an HTTPS
  # push from `ssh mac` cannot authenticate at all. Rewriting only the *push*
  # URL moves authentication onto the ssh key, which needs no keychain, while
  # anonymous HTTPS fetching of public repositories keeps working without a
  # key registered on GitHub.
  git_config_set_default "$dst" url."git@github.com:".pushInsteadOf https://github.com/
  git_config_set_default "$dst" url."git@gist.github.com:".pushInsteadOf https://gist.github.com/

  # Git Credential Manager handles the HTTPS remotes gh does not: Azure DevOps,
  # GitLab, Bitbucket. Its own `configure` resets the global helper list and
  # adds itself by absolute path. Earlier versions of this setup wrote the bare
  # name, which git runs as the nonexistent `git credential-git-credential-manager`.
  local gcm="$HOME/.local/bin/git-credential-manager" helper other_helper=''
  if [[ "$OS_KIND" == linux && -x "$gcm" ]]; then
    if git config -f "$dst" --unset-all credential.helper '^git-credential-manager$'; then
      GIT_CONFIG_CHANGED=1
    fi
    while IFS= read -r helper; do
      [[ -z "$helper" || "$helper" -ef "$gcm" ]] || other_helper=$helper
    done < <(git config -f "$dst" --get-all credential.helper 2>/dev/null || true)
    if [[ -n "$other_helper" ]] && ! config_adopt_requested "$dst"; then
      # Somebody chose this. Leave it and say so, rather than redirecting their
      # credentials to a different store behind their back.
      warn "keeping the configured credential.helper '$other_helper'; git-credential-manager is installed but not wired up"
    else
      if [[ "$(git config -f "$dst" --get-all credential.helper 2>/dev/null || true)" \
          != "$(printf '\n%s' "$gcm")" ]]; then
        if ! GIT_CONFIG_GLOBAL="$dst" "$gcm" configure </dev/null >/dev/null; then
          warn "git-credential-manager configure failed"
          return 1
        fi
        GIT_CONFIG_CHANGED=1
      fi
      git_config_set_default "$dst" credential.credentialStore "${GCM_CREDENTIAL_STORE:-secretservice}"
    fi
  fi

  # gh's own setup replaces every helper for github.com and gist.github.com
  # with an empty reset, which keeps the global helper away from them, and
  # itself. GH_PATH fixes the path it records: unset, it records the first
  # PATH entry that resolves to it, which is the selection directory's link.
  # GH_TELEMETRY=false keeps this call from reporting usage or creating gh's
  # device-id state.
  [[ ! -L "$gh_bin" || "${gh_bin%/*}" != "$HOME/.local/share/workspace-setup/bin" ]] \
    || gh_bin=$(readlink "$gh_bin")
  if [[ -x "$gh_bin" ]]; then
    local host gh_needed=0
    for host in github.com gist.github.com; do
      [[ "$(git config -f "$dst" --get-all "credential.https://$host.helper" 2>/dev/null || true)" \
        == "$(printf '\n!%s auth git-credential' "$gh_bin")" ]] || gh_needed=1
    done
    if ((gh_needed)); then
      if ! GH_PATH="$gh_bin" GH_TELEMETRY=false GIT_CONFIG_GLOBAL="$dst" \
          "$gh_bin" auth setup-git --hostname github.com --force </dev/null; then
        warn "gh auth setup-git failed"
        return 1
      fi
      GIT_CONFIG_CHANGED=1
    fi
  else
    info "gh is not installed; Git has no credential helper for GitHub"
  fi
  if (( GIT_CONFIG_CHANGED )); then
    CONFIG_MERGED_COUNT=$((CONFIG_MERGED_COUNT + 1))
    info "merged missing baseline settings into ~/.gitconfig${backup:+ (previous content kept at $backup)}"
  elif [[ -n "$backup" ]]; then
    rm -f -- "$backup"
  fi
}

stage_dotfiles() {
  local repo claude_home claude_overlay claude_src claude_combined='' codex_home copilot_home
  local antigravity_home opencode_config
  repo=$(repo_dir)
  claude_home=$(claude_config_home)
  codex_home=$(agent_home codex)
  copilot_home=$(agent_home github-copilot)
  antigravity_home=$(agent_home antigravity)
  opencode_config=$(opencode_config_path opencode.jsonc)

  remove_legacy_tmux_config
  stage_shell_env "$repo"

  install_repo_config "$repo" dotfiles/bashrc "$HOME/.bashrc" 0644 bash_path_semantically_compliant
  install_repo_config "$repo" dotfiles/bash_profile "$HOME/.bash_profile" 0644 bash_path_semantically_compliant
  install_repo_config "$repo" dotfiles/profile "$HOME/.profile" 0644 profile_path_semantically_compliant
  if [[ "$OS_KIND" == macos ]]; then
    install_repo_config "$repo" dotfiles/zshenv "$HOME/.zshenv" 0644 zsh_path_semantically_compliant
    install_repo_config "$repo" dotfiles/zprofile "$HOME/.zprofile" 0644 zsh_path_semantically_compliant
    install_repo_config "$repo" dotfiles/zshrc "$HOME/.zshrc" 0644 zshrc_semantically_compliant
  fi
  install_repo_config "$repo" dotfiles/inputrc   "$HOME/.inputrc"
  install_repo_config "$repo" dotfiles/nanorc    "$HOME/.nanorc"

  # himalaya completion, generated from the installed binary on first Tab.
  # himalaya ≥ 2.0 writes its completion script to a file and prints a status
  # line, while the Homebrew formula captures stdout — so the completion files
  # brew ships are one-line syntax errors, reinstated by every upgrade.
  # ~/.bashrc skips brew's copy (BASH_COMPLETION_COMPAT_IGNORE) and
  # bash-completion lazy-loads this loader instead; zsh gets a #compdef stub on
  # fpath ahead of brew's site-functions. On Linux the upstream himalaya
  # artifact ships no completion at all, so the loader is the provider there
  # too. Linux stays bash-only, so the zsh stub is macOS-owned.
  install_repo_config "$repo" dotfiles/local/share/bash-completion/completions/himalaya \
    "$HOME/.local/share/bash-completion/completions/himalaya"
  if [[ "$OS_KIND" == macos ]]; then
    install_repo_config "$repo" dotfiles/local/share/zsh/site-functions/_himalaya \
      "$HOME/.local/share/zsh/site-functions/_himalaya"
  fi

  stage_git_config "$repo"
  stage_npm_config

  install_repo_config "$repo" dotfiles/config/kitty/kitty.conf \
    "$HOME/.config/kitty/kitty.conf"
  # kitty.conf ends in `include platform.conf`. The platform layer carries the
  # keymap's base modifier, the font size, and the window chrome — all of which
  # are genuinely different per OS rather than merely tuned: a Cmd-based keymap
  # loads without complaint on Linux and then never fires, because GNOME Shell
  # grabs Super before kitty sees it.
  if [[ "$OS_KIND" == macos ]]; then
    install_repo_config "$repo" dotfiles/config/kitty/platform-macos.conf \
      "$HOME/.config/kitty/platform.conf"
  else
    install_repo_config "$repo" dotfiles/config/kitty/platform-linux.conf \
      "$HOME/.config/kitty/platform.conf"
  fi
  install_repo_config "$repo" dotfiles/config/kitty/current-theme.conf \
    "$HOME/.config/kitty/current-theme.conf"
  install_repo_config "$repo" dotfiles/config/kitty/ssh.conf \
    "$HOME/.config/kitty/ssh.conf"
  install_repo_config "$repo" dotfiles/config/kitty/startup.session \
    "$HOME/.config/kitty/startup.session"

  install_repo_config "$repo" dotfiles/config/bat/config \
    "$HOME/.config/bat/config"
  install_repo_config "$repo" 'dotfiles/config/bat/themes/Catppuccin Mocha.tmTheme' \
    "$HOME/.config/bat/themes/Catppuccin Mocha.tmTheme"

  install_repo_config "$repo" dotfiles/config/yazi/yazi.toml \
    "$HOME/.config/yazi/yazi.toml"
  install_repo_config "$repo" dotfiles/config/yazi/keymap.toml \
    "$HOME/.config/yazi/keymap.toml"
  install_repo_config "$repo" dotfiles/config/direnv/direnvrc \
    "$HOME/.config/direnv/direnvrc"
  # uv's own installer writes ~/.config/uv/uv-receipt.json beside this; the two
  # files are independent and neither disturbs the other.
  install_repo_config "$repo" dotfiles/config/uv/uv.toml \
    "$HOME/.config/uv/uv.toml"
  install_repo_config "$repo" dotfiles/config/gh/config.yml \
    "$HOME/.config/gh/config.yml"
  install_repo_config "$repo" dotfiles/config/opencode/opencode.jsonc \
    "$opencode_config" 0644 merge_opencode_settings
  if [[ "$OS_KIND" == linux ]]; then
    install_repo_config "$repo" dotfiles/config/environment.d/10-ssh-agent.conf \
      "$HOME/.config/environment.d/10-ssh-agent.conf"
  fi

  # stage_container_config lives in scripts/stage_macos_container_config.sh,
  # which setup.sh sources only after it has detected Darwin.
  if [[ "$OS_KIND" == macos && -z "${SKIP_CONTAINER:-}" ]]; then
    stage_container_config "$repo"
  fi

  # Settings only one user wants, kept beside their manifest profiles, outrank
  # the shipped values; values already in the file outrank both.
  claude_src="$repo/dotfiles/claude/settings.json"
  claude_overlay="$(agents_user_dir)/claude-settings.json"
  if [[ -f "$claude_overlay" ]]; then
    claude_combined=$(mktemp "${TMPDIR:-/tmp}/claude-settings.XXXXXX") || return 1
    if jq empty "$claude_overlay" 2>/dev/null \
        && settings_json_merge "$claude_src" "$claude_overlay" 1 > "$claude_combined"; then
      claude_src=$claude_combined
    else
      warn "could not read $claude_overlay; applying the shipped Claude settings alone"
    fi
  fi
  install_regular_file "$claude_src" "$claude_home/settings.json" dotfiles/claude/settings.json \
    0644 merge_settings_json
  [[ -z "$claude_combined" ]] || rm -f -- "$claude_combined"
  install_repo_config "$repo" dotfiles/claude/statusline.sh "$claude_home/statusline.sh" 0755 \
    keep_user_statusline
  install_repo_config "$repo" dotfiles/codex/rules/default.rules \
    "$codex_home/rules/default.rules"
  codex_allow_buildx_state
  # Copilot takes user deny rules only from organization policy
  # (`copilot help permissions`, 1.0.115), so a user hook applies them.
  install_repo_config "$repo" dotfiles/copilot/hooks/workspace-setup-guardrails.json \
    "$copilot_home/hooks/workspace-setup-guardrails.json"
  install_repo_config "$repo" dotfiles/copilot/hooks/workspace-setup-guardrails.sh \
    "$copilot_home/hooks/workspace-setup-guardrails.sh"
  install_repo_config "$repo" dotfiles/gemini/antigravity-cli/settings.json \
    "$antigravity_home/antigravity-cli/settings.json" 0644 merge_settings_json

  retire_bundled_skill_copies || return 1

  mkdir -p "$HOME/.ssh"
  chmod 0700 "$HOME/.ssh"
  mkdir -p "$HOME/.ssh/controlmasters"
  chmod 0700 "$HOME/.ssh/controlmasters"
  install_repo_config "$repo" dotfiles/ssh/config "$HOME/.ssh/config" 0600 merge_ssh_config

  if ubuntu_headless_browser; then
    install_repo_config "$repo" dotfiles/config/cd4a/config.json \
      "${XDG_CONFIG_HOME:-$HOME/.config}/cd4a/config.json" 0644 merge_settings_json
    install_repo_config "$repo" dotfiles/agent-browser/config.json \
      "$HOME/.agent-browser/config.json" 0644 merge_settings_json
  fi

  ok "configuration: installed=$CONFIG_INSTALLED_COUNT migrated=$CONFIG_MIGRATED_COUNT upgraded=$CONFIG_UPGRADED_COUNT merged=$CONFIG_MERGED_COUNT kept=$CONFIG_KEPT_COUNT unchanged=$CONFIG_UNCHANGED_COUNT conflicts=$CONFIG_CONFLICT_COUNT"
}
