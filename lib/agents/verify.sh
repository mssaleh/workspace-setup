#!/usr/bin/env bash
# lib/agents/verify.sh — read back what each agent reads, never a receipt this repo
# wrote: a receipt proves the script ran, not that the host converged.
#
# Every list goes through `unplanned` first, so a dry run reports what it would
# leave unfixed rather than repeating the plan back as failures.
# shellcheck shell=bash

verify_dry_run_notice() {
  [[ -n "${DRY_RUN:-}" ]] || return 0
  info "dry run: what follows is what this run would leave unfixed, not the host as it stands"
}

verify_store() {
  local row source name missing unwanted broken invalid unmanaged outside declared locked drift stray="" absent_sources=""
  declared=$(skills_declared_names) || { problem "store: cannot read skill declarations"; return 1; }
  locked=$(lock_skill_names) || { problem "store: cannot read skill lock at $AGENTS_LOCK"; return 1; }
  missing=$(comm -23 <(printf '%s\n' "$declared") <(store_skill_names))
  unwanted=$(comm -13 <(printf '%s\n' "$declared") <(printf '%s\n' "$locked"))
  invalid=$(comm -12 <(store_invalid_names) <(printf '%s\n' "$declared"))
  unmanaged=$(skills_unmanaged | cut -f2 | sort -u | comm -12 - <(printf '%s\n' "$declared"))

  while IFS= read -r row; do
    [[ "$(manifest_field "$row" 3)" == whole ]] || continue
    source=$(manifest_field "$row" 1)
    if ! whole_source_fetched "$source" && ! planned "skills-source:$source"; then
      problem "store: whole source $source has not been fetched"
      absent_sources="$absent_sources $source"
    fi
  done < <(manifest_rows_of skills)

  drift=""
  while IFS= read -r row; do
    [[ "$(manifest_field "$row" 3)" == select ]] || continue
    source=$(manifest_field "$row" 1)
    while IFS= read -r name; do
      [[ -n "$name" ]] || continue
      drift="$drift$name (declared from $source, recorded from $(lock_skill_source "$name"))
"
    done < <(unplanned "$(skills_source_drift "$source" "$(manifest_field "$row" 2)")" 'skill:')
  done < <(manifest_rows_of skills)

  problem_list "store: declared skills missing" "$(unplanned "$missing" 'skill:')"
  [[ -z "$drift" ]] || problem "store: declared skills the lock records from another source: $(oneline "$drift")"
  problem_list "store: declared skills the skills lock does not record" "$(unplanned "$unmanaged" 'adopt:')"
  if [[ -n "${PRUNE_SKILLS:-}" ]]; then
    problem_list "store: undeclared skills present" \
      "$(unplanned "$(comm -12 <(printf '%s\n' "$unwanted") <(store_all_names))" 'unskill:')"
    problem_list "lock: undeclared entries with no payload" \
      "$(unplanned "$(comm -23 <(printf '%s\n' "$unwanted") <(store_all_names))" 'unskill:')"
  elif [[ -n "$unwanted" ]]; then
    info "additional fetched skills, left alone: $(oneline "$unwanted")"
    unwanted=""
  fi
  problem_list "store: directories with no SKILL.md, which no agent loads" \
    "$(unplanned "$(unplanned "$invalid" 'skill:')" 'unskill:')"

  # Serves whatever that path holds under the declared name. Reported, not
  # replaced: pointing a skill at a working copy is a real thing to do.
  outside=""
  while IFS= read -r name; do
    [[ -n "$name" && -L "$AGENTS_STORE/$name" ]] || continue
    outside="$outside$name -> $(readlink "$AGENTS_STORE/$name")
"
  done <<< "$declared"
  [[ -z "$outside" ]] || info "store: linked skills: $(oneline "$outside")"

  # Reported, not removed: the store is shared with `skills`.
  for name in "$AGENTS_STORE"/*; do
    [[ -e "$name" ]] || continue
    [[ -d "$name" ]] && continue
    stray="$stray${name##*/}
