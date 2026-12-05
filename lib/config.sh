#!/usr/bin/env bash
# lib/config.sh — state-aware regular-file convergence.
#
# There is deliberately no persistent setup receipt. Decisions are made from
# the target itself plus historical hashes shipped in this temporary payload:
#   missing                       -> install an ordinary file atomically
#   identical                     -> no-op
#   legacy workspace-setup link   -> replace with an ordinary file
#   exact known shipped version   -> upgrade atomically
#   unknown/user-owned content    -> preserve unless a format-aware merge is
#                                    supplied by the caller
# CONFIG_ADOPT reverses the last rule: the shipped version wins, backup first.
# shellcheck disable=SC2034 # action globals are consumed by separately sourced stages

CONFIG_INSTALLED_COUNT=${CONFIG_INSTALLED_COUNT:-0}
CONFIG_MIGRATED_COUNT=${CONFIG_MIGRATED_COUNT:-0}
CONFIG_UPGRADED_COUNT=${CONFIG_UPGRADED_COUNT:-0}
CONFIG_MERGED_COUNT=${CONFIG_MERGED_COUNT:-0}
CONFIG_UNCHANGED_COUNT=${CONFIG_UNCHANGED_COUNT:-0}
CONFIG_KEPT_COUNT=${CONFIG_KEPT_COUNT:-0}
CONFIG_CONFLICT_COUNT=${CONFIG_CONFLICT_COUNT:-0}
CONFIG_CONFLICT_PATHS=${CONFIG_CONFLICT_PATHS:-}
CONFIG_LAST_ACTION=none
# Why a merge callback refused. It runs before anything has named the file, so
# printing from inside it would land the detail above its own heading.
CONFIG_MERGE_REASON=${CONFIG_MERGE_REASON:-}
# Where config_merge_commit copied a file before an adopting merge changed it.
CONFIG_MERGE_BACKUP=${CONFIG_MERGE_BACKUP:-}

# JSONC edits use Microsoft's parser, preserving comments and trailing commas.
config_jsonc() {
  local tools_dir tmp status=0
  tools_dir="$(dirname "${BASH_SOURCE[0]}")/../tools/jsonc"
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/setup-jsonc.XXXXXX") || return 1
  cp "$tools_dir/package.json" "$tools_dir/package-lock.json" "$tmp/" || status=1
  if ((status == 0)); then
    npm update --prefix "$tmp" --cache "$tmp/cache" --ignore-scripts --no-audit --no-fund >&2 || status=1
  fi
  if ((status == 0)); then
    NODE_PATH="$tmp/node_modules" node "$tools_dir/config.cjs" "$@" || status=1
  fi
  rm -rf "$tmp"
  return "$status"
}

config_json_read() {
  if jq empty "$1" >/dev/null 2>&1; then
    cat "$1"
  else
    config_jsonc read "$1"
  fi
}

config_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    return 1
  fi
}

# The octal permission bits of a path, as stat spells them on this platform.
config_file_mode() {
  if [[ "${OS_KIND:-}" == macos ]]; then
    stat -f '%Lp' "$1" 2>/dev/null
  else
    stat -c '%a' "$1" 2>/dev/null
  fi
}

config_hash_is_known() {
  local key="$1" hash="$2"
  local inventory="${KNOWN_CONFIG_HASHES_FILE:-$(repo_dir)/lib/known-config-hashes.tsv}"
  [[ -r "$inventory" ]] || return 1
  awk -F '\t' -v key="$key" -v hash="$hash" \
    '$1 == key && $2 == hash { found = 1 } END { exit !found }' "$inventory"
}

