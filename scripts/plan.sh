#!/usr/bin/env bash
# scripts/plan.sh — `setup.sh plan`: what a host run would install, upgrade,
# remove or register, without changing the host. Decisions come from the
# stages' own helpers; package transactions come from apt's and Homebrew's
# simulations of the transactions the stages run.

plan_item() {
  PLAN_ITEMS=$((${PLAN_ITEMS:-0} + 1))
  printf '  %-8s %s\n' "$1" "$2"
}

plan_section() {
  setup_color bold; printf '\n%s\n' "$1"; setup_color reset
}

plan_version() { upstream_installed_version "$@" || true; }

# plan_upstream <label> <path> <probe...> — true when the stage installs or
# upgrades the artifact from its declared upstream project.
plan_upstream() {
  local label="$1" path="$2" state installed published
  IFS=$'\t' read -r state installed published < <(upstream_artifact_decision "$@")
  case "$state" in
    install)
      published=$(upstream_latest_version "$(upstream_project_repo "$label")" 2>/dev/null || true)
      plan_item install "$label ${published:-(current release)} → $path" ;;
    stale) plan_item upgrade "$label $installed → $published" ;;
    *) return 1 ;;
  esac
}

# On x86-64 below v3, a release that fails its version probe is built from
# the same tag (see build_x86_64_baseline).
plan_baseline_build() {
  linux_x86_64_v3_unavailable || return 0
  local note="if its release binary needs x86-64-v3, which this CPU lacks"
  if [[ "$1" != apex ]]; then
    plan_item build "$1 from source with Rust $note"
  elif apt_package_installed "$APEX_YAML_BUILD_PACKAGE"; then
    plan_item build "apex from source $note"
  else
    plan_item build "apex from source $note; installs $APEX_YAML_BUILD_PACKAGE for the build and removes it afterwards"
  fi
}

# plan_simulation_items <apt-get -s or brew --dry-run output> — one
# "verb<TAB>text" line per package change.
plan_simulation_items() {
  awk '
    /^Inst / {
      if ($3 ~ /^\[/) { old = $3; gsub(/[][]/, "", old); new = $4; sub(/^\(/, "", new)
        printf "upgrade\t%s %s → %s\n", $2, old, new }
      else { new = $3; sub(/^\(/, "", new); printf "install\t%s %s\n", $2, new }
      next }
    /^(Remv|Purg) / { printf "remove\t%s\n", $2; next }
    /^==> Would install [0-9]+ dependenc/ { mode = "install"; dep = $0; sub(/^.* for /, "", dep); sub(/:$/, "", dep); next }
    /^==> Would install / { mode = "install"; dep = ""; next }
    /^==> Would upgrade / { mode = "upgrade"; next }
    /^==> / || NF == 0 { mode = ""; next }
    mode == "install" {
      line = $1; if (NF > 1 && $2 !~ /^\(/) line = line " " $2
      if (dep != "") line = line " (dependency of " dep ")"
      printf "install\t%s\n", line; next }
    mode == "upgrade" && $3 == "->" { printf "upgrade\t%s %s → %s\n", $1, $2, $4 }' <<< "$1"
}

plan_report_simulation() {
  local verb text
  while IFS=$'\t' read -r verb text; do
    [[ -z "$verb" ]] || plan_item "$verb" "$text"
  done < <(plan_simulation_items "$1")
}

# plan_apt_simulate <verb> [arguments...] — apt's transaction for the verb.
plan_apt_simulate() {
  local verb="$1" output
  shift
  if [[ "$verb" == install && "${INSTALL_RECOMMENDS:-1}" == 0 ]]; then
    set -- --no-install-recommends "$@"
  fi
  if ! output=$(LC_ALL=C apt-get -s -o APT::Get::Show-User-Simulation-Note=false "$verb" "$@" 2>&1); then
    plan_item unknown "apt-get could not simulate $verb: $(tail -n 1 <<< "$output")"
    return 0
  fi
  plan_report_simulation "$output"
}

# plan_brew <brew arguments...> — Homebrew's dry run of the stage's command.
plan_brew() {
  local output
  if ! output=$(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 \
      HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 "$BREW_BIN" "$@" --dry-run </dev/null 2>&1); then
    plan_item unknown "brew $* could not run as a dry run: $(tail -n 1 <<< "$output")"
    return 0
  fi
  plan_report_simulation "$output"
}

plan_tmux() {
  local state reason zmx_planned="${1:-}"
  IFS=$'\t' read -r state reason < <(legacy_tmux_state "$zmx_planned")
  case "$state" in
    remove) plan_item remove "tmux (zmx replaces it)" ;;
    keep|preserve) plan_item keep "tmux: $reason" ;;
  esac
}

# --- Linux -------------------------------------------------------------------

PLAN_APT_BATCH=()

# As install_vendor_package decides: the vendor's package, never another source's.
plan_vendor_package() {
  local pkg="$1" cmd="$2" archive="$3" path="$4" state
  state=$(vendor_command_state "$pkg" "$cmd" "$(apt_archive_uri "$archive")" "$path") || return 0
  case "$state" in
    managed) PLAN_APT_BATCH+=("$pkg") ;;
    foreign) ;;
    *)
      if apt_archive_configured "$archive"; then
        PLAN_APT_BATCH+=("$pkg")
      elif apt_archive_wanted "$archive"; then
        plan_item install "$pkg from the $archive archive once it is added"
      fi ;;
  esac
}