"
  done
  [[ -z "$stray" ]] || info "store: other files, left alone: $(oneline "$stray")"

  broken="$missing$unwanted$invalid$unmanaged$absent_sources$drift"
  [[ -z "$broken" ]] \
    && ok "store has the declared skills"
  return 0
}

# -ef against its own payload: a link to a different skill still resolves and
# still has a SKILL.md, so a presence check passes while the agent loads the
# wrong thing under that name.
verify_mirrors() {
  local agent dir name link count total absent noskill elsewhere dangling want unfixed locked
  locked=$(lock_skill_names) || { problem "skills: cannot read lock for mirror verification"; return 1; }
  want=$(mirror_set "$locked")
  total=$(printf '%s\n' "$want" | grep -c .)

  for agent in $SKILL_MIRROR_AGENTS; do
    dir=$(agent_skills_dir "$agent") || { problem "no skills directory known for $agent"; continue; }
    skill_mirror_needed "$agent" "$dir" || { info "$agent not installed here, skipping"; continue; }
    if [[ ! -d "$dir" ]]; then
      planned "mirror-dir:$agent" || problem "$agent: no skills directory at $dir"
      continue
    fi

    count=0; absent=""; noskill=""; elsewhere=""; dangling=""
    while IFS= read -r name; do
      [[ -n "$name" ]] || continue
      link="$dir/$name"
      if [[ ! -e "$link" ]]; then
        absent="$absent$name
"
      elif [[ ! -f "$link/SKILL.md" ]]; then
        noskill="$noskill$name
"
      elif [[ ! "$link" -ef "$AGENTS_STORE/$name" ]]; then
        planned "mirror:$agent:$name" && continue
        elsewhere="$elsewhere$name -> $(readlink "$link" 2>/dev/null || printf 'a local copy')
"
      else
        count=$((count + 1))
      fi
    done <<< "$want"

    unfixed="$(unplanned "$absent" "mirror:$agent:")$(unplanned "$noskill" "mirror:$agent:")"
    problem_list "$agent: skills missing or dangling" "$(unplanned "$absent" "mirror:$agent:")"
    problem_list "$agent: skills with no SKILL.md"    "$(unplanned "$noskill" "mirror:$agent:")"
    problem_list "$agent: skills resolving to something other than the store" \
      "$(unplanned "$elsewhere" "mirror:$agent:")"
    unfixed="$unfixed$(unplanned "$elsewhere" "mirror:$agent:")"

    # Only links the mirror pass does not own; the rest are in `absent` already.
    while IFS= read -r link; do
      [[ -n "$link" && ! -e "$link" ]] || continue
      skill_mirror_owned "$link" || continue
      name=$(basename "$link")
      grep -qxF "$name" <<< "$want" && continue
      dangling="$dangling$name
"
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -type l 2>/dev/null)
    problem_list "$agent: dangling links" "$(unplanned "$dangling" "unmirror:$agent:")"

    # The tally describes the host now, which on a covered dry run reads as a
    # failure for work not yet attempted.
    if ((count == total)); then
      ok "$agent: every skill resolves to a SKILL.md"
    elif [[ -n "$unfixed" || -z "${DRY_RUN:-}" ]]; then
      warn "$agent: only $count of $total skills resolve to a SKILL.md"
    fi
  done

  while IFS= read -r agent; do
    dir=$(agent_skills_dir "$agent") || continue
    problem_list "$agent: links to removed skills in $dir" \
      "$(unplanned "$(store_links_to_remove "$dir")" "unlink:$agent:")"
  done < <(store_link_agents)

  # OpenCode and Antigravity read the store themselves; the check is that it is
  # on the path they glob.
  if [[ "$AGENTS_STORE" == "$HOME/.agents/skills" || "$AGENTS_STORE" -ef "$HOME/.agents/skills" ]] \
    || planned 'skills-path:store'; then
    ok "opencode: reads $AGENTS_STORE directly, no mirror required"
    verify_antigravity_store
  else
    problem "opencode: globs ~/.agents/skills, but the store is $AGENTS_STORE"
    if agent_available antigravity; then problem "antigravity: reads ~/.agents/skills, but the store is $AGENTS_STORE"; fi
  fi
  return 0
}

