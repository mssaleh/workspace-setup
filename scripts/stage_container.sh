#!/usr/bin/env bash
# scripts/stage_container.sh — Apple Container on macOS. setup.sh sources this
# file only after detecting Darwin; the guard below is for a direct call.
#
# Apple Container is owned by Apple's signed installer package, not Homebrew.
# container-compose remains a Homebrew formula (declared in manifest.sh).

apple_container_bin() {
  if [[ -x /usr/local/bin/container ]]; then
    printf '%s\n' /usr/local/bin/container
  else
    return 1
  fi
}

rosetta_installed() {
  [[ -d /Library/Apple/usr/libexec/oah ]]
}

# The release and its asset come from github.com's redirect and release view,
# not the rate-limited API (see upstream_latest_tag).
install_apple_container_pkg() {
  local tmp tag pkg pkg_url signature
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/apple-container.XXXXXX") || return 1
  pkg="$tmp/container-installer.pkg"

  info "resolving the latest Apple Container signed package…"
  if ! tag=$(upstream_latest_tag apple/container); then
    warn "could not query the official Apple Container release"
    rm -rf "$tmp"
    return 1
  fi
  pkg_url=$(curl --proto '=https' -fsSL "https://github.com/apple/container/releases/expanded_assets/$tag" 2>/dev/null \
    | grep -oE 'href="/apple/container/releases/download/[^"]*-installer-signed\.pkg"' | head -1 \
    | sed 's#^href="#https://github.com#; s#"$##')
  case "$pkg_url" in
    https://github.com/apple/container/releases/download/*) ;;
    *)
      warn "Apple Container release did not contain the expected signed installer asset"
      rm -rf "$tmp"
      return 1
      ;;
  esac

  if ! curl --proto '=https' -fsSL "$pkg_url" -o "$pkg"; then
    warn "could not download Apple Container from its official release"
    rm -rf "$tmp"
    return 1
  fi

  if ! signature=$(pkgutil --check-signature "$pkg" 2>&1); then
    warn "Apple Container package signature validation failed"
    rm -rf "$tmp"
    return 1
  fi
  if ! grep -Fq 'Developer ID Installer: Apple Inc.' <<< "$signature"; then
    warn "Apple Container package was not signed by the expected Apple installer identity"
    rm -rf "$tmp"
    return 1
  fi
  ok "Apple Container package signature verified"

  if ! sudo /usr/sbin/installer -pkg "$pkg" -target /; then
    warn "Apple Container package installation failed"
    rm -rf "$tmp"
    return 1
  fi
  rm -rf "$tmp"
  if [[ ! -x /usr/local/bin/container ]] \
      || ! pkgutil --pkg-info com.apple.container-installer >/dev/null 2>&1; then
    warn "Apple Container package completed without the expected binary and package receipt"
    return 1
  fi
}

stage_container() {
  [[ "${OS_KIND:-}" == macos ]] || return 0

  local container_bin installed published state conflicting_container
  container_bin=$(apple_container_bin 2>/dev/null || true)
  conflicting_container=$(command -v container 2>/dev/null || true)
  if [[ -n "$conflicting_container" && ! "$conflicting_container" -ef "$container_bin" ]]; then
    warn "preserving a different Container provider at $conflicting_container; migrate it before continuing"
    return 1
  fi
  if [[ -n "$container_bin" ]] \
      && pkgutil --pkg-info com.apple.container-installer >/dev/null 2>&1; then
    installed=$(upstream_installed_version "$container_bin" --version)
    published=$(upstream_latest_version "$(upstream_project_repo container)" 2>/dev/null || true)
    state=$(upstream_artifact_state container "$installed" "$published")
    upstream_report_state container "$state" "$installed" "$published"
    if [[ "$state" == stale ]]; then
      if "$container_bin" system status >/dev/null 2>&1; then
        warn "Container update is deferred until its running system is stopped"
      else
        install_apple_container_pkg || return 1
        container_bin=$(apple_container_bin) || return 1
      fi
    fi
  elif [[ -n "$container_bin" ]]; then
    warn "preserving a container executable without Apple's installer receipt: $container_bin"
    return 1
  else
    install_apple_container_pkg || return 1
    container_bin=$(apple_container_bin) || return 1
  fi

  if ! rosetta_installed; then
    info "installing Rosetta 2 for linux/amd64 containers…"
    sudo /usr/sbin/softwareupdate --install-rosetta --agree-to-license
  else
    ok "Rosetta 2 already installed"
  fi

  # The config is read when the API server starts. Never stop an already
  # running system, and do not make a laptop service resident merely because
  # setup installed it. Starting is a separate, explicit lifecycle choice.
  if "$container_bin" system status >/dev/null 2>&1; then
    ok "Apple Container system already running"
    if [[ "${CONTAINER_CONFIG_CHANGED:-0}" == 1 ]]; then
      warn "container config changed while the system was running; it will apply after the next 'container system stop/start'"
    fi
    return 0
  fi

  if [[ "${CONTAINER_START:-}" != 1 ]]; then
    ok "Apple Container is installed and stopped (on-demand mode)"
    info "start it when needed with: container system start --enable-kernel-install"
    return 0
  fi

  info "starting Apple Container system by explicit request…"
  "$container_bin" system start --enable-kernel-install

  local ready=0 _attempt
  for _attempt in {1..30}; do
    if "$container_bin" system status >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 1
  done
  if ((ready)); then
    ok "Apple Container system responds"
  else
    warn "Apple Container system did not become ready"
    return 1
  fi
}