# The archives register_third_party_apt_repos manages, in its order.
APT_VENDOR_ARCHIVES=(git-ppa libreoffice-ppa github-cli yazi kubernetes google-cloud
  azure-cli helm hashicorp claude-desktop vscode nodesource kitware)

plan_apt_archives() {
  local archive uri current latest
  for archive in "${APT_VENDOR_ARCHIVES[@]}"; do
    apt_archive_wanted "$archive" || continue
    uri=$(apt_archive_uri "$archive")
    if ! apt_archive_configured "$archive"; then
      plan_item add "apt archive $archive ($uri)"
    elif [[ "$archive" == kubernetes ]] && latest=$(kubernetes_apt_uri); then
      current=$(sed -n 's/^URIs:[[:space:]]*//p' /etc/apt/sources.list.d/kubernetes.sources 2>/dev/null | head -n 1)
      [[ -z "$current" || "${current%/}" == "${latest%/}" ]] \
        || plan_item move "apt archive kubernetes $current → $latest (the current stable minor)"
    fi
  done
}

plan_linux_packages() {
  local pkg arch node_installed candidates replacement installed target
  arch=$(dpkg --print-architecture 2>/dev/null || true)
  PLAN_APT_BATCH=(curl git gnupg ca-certificates)

  if locale_en_us_missing; then
    plan_item generate "the en_US.UTF-8 locale that SSH clients forward"
    PLAN_APT_BATCH+=(locales)
  fi
  plan_apt_archives
  if { apt_archive_wanted git-ppa && ! apt_archive_configured git-ppa; } \
      || { apt_archive_wanted libreoffice-ppa && ! apt_archive_configured libreoffice-ppa; }; then
    PLAN_APT_BATCH+=(software-properties-common)
  fi

  for pkg in "${PACKAGES_APT[@]}"; do
    apt_manifest_package_wanted "$pkg" || continue
    apt-cache show "$pkg" >/dev/null 2>&1 && PLAN_APT_BATCH+=("$pkg")
  done
  if [[ -z "${SKIP_VSCODE:-}" ]] && ! apt_application_equivalent code >/dev/null; then
    plan_vendor_package code code vscode "$(command -v code 2>/dev/null || true)"
  fi
  if [[ -z "${SKIP_GNOME_EXTENSIONS:-}" ]] && pkg_installed gnome-shell; then
    PLAN_APT_BATCH+=("${PACKAGES_APT_GNOME[@]}")
  fi
  if IFS=$'\t' read -r installed target < <(kubectl_google_replacement); then
    [[ -z "$target" ]] || plan_item replace "kubectl $installed (Google Cloud's build) → $target from pkgs.k8s.io"
  fi
  plan_vendor_package kubectl kubectl kubernetes /usr/bin/kubectl
  plan_vendor_package helm helm helm /usr/bin/helm
  plan_vendor_package terraform terraform hashicorp /usr/bin/terraform
  plan_vendor_package google-cloud-cli gcloud google-cloud /usr/bin/gcloud
  if apt_archive_configured azure-cli; then
    PLAN_APT_BATCH+=(azure-cli)
  elif apt_archive_wanted azure-cli; then
    plan_item install "azure-cli from the azure-cli archive once it is added"
  fi

  node_installed=$(dpkg-query -W -f='${Version}' nodejs 2>/dev/null || true)
  if apt_archive_configured nodesource; then
    PLAN_APT_BATCH+=(nodejs)
  else
    plan_item install "nodejs ${NODE_MAJOR}.x from NodeSource once its archive is added${node_installed:+, replacing $node_installed}"
  fi

  if [[ -z "${SKIP_LIBREOFFICE:-}" ]] && ! apt_application_equivalent libreoffice >/dev/null \
      && { apt_package_installed libreoffice || ! libreoffice_versioned_bundle_installed; }; then
    PLAN_APT_BATCH+=(libreoffice)
  fi
  if [[ -z "${SKIP_CLAUDE_DESKTOP:-}" ]]; then
    if apt_archive_configured claude-desktop; then
      PLAN_APT_BATCH+=(claude-desktop)
    elif apt_archive_wanted claude-desktop; then
      plan_item install "claude-desktop from the claude-desktop archive once it is added"
    fi
  fi
  if [[ -z "${SKIP_CODEX_APP:-}" && ( "$arch" == amd64 || "$arch" == arm64 ) ]]; then
    if apt_repo_is_configured "$CODEX_APP_REPO_URI"; then
      PLAN_APT_BATCH+=("$CODEX_APP_PACKAGE")
    elif ! apt_package_installed "$CODEX_APP_PACKAGE"; then
      plan_item install "the Codex app from OpenAI's package, which registers OpenAI's apt archive"
    fi
  fi
  if [[ -z "${SKIP_CHROME:-}" && ( "$arch" == amd64 || "$arch" == arm64 ) ]]; then
    if apt_repo_is_configured "$GOOGLE_CHROME_REPO_URI"; then
      PLAN_APT_BATCH+=("$GOOGLE_CHROME_PACKAGE")
    elif ! apt_package_installed "$GOOGLE_CHROME_PACKAGE"; then
      plan_item install "Google Chrome from Google's package, which registers Google's apt archive"
    fi
  fi
  if [[ -z "${SKIP_FLATPAK:-}${SKIP_FLATPAK_DESKTOP:-}" ]]; then
    for pkg in "${PACKAGES_APT_FLATPAK_DESKTOP[@]}"; do
      if apt_package_installed "$pkg" || apt_gui_app_wanted "$pkg" ''; then PLAN_APT_BATCH+=("$pkg"); fi
    done
  fi
  plan_docker_packages

  # Only names apt can resolve now; the rest wait for their archive above.
  candidates=$(apt-cache policy "${PLAN_APT_BATCH[@]}" 2>/dev/null | awk '
    /^[^ ]/ { name = $1; sub(/:$/, "", name) }
    /Candidate:/ && $2 != "(none)" { print name }' | sort -u)
  if [[ -n "$candidates" ]]; then
    PLAN_APT_BATCH=()
    while IFS= read -r pkg; do PLAN_APT_BATCH+=("$pkg"); done <<< "$candidates"
    plan_apt_simulate install "${PLAN_APT_BATCH[@]}"
  fi
  # The packages stage installs a missing zmx before it reaches tmux.
  replacement=''
  [[ -x "$HOME/.local/bin/zmx" ]] || replacement=1
  plan_tmux "$replacement"
}

plan_docker_packages() {
  local pkg ready=1 conflicts user
  [[ -z "${SKIP_DOCKER:-}" ]] || return 0
  user=$(id -un)
  if snap_package_installed docker; then
    plan_item keep "the Docker Snap; the docker stage stops until it is resolved"
    return 0
  fi
  for pkg in "${DOCKER_ENGINE_PACKAGES[@]}"; do
    apt_package_installed "$pkg" || ready=0
  done
  if ((ready)); then
    id -nG "$user" 2>/dev/null | grep -qw docker || plan_item add "$user to the docker group"
    return 0
  fi
  conflicts=$(docker_conflicting_installed)
  [[ -z "$conflicts" ]] || plan_item remove "packages that conflict with Docker Engine: $(paste -sd' ' - <<< "$conflicts")"
  if apt_repo_is_configured "$DOCKER_APT_URI_BASE/ubuntu"; then
    PLAN_APT_BATCH+=("${DOCKER_ENGINE_PACKAGES[@]}")
  else
    plan_item add "apt archive docker ($DOCKER_APT_URI_BASE/ubuntu)"
    plan_item install "${DOCKER_ENGINE_PACKAGES[*]} once it is added"
  fi
  id -nG "$user" 2>/dev/null | grep -qw docker || plan_item add "$user to the docker group"
}

plan_linux_upstream() {
  local label path probe entry state installed status bundle
  local tools=(zmx:version apex:--version ruff:--version himalaya:--version openai:--version ant:--version)
  for entry in "${APT_UPSTREAM_FALLBACKS[@]}"; do
    apt-cache show "${entry%%:*}" >/dev/null 2>&1 || tools+=("${entry#*:}:--version")
  done
  for entry in "${tools[@]}"; do
    label=${entry%%:*} probe=${entry#*:} path="$HOME/.local/bin/${entry%%:*}"
    if [[ "$label" == zmx && -x "$path" && -n "$("$path" list --short 2>/dev/null)" ]]; then
      IFS=$'\t' read -r state installed _ < <(upstream_artifact_decision zmx "$path" "$path" version)
      [[ "$state" != stale ]] || plan_item keep "zmx $installed: active sessions hold its upgrade"
      continue
    fi
    if plan_upstream "$label" "$path" "$path" "$probe"; then
      [[ "$label" != apex ]] || plan_baseline_build apex
    elif [[ "$label" == apex && -f "$path" && -x "$path" && ! -L "$path" ]] && linux_x86_64_v3_unavailable; then
      status=0
      upstream_version_probe "$path" >/dev/null 2>&1 || status=$?
      if upstream_compatibility_failure "$status"; then
        plan_item rebuild "apex: the installed binary needs x86-64-v3; a baseline build replaces it"
      fi
    fi
  done
  for label in yq cosign; do
    path="$HOME/.local/bin/$label" probe=--version
    [[ "$label" != cosign ]] || probe=version
    if [[ -x "$path" ]] && ! upstream_binary_identifies "$label" "$path"; then continue; fi
    plan_upstream "$label" "$path" "$path" "$probe" || true
  done
  bundle="$HOME/.local/share/gcm-core"
  if [[ ! -L "$bundle" ]]; then
    plan_upstream git-credential-manager "$bundle/git-credential-manager" \
      "$bundle/git-credential-manager" --version || true
  fi
  plan_rtk
}

plan_rtk() {
  local status=0 published
  if apt_package_installed rtk; then
    if linux_x86_64_v3_unavailable; then
      upstream_version_probe /usr/bin/rtk >/dev/null 2>&1 || status=$?
      if upstream_compatibility_failure "$status"; then
        plan_item rebuild "rtk: the installed package needs x86-64-v3; a baseline package replaces it"
        return 0
      fi
    fi
    plan_upstream rtk /usr/bin/rtk /usr/bin/rtk --version || return 0
  else
    published=$(upstream_latest_version "$(upstream_project_repo rtk)" 2>/dev/null || true)
    plan_item install "rtk ${published:-(current release)} from the publisher's .deb"
  fi
  plan_baseline_build rtk
}

plan_linux_system() {
  local user groups
  if user=$(device_group_user); then
    groups=$(device_groups_unresolved "$user")
    [[ -z "$groups" ]] || plan_item add "$user to the device groups: $(paste -sd' ' - <<< "$groups")"
  fi
  if [[ -z "${SKIP_FLATPAK:-}" ]]; then
    if ! command -v flatpak >/dev/null 2>&1; then
      plan_item add "the Flathub remote once flatpak is installed"
    elif ! flatpak remotes --system --show-disabled --columns=name 2>/dev/null | grep -qx flathub \
        && ! flatpak remotes --user --columns=name 2>/dev/null | grep -qx flathub; then
      plan_item add "the Flathub remote (system-wide)"
    fi
  fi
  if [[ "${UPDATE_SYSTEM:-}" == 1 ]]; then
    plan_apt_simulate full-upgrade
    plan_apt_simulate autoremove --purge
    ! command -v snap >/dev/null 2>&1 || plan_item update "installed snaps (snap refresh)"
    ! command -v flatpak >/dev/null 2>&1 || plan_item update "installed Flatpak apps (flatpak update)"
    [[ "${UPDATE_FIRMWARE:-}" != 1 ]] || plan_item update "firmware (fwupdmgr update)"
  fi
}

plan_linux_desktop() {
  local font="$HOME/.local/share/fonts/JetBrainsMonoNerdFontMono-Regular.ttf" published installed app
  [[ -z "${SKIP_FONT:-}" ]] || return 0
  published=$(upstream_latest_version "$NERD_FONTS_REPO" 2>/dev/null || true)
  if [[ ! -f "$font" ]]; then
    plan_item install "JetBrainsMono Nerd Font ${published} → ~/.local/share/fonts"
  else
    installed=$(linux_nerd_font_version "$font" || true)
    [[ "$(upstream_artifact_state font "$installed" "$published")" != stale ]] \
      || plan_item upgrade "JetBrainsMono Nerd Font $installed → $published"
  fi
  app="$HOME/.local/kitty.app"
  [[ ! -L "$app" ]] || return 0
  plan_kitty_bundle "$app" bin
}

plan_kitty_bundle() {
  local app="$1" bin_dir="$2" published installed
  published=$(curl -fsSL "$KITTY_LATEST_VERSION_URL" </dev/null 2>/dev/null || true)
  if [[ ! -x "$app/$bin_dir/kitty" ]]; then
    plan_item install "Kitty ${published} → $app"
    return 0
  fi
  installed=$(plan_version "$app/$bin_dir/kitty" --version)
  [[ "$(upstream_artifact_state kitty "$installed" "$published")" != stale ]] \
    || plan_item upgrade "Kitty $installed → $published"
}

# --- macOS -------------------------------------------------------------------

plan_macos_packages() {
  local tap pkg formulae=() casks=()
  for tap in "${BREW_TAPS[@]}"; do
    "$BREW_BIN" tap | grep -Fxq "$tap" || plan_item add "Homebrew tap $tap"
  done
  for pkg in "${PACKAGES_BREW[@]}"; do
    [[ "$pkg" == container-compose && -n "${SKIP_CONTAINER:-}" ]] && continue
    formulae+=("$pkg")
  done
  plan_brew install --formula "${formulae[@]}"
  if "$BREW_BIN" list --formula azure-cli >/dev/null 2>&1; then
    plan_item replace "the azure-cli formula with Microsoft's cask (keeps ~/.azure)"
  fi
  casks=(${PACKAGES_BREW_CLI_CASK[@]+"${PACKAGES_BREW_CLI_CASK[@]}"})
  if host_is_workstation && [[ -z "${SKIP_FONT:-}${SKIP_NERD_FONT:-}" ]]; then
    casks+=(font-jetbrains-mono-nerd-font)
  fi
  for pkg in ${casks[@]+"${casks[@]}"}; do
    if "$BREW_BIN" list --cask "$pkg" >/dev/null 2>&1; then
      plan_brew upgrade --cask "$pkg"
    else
      plan_brew install --cask "$pkg"
    fi
  done
  local replacement=''
  command -v zmx >/dev/null 2>&1 || replacement=1
  plan_tmux "$replacement"
}

plan_macos_apps() {
  local app destination
  host_is_workstation && [[ -z "${SKIP_FONT:-}${SKIP_MACOS_APPS:-}" ]] || return 0
  local apps=("${MACOS_DIRECT_APPS[@]}")
  [[ "${INSTALL_CHATGPT_APP:-}" != 1 ]] || apps+=(chatgpt)
  [[ "${INSTALL_CLAUDE_DESKTOP:-}" != 1 ]] || apps+=(claude)
  for app in "${apps[@]}"; do
    [[ "$app" != libreoffice || -z "${SKIP_LIBREOFFICE:-}" ]] || continue
    [[ "$app" != visual-studio-code || -z "${SKIP_VSCODE:-}" ]] || continue
    [[ "$app" != google-chrome || -z "${SKIP_CHROME:-}" ]] || continue
    destination=$(macos_app_path "$app") || continue
    [[ -d "$destination" ]] || plan_item install "$app from its vendor download → $destination"
  done
  [[ -z "${SKIP_KITTY:-}" ]] || return 0
  if "$BREW_BIN" list --cask kitty >/dev/null 2>&1; then
    plan_brew upgrade --cask --greedy-auto-updates kitty
  else
    plan_kitty_bundle /Applications/kitty.app Contents/MacOS
  fi
}

plan_macos_container() {
  local container_bin installed published
  [[ -z "${SKIP_CONTAINER:-}" ]] || return 0
  container_bin=$(apple_container_bin 2>/dev/null || true)
  if [[ -n "$container_bin" ]] && pkgutil --pkg-info com.apple.container-installer >/dev/null 2>&1; then
    installed=$(plan_version "$container_bin" --version)
    published=$(upstream_latest_version "$(upstream_project_repo container)" 2>/dev/null || true)
    if [[ "$(upstream_artifact_state container "$installed" "$published")" == stale ]]; then
      if "$container_bin" system status >/dev/null 2>&1; then
        plan_item keep "Apple Container $installed: its running system holds the upgrade to $published"
      else
        plan_item upgrade "Apple Container $installed → $published (Apple's signed package)"
      fi
    fi
  elif [[ -z "$container_bin" ]]; then
    plan_item install "Apple Container from Apple's signed package"
  fi
  rosetta_installed || plan_item install "Rosetta 2 for linux/amd64 containers"
}

# --- Both platforms -----------------------------------------------------------

plan_toolchains() {
  local tool path installed
  if [[ -x "$HOME/.cargo/bin/rustup" && -f "$HOME/.cargo/env" ]]; then
    plan_item update "Rust stable (rustup update stable)"
  else
    plan_item install "rustup with Rust stable"
  fi
  if [[ -x "$HOME/.local/bin/uv" && -x "$HOME/.local/bin/uvx" && -f "$HOME/.config/uv/uv-receipt.json" ]]; then
    plan_upstream uv "$HOME/.local/bin/uv" "$HOME/.local/bin/uv" --version || true
  else
    plan_item install "uv with Astral's standalone installer"
  fi
  plan_uv_tools
  plan_npm_tools
  if plan_upstream gddy "$HOME/.local/bin/gddy" "$HOME/.local/bin/gddy" --version; then
    plan_baseline_build gddy
  fi
  plan_upstream copilot "$HOME/.local/bin/copilot" "$HOME/.local/bin/copilot" --version || true
  for tool in claude codex agy; do
    path="$HOME/.local/bin/$tool"
    if [[ ! -x "$path" ]]; then
      plan_item install "$tool with its vendor installer"
      continue
    fi
    installed=$(plan_version "$path" --version)
    case "$tool" in
      claude) plan_item update "claude $installed on Anthropic's stable channel (claude install stable)" ;;
      codex) plan_item update "codex $installed to the latest release (OpenAI's installer)" ;;
      agy) plan_item update "agy $installed (agy update)" ;;
    esac
  done
  if [[ "$OS_KIND" == linux ]]; then
    path="$HOME/.opencode/bin/opencode"
    installed=$("$path" --version </dev/null 2>/dev/null || true)
    case "$installed" in
      'opencode v2.'*|2.*) plan_item update "opencode ${installed#opencode v} (opencode upgrade)" ;;
      *) plan_item install "OpenCode V2 with its installer" ;;
    esac
  elif [[ ! -x "$HOME/.local/share/google-cloud-sdk/bin/gcloud" ]]; then
    plan_item install "the Google Cloud CLI → ~/.local/share/google-cloud-sdk"
  fi
  plan_aws
  plan_agent_browser
}