# A shipped version picks up additions that do not make it user content: the
# appended blocks config_strip_appended removes, and the env.d loader
# shell_env_loader_converge inserts. The appended blocks are removed first,
# then the loader as well, because a shipped file may end with its own loader.
config_file_is_known() {
  local key="$1" file="$2" tmp hash variant
  hash=$(config_sha256 "$file" 2>/dev/null) || return 1
  [[ -n "$hash" ]] || return 1
  config_hash_is_known "$key" "$hash" && return 0
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/config-known.XXXXXX") || return 1
  if ! config_strip_appended "$file" > "$tmp/a"; then
    rm -rf -- "$tmp"
    return 1
  fi
  config_strip_env_loader "$tmp/a" > "$tmp/al"
  for variant in a al; do
    cmp -s "$file" "$tmp/$variant" && continue
    hash=$(config_sha256 "$tmp/$variant" 2>/dev/null) || continue
    if [[ -n "$hash" ]] && config_hash_is_known "$key" "$hash"; then
      rm -rf -- "$tmp"
      return 0
    fi
  done
  rm -rf -- "$tmp"
  return 1
}

# The block profile_cli_paths_converge appends to an edited ~/.profile whose own
# PATH changes outrank the selected command providers.
config_profile_cli_paths_block() {
  cat <<'PROFILE'

# Select the workspace CLI providers after profile PATH changes.
_profile_workspace_path="$HOME/.config/shell/env.d/99-workspace-setup-path.sh"
if [ -f "$_profile_workspace_path" ] && [ ! -L "$_profile_workspace_path" ] && [ -r "$_profile_workspace_path" ]; then
  . "$_profile_workspace_path"
fi
unset _profile_workspace_path
PROFILE
}

# Blocks appended to a shell startup file that add nothing the shipped files
# lack, removed wherever they sit:
# - `opencode upgrade` reruns opencode's installer, which appends an empty line,
#   "# opencode" and an export of ~/.opencode/bin.
# - `agy install` (agy 1.5.17) appends two empty lines, its marker and an export
#   of ~/.local/bin to every bash and zsh startup file, even when that
#   directory is already on PATH.
# - profile_cli_paths_converge's block, which the shipped ~/.profile does not
#   need because its env.d loader reads the same file.
config_strip_appended() {
  local block status=0
  block=$(mktemp "${TMPDIR:-/tmp}/config-block.XXXXXX") || return 1
  config_profile_cli_paths_block > "$block"
  awk -v home="$HOME" -v blockfile="$block" '
    BEGIN { while ((getline l < blockfile) > 0) block[++blocklen] = l }
    { line[NR] = $0 }
    END {
      n = NR
      for (i = 1; i <= n; i++) {
        if (line[i] == "" && line[i + 1] == "# opencode" \
            && line[i + 2] == "export PATH=" home "/.opencode/bin:$PATH")
          drop[i] = drop[i + 1] = drop[i + 2] = 1
        if (line[i] == "# Added by Antigravity CLI installer" \
            && line[i + 1] == "export PATH=\"" home "/.local/bin:$PATH\"") {
          drop[i] = drop[i + 1] = 1
          for (j = i - 1; j >= 1 && j >= i - 2 && line[j] == ""; j--) drop[j] = 1
        }
        for (k = 1; k <= blocklen && i + k - 1 <= n && line[i + k - 1] == block[k]; k++) ;
        if (k > blocklen) for (k = 0; k < blocklen; k++) drop[i + k] = 1
      }
      for (i = 1; i <= n; i++) if (!drop[i]) print line[i]
    }' "$1" || status=$?
  rm -f "$block"
  return "$status"
}

