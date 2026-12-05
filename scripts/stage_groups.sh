#!/usr/bin/env bash
# scripts/stage_groups.sh — supplementary group membership for device access.
# Only the groups the host actually defines are joined: a group that does not
# exist means the subsystem is not installed, and creating it would hand out a
# GID the eventual package expects to own.

# The defined device groups the user database does not list <user> in, one per
# line. The database, not the session: id reports the groups granted at login.
device_groups_unresolved() {
  local group
  for group in "${WORKSTATION_GROUPS[@]}"; do
    getent group "$group" >/dev/null 2>&1 || continue
    getent group "$group" | awk -F: -v u="$1" '
      { n = split($4, m, ","); for (i = 1; i <= n; i++) if (m[i] == u) found = 1 }
      END { exit found ? 0 : 1 }' || printf '%s\n' "$group"
  done
}

device_group_user() {
  local user
  user=$(id -un) || return 1
  [[ "$user" == root ]] && user="${SUDO_USER:-$user}"
  [[ -n "$user" && "$user" != root ]] || return 1
  printf '%s\n' "$user"
}

stage_groups() {
  [[ "$OS_KIND" == linux ]] || { ok "group membership is a Linux concern"; return 0; }

  local target
  target=$(device_group_user) || {
    warn "no unprivileged user to add to device groups"
    return 0
  }

  local group joined=() missing=() already=()
  for group in "${WORKSTATION_GROUPS[@]}"; do
    if ! getent group "$group" >/dev/null 2>&1; then
      missing+=("$group")
    elif id -nG "$target" 2>/dev/null | tr ' ' '\n' | grep -x "$group" >/dev/null; then
      already+=("$group")
    elif sudo usermod -aG "$group" "$target"; then
      joined+=("$group")
    else
      warn "could not add $target to $group"
    fi
  done

  ((${#already[@]})) && ok "$target already in: ${already[*]}"
  ((${#missing[@]})) && ok "not defined on this host, skipped: ${missing[*]}"

  if ((${#joined[@]})); then
    info "added $target to: ${joined[*]}"
    # getent reads the database; id reads the credentials the session was
    # given at login. Report the database, and say plainly that the running
    # session will not see the change.
    warn "re-login for the new group membership to take effect (${joined[*]})"
  fi

  local unresolved
  unresolved=$(device_groups_unresolved "$target")
  if [[ -n "$unresolved" ]]; then
    warn "not a member of: $(printf '%s\n' "$unresolved" | paste -sd' ' -)"
    return 1
  else
    ok "device group membership complete"
  fi
}