plan_uv_tools() {
  local tool name line python latest listed='' outdated='' uv="$HOME/.local/bin/uv"
  local tools=("${UV_TOOLS_COMMON[@]}")
  if [[ "$OS_KIND" == linux ]]; then tools+=("${UV_TOOLS_LINUX[@]}"); else tools+=("${UV_TOOLS_MACOS[@]}"); fi
  if [[ -x "$uv" ]]; then
    listed=$("$uv" tool list --show-python </dev/null 2>/dev/null || true)
    outdated=$("$uv" tool list --show-python --outdated </dev/null 2>/dev/null || true)
  fi
  for tool in "${tools[@]}"; do
    [[ "$tool" != azure-cli ]] || ! apt_repo_is_configured "$AZURE_CLI_APT_URI" || continue
    name=${tool%%\[*}
    line=$(awk -v n="$name" '$1 == n' <<< "$listed")
    if [[ -z "$line" ]]; then
      plan_item install "$tool (uv tool on Python $PYTHON_MINOR)"
      continue
    fi
    python=$(sed -n 's/.*\[CPython \([0-9.]*\)\].*/\1/p' <<< "$line")
    [[ "$python" == "$PYTHON_MINOR".* ]] \
      || plan_item rebuild "$name's uv environment on Python $PYTHON_MINOR (now ${python:-unknown})"
    latest=$(awk -v n="$name" '$1 == n' <<< "$outdated" | sed -n 's/.*\[latest: \([^]]*\)\].*/\1/p')
    [[ -z "$latest" ]] || plan_item upgrade "$name $(awk '{ print $2 }' <<< "$line") → $latest"
  done
}

plan_npm_tools() {
  local prefix="$HOME/.npm/packages" tool installed published outdated='' npm_bin change
  local tools=("${NPM_TOOLS_COMMON[@]}")
  [[ "$OS_KIND" != linux ]] || tools+=("${NPM_TOOLS_LINUX[@]}")
  npm_bin="$prefix/bin/npm"
  [[ -x "$npm_bin" ]] || npm_bin=$(command -v npm 2>/dev/null || true)
  if [[ -n "$npm_bin" ]]; then
    outdated=$("$npm_bin" outdated --global --prefix "$prefix" --json </dev/null 2>/dev/null || true)
  fi
  [[ -n "$outdated" ]] || outdated='{}'
  for tool in "${tools[@]}"; do
    if [[ "$tool" == npm ]]; then
      installed=$(plan_version "$prefix/bin/npm" --version)
      published=$(curl -fsSL "$NPM_REGISTRY_URL/-/package/npm/dist-tags" </dev/null 2>/dev/null \
        | jq -r '.latest // empty' 2>/dev/null || true)
      if [[ -z "$installed" ]]; then
        plan_item install "npm ${published} → ~/.npm/packages"
      elif [[ "$(upstream_artifact_state npm "$installed" "$published")" == stale ]]; then
        plan_item upgrade "npm $installed → $published"
      fi
    elif [[ ! -x "$prefix/bin/$tool" ]]; then
      plan_item install "$tool (npm, ~/.npm/packages)"
    else
      change=$(jq -r --arg t "$tool" '.[$t] // empty | select(.current != .latest)
        | "\(.current) → \(.latest)"' <<< "$outdated" 2>/dev/null || true)
      [[ -z "$change" ]] || plan_item upgrade "$tool $change"
    fi
  done
}

plan_aws() {
  local current release aws_dir="$HOME/.local/share/aws-cli/v2/current/bin"
  [[ "$OS_KIND" != macos ]] || aws_dir="$HOME/.local/share/aws-cli"
  if [[ ! -x "$aws_dir/aws" ]]; then
    plan_item install "the AWS CLI with AWS's installer"
    return 0
  fi
  plan_item update "aws $(plan_version "$aws_dir/aws" --version) when AWS publishes a newer release (AWS's installer)"
  current="$HOME/.local/share/aws-cli/v2/current"
  for release in "$HOME/.local/share/aws-cli/v2/"[0-9]*.[0-9]*.[0-9]*; do
    [[ -d "$release" && ! -L "$release" && -d "$current" && ! "$release" -ef "$current" ]] || continue
    plan_item remove "superseded AWS CLI ${release##*/}"
  done
}

plan_agent_browser() {
  local tool status
  if [[ "$OS_KIND" == macos ]]; then tool="$BREW_PREFIX/bin/agent-browser"
  else tool="$HOME/.npm/packages/bin/agent-browser"; fi
  [[ -x "$tool" ]] || return 0
  status=$("$tool" doctor --offline --quick --json </dev/null 2>/dev/null \
    | jq -r '.checks[]? | select(.id == "chrome.installed") | .status' 2>/dev/null || true)
  [[ "$status" == pass ]] || plan_item install "Chrome for Testing for agent-browser"
}

plan_ssh_key() {
  [[ -z "${SKIP_SSH:-}" && ! -f "$HOME/.ssh/id_ed25519" ]] || return 0
  plan_item generate "an ed25519 SSH key at ~/.ssh/id_ed25519"
}

# setup_plan — every stage's pending change on this host. Package metadata is
# read as cached; the run refreshes it first, so versions can move forward.
setup_plan() {
  PLAN_ONLY=1
  PLAN_ITEMS=0
  export PLAN_ONLY
  if [[ "$OS_KIND" == macos ]]; then
    if ! macos_developer_tools_ready; then
      plan_item install "the Xcode Command Line Tools (xcode-select --install, at the Mac)"
    fi
    if ! find_brew >/dev/null 2>&1; then
      plan_item install "Homebrew; the formulae, casks and tools below follow it"
      return 0
    fi
    plan_section "packages (Homebrew metadata from $(stat -f '%Sm' -t '%Y-%m-%d %H:%M' \
      "$("$BREW_BIN" --cache)/api/formula_names.txt" 2>/dev/null || printf 'an unknown time'); the run updates it first)"
    plan_macos_packages
  else
    plan_section "packages (apt metadata from $(date -r /var/cache/apt/pkgcache.bin '+%Y-%m-%d %H:%M' 2>/dev/null \
      || printf 'an unknown time'); the run refreshes it first)"
    plan_linux_packages
    plan_section "upstream releases"
    plan_linux_upstream
    plan_section "system"
    plan_linux_system
  fi
  plan_section "toolchains and agent CLIs"
  plan_toolchains
  plan_ssh_key
  if [[ "$OS_KIND" == macos ]]; then
    plan_section "applications and containers"
    plan_macos_apps
    plan_macos_container
  else
    plan_section "desktop"
    plan_linux_desktop
  fi
  plan_section "alternate installations (retired after postflight)"
  stage_reconcile_cli_providers || true
  plan_section "summary"
  printf '  %s item(s). An update item runs the tool'"'"'s own updater, which changes nothing when it is current.\n' "$PLAN_ITEMS"
  printf '  Configuration files are converged as the README describes (CONFIG_ADOPT); they are not listed here.\n'
}