# agy 1.5.16 added discovery of ~/.agents/skills (its changelog); earlier
# releases read only ~/.gemini/config/skills.
verify_antigravity_store() {
  local version
  agent_available antigravity || return 0
  version=$(agy --version < /dev/null 2>/dev/null \
    | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^v?[0-9]+[.][0-9]+/) { sub(/^v/, "", $i); print $i; exit } }')
  if version_at_least "$version" 1.5.16; then
    ok "antigravity: reads $AGENTS_STORE directly, no mirror required"
  else
    problem "antigravity: agy ${version:-of unknown version} predates ~/.agents/skills discovery (1.5.16); update it with: agy update"
  fi
}

# Dotted numeric versions; an empty version is never new enough.
version_at_least() {
  awk -v have="$1" -v want="$2" 'BEGIN {
    if (have == "") exit 1
    n = split(have, h, "."); m = split(want, w, ".")
    for (i = 1; i <= (n > m ? n : m); i++) {
      if (h[i] + 0 > w[i] + 0) exit 0
      if (h[i] + 0 < w[i] + 0) exit 1
    }
    exit 0
  }'
}

# Presence of the name proves nothing: a server that kept its name while its URL
# was overwritten is the defect being checked for.
verify_mcp() {
  local row name transport target agents state unfixed missing wrong detail
  agent_mcp_table > /dev/null \
    || { problem "mcp: cannot read effective agent configuration"; return 1; }
  while IFS= read -r row; do
    name=$(manifest_field "$row" 1)
    transport=$(manifest_field "$row" 2)
    target=$(manifest_field "$row" 3)
    agents=$(mcp_row_agents "$transport" "$(manifest_field "$row" 4)")
    [[ -n "$agents" ]] || continue

    state=$(mcp_row_state "$name" "$transport" "$target" "$agents")
    missing=${state%%|*}; state=${state#*|}
    wrong=${state%%|*}; detail=${state#*|}

    # Before filtering: a row the run would fix is neither a problem nor a success.
    unfixed="$missing$wrong"
    missing=$(mcp_unplanned "$name" "$missing")
    wrong=$(mcp_unplanned "$name" "$wrong")

    [[ -n "$missing" ]] && problem "mcp: '$name' absent from $missing"
    [[ -n "$wrong" ]]   && problem "mcp: '$name' in $wrong points elsewhere ($detail)"
    [[ -z "$unfixed" ]] && ok "mcp: '$name' resolves to $target for installed targets in $agents"
  done < <(manifest_rows_of mcp)
  return 0
}

mcp_unplanned() {
  local name="$1" agent out=""
  [[ -n "$2" ]] || return 0
  while IFS= read -r agent; do
    [[ -n "$agent" ]] || continue
    planned "mcp:$agent:$name" && continue
    out="${out:+$out,}$agent"
  done < <(printf '%s\n' "$2" | tr ',' '\n')
  printf '%s' "$out"
}

verify_plugins() {
  local row marketplace plugin installed disabled
  installed=$(claude_installed_plugins user) || { problem "cannot read Claude user plugins"; return 1; }
  disabled=$(claude_disabled_plugins user) || { problem "cannot read Claude user plugins"; return 1; }
  while IFS= read -r row; do
    marketplace=$(manifest_field "$row" 2)
    plugin=$(manifest_field "$row" 4)
    if grep -qxF "$plugin@$marketplace" <<< "$disabled"; then
      # Disabling is a user decision; it is reported, not reverted.
      warn "plugin: $plugin@$marketplace installed but disabled (left as chosen)"
    elif grep -qxF "$plugin@$marketplace" <<< "$installed"; then
      ok "plugin: $plugin@$marketplace installed"
    elif ! planned "plugin:$plugin@$marketplace"; then
      problem "plugin: $plugin@$marketplace declared but not installed"
    fi
  done < <(manifest_rows_of plugins)
  return 0
}