# The inverse of shell_env_loader_converge: its loader block and the blank line
# it adds, either directly before the interactivity gate or at the end of the
# file after a blank line.
config_strip_env_loader() {
  awk '
    { line[NR] = $0 }
    END {
      n = NR; from = 0; to = 0
      for (i = 1; i <= n && !from; i++) {
        if (line[i] !~ /^# Host-local environment/) continue
        for (j = i; j <= n; j++) if (line[j] ~ /^unset _(profile_)?env_file$/) break
        if (j > n) break
        if (j + 2 <= n && line[j + 1] == "" && line[j + 2] ~ /return/ \
            && (line[j + 2] ~ /\$-/ || line[j + 2] ~ /PS1/)) { from = i; to = j + 1 }
        else if (j == n && i > 1 && line[i - 1] == "") { from = i - 1; to = j }
      }
      for (i = 1; i <= n; i++) if (!from || i < from || i > to) print line[i]
    }' "$1"
}

# A dotfile byte-identical to the distribution's skeleton copy is not user
# content — it is exactly what adduser/useradd placed there when the account
# was created. Every fresh Ubuntu account starts with /etc/skel/.bashrc
# and /etc/skel/.profile, so without this test the very first run on a new
# Linux user would always classify them as ambiguous and refuse to converge.
config_is_pristine_skel() {
  local dst="$1" skel
  skel="${CONFIG_SKEL_DIR:-/etc/skel}/$(basename "$dst")"
  [[ -f "$skel" && -f "$dst" ]] || return 1
  cmp -s "$skel" "$dst"
}

config_is_legacy_link() {
  local dst="$1" src="$2" target
  [[ -L "$dst" ]] || return 1
  target=$(readlink "$dst")

  # Earlier versions linked files into the dotfiles/ of a checkout named
  # workspace-setup. Also recognize a link directly to this payload when
  # setup.sh is run from a clone. The -ef test covers relative links without
  # requiring GNU readlink.
  case "$target" in
    workspace-setup/dotfiles/*|*/workspace-setup/dotfiles/*) return 0 ;;
  esac
  [[ -e "$dst" && "$dst" -ef "$src" ]]
}

# config_adopt_requested <destination> — true when the operator has asked for
# the shipped configuration to win over what is on the host: a file setup ships
# whole is replaced, and in a file it merges into, its keys take its values.
#
# Without this a conflict is permanent: the file is preserved on every run and
# postflight reports the same failure forever, with no supported way to say "I
# have read the difference, take yours". CONFIG_ADOPT holds either `all` or a
# colon-separated list of destination paths or basenames.
config_adopt_requested() {
  local dst="$1" entry
  [[ -n "${CONFIG_ADOPT:-}" ]] || return 1
  [[ "$CONFIG_ADOPT" == all ]] && return 0
  local IFS=:
  for entry in $CONFIG_ADOPT; do
    [[ "$entry" == "$dst" || "$entry" == "$(basename "$dst")" ]] && return 0
  done
  return 1
}

# config_backup_path <destination> — where adoption copies a file first. zsh
# loads every `_*` file on fpath, so a copy of one is hidden from it.
config_backup_path() {
  local dir base
  dir=$(dirname "$1")
  base=$(basename "$1")
  case "$base" in _*) base=".$base" ;; esac
  printf '%s/%s.superseded.%s\n' "$dir" "$base" "$(date +%Y%m%d%H%M%S)"
}

# config_merge_commit <candidate> <destination> <mode> — finish a merge
# callback: install the candidate when it differs and set CONFIG_MERGE_ACTION.
# Under CONFIG_ADOPT a merge can replace values the user set, so the previous
# file is first copied to CONFIG_MERGE_BACKUP.
config_merge_commit() {
  local candidate="$1" dst="$2" mode="$3"
  if cmp -s "$candidate" "$dst"; then
    CONFIG_MERGE_ACTION=unchanged
    return 0
  fi
  if config_adopt_requested "$dst"; then
    CONFIG_MERGE_BACKUP=$(config_backup_path "$dst")
    cp -p "$dst" "$CONFIG_MERGE_BACKUP" || return 1
  fi
  config_atomic_replace "$candidate" "$dst" "$mode" || return 1
  CONFIG_MERGE_ACTION=merged
}

# config_apply_keys <shipped> <file> — print <file> with each `key = value`
# line of <shipped> in place of the same key in the same [section], adding the
# keys and sections it lacks. For INI-style files such as ~/.npmrc and TOML.
config_apply_keys() {
  awk '
    function keyof(line) { sub(/=.*/, "", line); gsub(/[[:space:]]/, "", line); return line }
    function section(line) { gsub(/[[:space:]]/, "", line); return line }
    function add_missing(s,   i, k) {
      for (i = 1; i <= count[s]; i++) {
        k = name[s, i]
        if (!((s, k) in done)) { print want[s, k]; done[s, k] = 1 }
      }
    }
    NR == FNR {
      if ($0 ~ /^[[:space:]]*\[/) { sec = section($0); if (!(sec in listed)) { listed[sec] = 1; order[++sections] = sec }; next }
      if ($0 ~ /^[[:space:]]*[^#;[:space:]][^=]*=/) { k = keyof($0); want[sec, k] = $0; name[sec, ++count[sec]] = k }
      next
    }
    # Blank lines are held so missing keys join the end of their section.
    /^[[:space:]]*$/ { blanks = blanks $0 "\n"; next }
    /^[[:space:]]*\[/ { add_missing(cur); cur = section($0); seen[cur] = 1 }
    { printf "%s", blanks; blanks = "" }
    /^[[:space:]]*[^#;[:space:]][^=]*=/ {
      k = keyof($0)
      if ((cur, k) in want) { if (!((cur, k) in done)) print want[cur, k]; done[cur, k] = 1; next }
    }
    { print }
    END {
      add_missing(cur)
      printf "%s", blanks
      for (i = 1; i <= sections; i++) if (order[i] != "" && !(order[i] in seen)) { printf "\n%s\n", order[i]; add_missing(order[i]) }
    }
  ' "$1" "$2"
}

config_emit_merge_reason() {
  [[ -n "${CONFIG_MERGE_REASON:-}" ]] || return 0
  warn "  $CONFIG_MERGE_REASON"
  CONFIG_MERGE_REASON=
}

# config_adopt_shipped <source> <destination> [mode] — install the shipped
# version after copying the current file to <destination>.superseded.<timestamp>.
# The user's content is never discarded, only moved aside, so a wrong call is
# recoverable.
config_adopt_shipped() {
  local src="$1" dst="$2" mode="${3:-0644}" backup
  backup=$(config_backup_path "$dst")
  if ! cp -p "$dst" "$backup" 2>/dev/null || ! config_atomic_replace "$src" "$dst" "$mode"; then
    warn "could not adopt $dst; leaving what is there"
    return 1
  fi
  CONFIG_UPGRADED_COUNT=$((CONFIG_UPGRADED_COUNT + 1))
  CONFIG_LAST_ACTION=upgraded
  info "adopted the shipped version of $dst (previous content kept at $backup)"
}

# config_record_conflict <destination> [source] [mode]
config_record_conflict() {
  local dst="$1" src="${2:-}" mode="${3:-0644}"

  if [[ -n "$src" ]] && config_adopt_requested "$dst" && config_adopt_shipped "$src" "$dst" "$mode"; then
    config_emit_merge_reason
    return 0
  fi

  CONFIG_CONFLICT_COUNT=$((CONFIG_CONFLICT_COUNT + 1))
  CONFIG_CONFLICT_PATHS="${CONFIG_CONFLICT_PATHS}${CONFIG_CONFLICT_PATHS:+
}${dst}"
  CONFIG_LAST_ACTION=conflict
  warn "preserving user-owned config: $dst"
  config_emit_merge_reason
}

# config_atomic_replace <source> <destination> [mode]
config_atomic_replace() {
  local src="$1" dst="$2" mode="${3:-0644}"
  local dir base tmp
  dir=$(dirname "$dst")
  base=$(basename "$dst")
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/.${base}.install.XXXXXX") || return 1
  if ! cp "$src" "$tmp" || ! chmod "$mode" "$tmp" || ! mv -f "$tmp" "$dst"; then
    rm -f "$tmp"
    return 1
  fi
}

# install_regular_file <source> <destination> <inventory-key> [mode] [merge-fn]
#
# A merge callback receives (source, destination, mode). It must leave the
# destination untouched and return non-zero when it cannot merge safely. When
# it returns zero it sets CONFIG_MERGE_ACTION to "merged" or "unchanged".
install_regular_file() {
  local src="$1" dst="$2" key="$3" mode="${4:-0644}" merge_fn="${5:-}" target
  CONFIG_LAST_ACTION=none

  if [[ ! -f "$src" ]]; then
    warn "configuration source does not exist: $src"
    return 1
  fi

  if [[ -L "$dst" ]]; then
    if config_is_legacy_link "$dst" "$src"; then
      if [[ ! -e "$dst" ]]; then
        # A link whose target is gone has no content left to preserve.
        config_atomic_replace "$src" "$dst" "$mode"
        CONFIG_MIGRATED_COUNT=$((CONFIG_MIGRATED_COUNT + 1))
        CONFIG_LAST_ACTION=migrated
        info "migrated broken legacy link to regular file: $dst"
        return 0
      fi
      if [[ ! -f "$dst" ]]; then
        config_record_conflict "$dst"
        warn "  legacy link resolves to a non-file object"
        return 0
      fi

      # A live legacy link can contain user edits. Upgrade only byte-identical
      # or known shipped content; otherwise merge safely or detach the current
      # bytes from the checkout and report ambiguity.
      if cmp -s "$src" "$dst"; then
        config_atomic_replace "$src" "$dst" "$mode"
        CONFIG_MIGRATED_COUNT=$((CONFIG_MIGRATED_COUNT + 1))
        CONFIG_LAST_ACTION=migrated
        info "migrated legacy link to regular file: $dst"
        return 0
      fi
      if config_file_is_known "$key" "$dst"; then
        config_atomic_replace "$src" "$dst" "$mode"
        CONFIG_MIGRATED_COUNT=$((CONFIG_MIGRATED_COUNT + 1))
        CONFIG_LAST_ACTION=migrated
        info "migrated and upgraded known legacy link: $dst"
        return 0
      fi
      if [[ -n "$merge_fn" ]]; then
        CONFIG_MERGE_ACTION=
        CONFIG_MERGE_REASON=
        CONFIG_MERGE_BACKUP=
        if "$merge_fn" "$src" "$dst" "$mode"; then
          if [[ "${CONFIG_MERGE_ACTION:-unchanged}" == merged ]]; then
            CONFIG_MERGED_COUNT=$((CONFIG_MERGED_COUNT + 1))
            CONFIG_MIGRATED_COUNT=$((CONFIG_MIGRATED_COUNT + 1))
            CONFIG_LAST_ACTION=merged
            info "merged and detached legacy config link: $dst${CONFIG_MERGE_BACKUP:+ (previous content kept at $CONFIG_MERGE_BACKUP)}"
          elif [[ "$CONFIG_MERGE_ACTION" == kept ]] && config_adopt_requested "$dst" \
              && config_adopt_shipped "$src" "$dst" "$mode"; then
            :
          else
            # The callback confirmed semantic compliance without changing the
            # target. Copy through the link, then atomically replace the link.
            config_atomic_replace "$dst" "$dst" "$mode"
            CONFIG_MIGRATED_COUNT=$((CONFIG_MIGRATED_COUNT + 1))
            CONFIG_LAST_ACTION=migrated
            info "detached compliant legacy config link: $dst"
          fi
          return 0
        fi
      fi

      # Unknown content is kept byte-for-byte, but no longer depends on the
      # checkout. Postflight reports the ambiguity instead of losing edits.
      config_atomic_replace "$dst" "$dst" "$mode"
      CONFIG_MIGRATED_COUNT=$((CONFIG_MIGRATED_COUNT + 1))
      config_record_conflict "$dst" "$src" "$mode"
      [[ "$CONFIG_LAST_ACTION" != conflict ]] \
        || warn "  detached legacy link without replacing its user-edited content"
    else
      target=$(readlink "$dst")
      config_record_conflict "$dst" "$src" "$mode"
      [[ "$CONFIG_LAST_ACTION" != conflict ]] || warn "  non-setup symlink target: $target"
    fi
    return 0
  fi

  if [[ ! -e "$dst" ]]; then
    config_atomic_replace "$src" "$dst" "$mode"
    CONFIG_INSTALLED_COUNT=$((CONFIG_INSTALLED_COUNT + 1))
    CONFIG_LAST_ACTION=installed
    info "installed config: $dst"
    return 0
  fi

  if [[ ! -f "$dst" ]]; then
    config_record_conflict "$dst"
    warn "  expected a file but found another filesystem object"
    return 0
  fi

  if cmp -s "$src" "$dst"; then
    chmod "$mode" "$dst" 2>/dev/null || true
    CONFIG_UNCHANGED_COUNT=$((CONFIG_UNCHANGED_COUNT + 1))
    CONFIG_LAST_ACTION=unchanged
    return 0
  fi

  if config_file_is_known "$key" "$dst"; then
    config_atomic_replace "$src" "$dst" "$mode"
    CONFIG_UPGRADED_COUNT=$((CONFIG_UPGRADED_COUNT + 1))
    CONFIG_LAST_ACTION=upgraded
    info "upgraded known config version: $dst"
    return 0
  fi

  if config_is_pristine_skel "$dst"; then
    config_atomic_replace "$src" "$dst" "$mode"
    CONFIG_UPGRADED_COUNT=$((CONFIG_UPGRADED_COUNT + 1))
    CONFIG_LAST_ACTION=upgraded
    info "replaced pristine distribution skeleton file: $dst"
    return 0
  fi

  if [[ -n "$merge_fn" ]]; then
    CONFIG_MERGE_ACTION=
    CONFIG_MERGE_REASON=
    CONFIG_MERGE_BACKUP=
    if "$merge_fn" "$src" "$dst" "$mode"; then
      case "${CONFIG_MERGE_ACTION:-unchanged}" in
        merged)
          CONFIG_MERGED_COUNT=$((CONFIG_MERGED_COUNT + 1))
          CONFIG_LAST_ACTION=merged
          info "merged required settings into: $dst${CONFIG_MERGE_BACKUP:+ (previous content kept at $CONFIG_MERGE_BACKUP)}"
          ;;
        kept)
          # Works, but is not a shipped version, so no later run updates it
          # unless the operator names it in CONFIG_ADOPT.
          if config_adopt_requested "$dst" && config_adopt_shipped "$src" "$dst" "$mode"; then
            return 0
          fi
          CONFIG_KEPT_COUNT=$((CONFIG_KEPT_COUNT + 1))
          CONFIG_LAST_ACTION=kept
          info "kept $dst: it works but is not the shipped version, so it is not updated"
          info "  adopt the shipped version with: CONFIG_ADOPT=$(printf %q "$dst") bash setup.sh"
          ;;
        *)
          CONFIG_UNCHANGED_COUNT=$((CONFIG_UNCHANGED_COUNT + 1))
          CONFIG_LAST_ACTION=unchanged
          ;;
      esac
      return 0
    fi
  fi

  # The only conflict where installing the shipped file is meaningful: a regular
  # file whose content simply is not recognised. CONFIG_ADOPT resolves it;
  # without that it stays preserved exactly as before.
  config_record_conflict "$dst" "$src" "$mode"
  [[ "$CONFIG_LAST_ACTION" == conflict ]] || return 0
  warn "  content is neither current nor a known historical setup version"
  warn "  adopt the shipped version with: CONFIG_ADOPT=$(printf %q "$dst") bash setup.sh"
}
