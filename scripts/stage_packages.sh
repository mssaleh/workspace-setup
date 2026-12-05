#!/usr/bin/env bash
# scripts/stage_packages.sh — install the cross-platform CLI toolbox.
# Installs the declared provider inventory and refreshes Linux apt candidates.
#
# Strategy:
#   - Homebrew (macOS): one batch install of PACKAGES_BREW after adding the
#     explicitly declared third-party taps in the provider manifest.
#   - apt (Linux): PACKAGES_APT covers the toolbox available from the selected
#     Ubuntu's default repositories. Tools that aren't there
#     are installed through their explicitly declared upstream providers into
#     user-standard locations.
#     kubectl, helm and terraform have OFFICIAL apt repos (pkgs.k8s.io,
#     packages.buildkite.com, apt.releases.hashicorp.com)
#     and are installed via those, not GitHub binaries — see stage_docker.sh's
#     pattern. They're handled in this stage for grouping, not in stage_docker.

# Package/provider lists are declared once in lib/manifest.sh. Keeping the
# ownership decision out of the stage makes omissions and accidental provider
# changes visible in one source-only manifest.

ensure_local_command_alias() {
  local alias_name="$1" provider_name="$2" provider_path dst
  command -v "$alias_name" >/dev/null 2>&1 && return 0
  provider_path=$(command -v "$provider_name" 2>/dev/null || true)
  [[ -n "$provider_path" ]] || return 0
  dst="$HOME/.local/bin/$alias_name"

  if [[ -e "$dst" || -L "$dst" ]]; then
    warn "preserving existing command path that cannot provide '$alias_name': $dst"
    return 0
  fi

  ln -s "$provider_path" "$dst"
  info "linked $alias_name → $provider_name"
}

preferred_cli_paths() {
  local name path pkg keg entry npm_packages=("${NPM_TOOLS_COMMON[@]}")
  [[ "$OS_KIND" != linux ]] || npm_packages+=("${NPM_TOOLS_LINUX[@]}")
  # A registry-installed npm and npx take precedence over Node's bundled copies.
  for pkg in "${npm_packages[@]}"; do
    path="$HOME/.npm/packages/lib/node_modules/$pkg/package.json"
    [[ -f "$path" ]] || continue
    jq -r --arg package "${pkg##*/}" \
      '.bin | if type == "object" then keys[] elif type == "string" then $package else empty end' "$path" |
      while IFS= read -r name; do
        printf '%s\t%s/.npm/packages/bin/%s\n' "$name" "$HOME" "$name"
      done || return 1
  done
  if [[ "$OS_KIND" == linux ]]; then
    # Ubuntu uses these names for the same upstream commands.
    for entry in "${APT_COMMAND_ALIASES[@]}"; do
      printf '%s\t/usr/bin/%s\n' "${entry%%:*}" "${entry#*:}"
    done
    for pkg in "${PACKAGES_APT[@]}" "${APT_CLI_PACKAGES[@]}"; do
      case "$pkg" in
        code) [[ -z "${SKIP_VSCODE:-}" ]] || continue ;;
        docker-ce-cli) [[ -z "${SKIP_DOCKER:-}" ]] || continue ;;
      esac
      apt_package_installed "$pkg" || continue
      dpkg-query -L "$pkg" | awk '/^\/(usr\/)?s?bin\/[^/]+$/ {
        name = $0; sub(/^.*\//, "", name); printf "%s\t%s\n", name, $0
      }' || return 1
    done
    for entry in "${APT_UPSTREAM_FALLBACKS[@]}"; do
      if ! apt-cache show "${entry%%:*}" >/dev/null 2>&1; then
        name=${entry#*:}
        printf '%s\t%s/.local/bin/%s\n' "$name" "$HOME" "$name"
      fi
    done
    if ! apt_repo_is_configured "$AZURE_CLI_APT_URI"; then
      printf 'az\t%s/.local/bin/az\n' "$HOME"
    fi
  else
    # Version-independent Homebrew opt links follow upgrades.
    for pkg in "${PACKAGES_BREW[@]}"; do
      keg="$BREW_PREFIX/opt/${pkg##*/}"
      for path in "$keg/bin/"* "$keg/sbin/"*; do
        [[ -f "$path" && -x "$path" ]] || continue
        printf '%s\t%s\n' "${path##*/}" "$path"
      done
    done
    # Bun's tap installs bun. Its standalone installer provides bunx as a symlink to it.
    printf 'bunx\t%s/opt/bun/bin/bun\n' "$BREW_PREFIX"
    for name in "${BREW_CLI_COMMANDS[@]}"; do
      printf '%s\t%s/bin/%s\n' "$name" "$BREW_PREFIX" "$name"
    done
    for name in python python3; do
      printf '%s\t%s/opt/python@%s/libexec/bin/%s\n' "$name" "$BREW_PREFIX" "$PYTHON_MINOR" "$name"
    done
    for name in "${GOOGLE_CLOUD_MACOS_COMMANDS[@]}"; do
      printf '%s\t%s/.local/share/google-cloud-sdk/bin/%s\n' "${name%.sh}" "$HOME" "$name"
    done
    if [[ "${HOST_PROFILE:-workstation}" == workstation \
      && -z "${SKIP_FONT:-}${SKIP_MACOS_APPS:-}${SKIP_VSCODE:-}" ]]; then
      path="${VSCODE_APP_BIN:-$(macos_app_path visual-studio-code)/Contents/Resources/app/bin}"
      for name in code code-tunnel; do
        printf '%s\t%s/%s\n' "$name" "$path" "$name"
      done
    fi
    printf 'container\t/usr/local/bin/container\n'
  fi

  local local_commands=("${LOCAL_CLI_COMMON[@]}")
  if [[ "$OS_KIND" == linux ]]; then
    local_commands+=("${LOCAL_CLI_LINUX[@]}")
  else
    local_commands+=("${LOCAL_CLI_MACOS[@]}")
  fi
  for name in "${local_commands[@]}"; do
    printf '%s\t%s/.local/bin/%s\n' "$name" "$HOME" "$name"
  done
  for name in rustup rustc cargo rustdoc rustfmt cargo-fmt cargo-clippy clippy-driver; do
    printf '%s\t%s/.cargo/bin/%s\n' "$name" "$HOME" "$name"
  done
}

stage_command_providers() {
  local directory="$HOME/.local/share/workspace-setup/bin" name target link resolved paths current tmp
  if [[ -L "$directory" ]]; then
    warn "preserving unexpected command directory link: $directory"
    return 1
  fi
  paths=$(preferred_cli_paths) || return 1
  mkdir -p "$directory" || return 1

  while IFS=$'\t' read -r name target; do
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ && -f "$target" && -x "$target" ]] || continue
    case "$(type -t "$name" || true)" in builtin|keyword) continue ;; esac
    link="$directory/$name"
    current=$(cli_provider_target "$link") || return 1
    if [[ -e "$link" && ! -L "$link" && "$current" == "$link" ]]; then
      warn "preserving $link, which blocks selection of $target"
      return 1
    fi
    resolved=$(command -v "$name" 2>/dev/null || true)
    if head -c 2 "$target" | grep -qF '#!'; then
      # Some scripts locate resources relative to their invocation path.
      [[ "$current" != "$target" || ! -x "$link" ]] || continue
      tmp=$(mktemp "$directory/.provider.XXXXXX") || return 1
      if ! cli_provider_launcher "$target" > "$tmp" || ! chmod 0755 "$tmp" || ! mv -f "$tmp" "$link"; then
        rm -f "$tmp"
        return 1
      fi
    else
      [[ ! -L "$link" || "$(readlink "$link")" != "$target" ]] || continue
      ln -sfn "$target" "$link" || return 1
    fi
    if [[ -n "$resolved" && "$resolved" != "$link" && ! "$resolved" -ef "$target" ]]; then
      info "$name: selecting $target ahead of $resolved"
    fi
  done < <(while IFS=$'\t' read -r name target; do
    [[ -f "$target" && -x "$target" ]] && printf '%s\t%s\n' "$name" "$target"
  done <<< "$paths" | awk -F '\t' '!seen[$1]++')

  for link in "$directory/"*; do
    if [[ -L "$link" ]]; then
      target=$(readlink "$link") || return 1
    else
      target=$(cli_provider_target "$link") || return 1
      [[ "$target" != "$link" ]] || continue
    fi
    name=${link##*/}
    if ! awk -F '\t' -v name="$name" -v target="$target" \
        '$1 == name && $2 == target { found = 1 } END { exit !found }' <<< "$paths" \
        || [[ ! -x "$target" ]]; then
      rm -f "$link" || return 1
    fi
  done
  setup_path_prepend "$directory"
}

# reconcile_retire <what> <command...> — remove an alternate, or with
# PLAN_ONLY set, report the removal instead.
reconcile_retire() {
  if [[ -n "${PLAN_ONLY:-}" ]]; then
    plan_item remove "$1"
    return 0
  fi
  info "removing $1"
  shift
  "$@"
}

reconcile_gone() { [[ -n "${PLAN_ONLY:-}" || ! -e "$1" ]]; }

# An npm global launcher resolves into its prefix's lib/node_modules tree.
retire_npm_cli() {
  local directory="$1" package_dir="$2" candidate="$3" name="$4" prefix package entry names chosen
  prefix=${package_dir%%/lib/node_modules/*}
  package=${package_dir#"$prefix/lib/node_modules/"}
  [[ "$package" =~ ^(@[a-zA-Z0-9._-]+/)?[a-zA-Z0-9][a-zA-Z0-9._-]*$ \
    && -O "$package_dir" && -w "${package_dir%/*}" && -x "$directory/npm" \
    && "$candidate" -ef "$prefix/bin/$name" ]] || return 2
  names=$(jq -er --arg package "$package" '
    select(.name == $package) | .bin |
    if type == "object" then keys[] elif type == "string" then ($package | split("/") | last) else empty end
  ' "$package_dir/package.json") || return 2
  grep -Fxq "${package##*/}" <<< "$names" && grep -Fxq "$name" <<< "$names" || return 2
  while IFS= read -r entry; do
    [[ "$entry" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ && -x "$directory/$entry" ]] || return 2
    # A package can supply several commands. Each needs a separate replacement.
    chosen=$(cli_provider_target "$directory/$entry") || return 1
    [[ ! "$chosen" -ef "$prefix/bin/$entry" ]] || return 2
  done <<< "$names"
  reconcile_retire "alternate npm package $package from $prefix" \
    "$directory/npm" uninstall --global --prefix "$prefix" --ignore-scripts "$package" </dev/null || return 1
}

retire_uv_cli() {
  local directory="$1" root="$2" package="$3" command_name="$4" names entry chosen selected files=''
  [[ -x "$directory/uv" && -f "$root/$package/uv-receipt.toml" && -O "$root/$package" ]] || return 2
  names=$(UV_TOOL_DIR="$root" "$directory/uv" tool list --show-paths --color never </dev/null \
    | awk -v package="$package" '$1 == "-" { if (matched) print $2; next } { matched = ($1 == package) }') || return 1
  [[ -n "$names" ]] || return 2
  selected=$(cli_provider_target "$directory/$command_name") || return 1
  selected=$(realpath "$selected") || return 1
  if [[ "$OS_KIND" == linux && "$selected" == /usr/bin/* ]]; then
    files=$(dpkg-query -L "$package" 2>/dev/null || true)
    grep -Fxq "$selected" <<< "$files" || files=''
  fi
  while IFS= read -r entry; do
    [[ "$entry" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || return 2
    if [[ -x "$directory/$entry" ]]; then
      chosen=$(cli_provider_target "$directory/$entry") || return 1
      [[ ! "$chosen" -ef "$root/$package/bin/$entry" ]] || return 2
    elif [[ ! -f "${selected%/*}/$entry" ]]; then
      # The selected package may ship completion and platform scripts outside PATH.
      awk -F / -v entry="$entry" '$NF == entry { found = 1 } END { exit !found }' <<< "$files" || return 2
    fi
  done <<< "$names"
  reconcile_retire "alternate uv tool $package" \
    env UV_TOOL_DIR="$root" "$directory/uv" tool uninstall "$package" </dev/null || return 1
}

# Retire independently installed commands after the chosen providers pass postflight.
stage_reconcile_cli_providers() {
  [[ "${PRESERVE_CLI_DUPLICATES:-0}" != 1 ]] || return 0
  local directory="$HOME/.local/share/workspace-setup/bin" link name chosen candidates candidate actual parent home kind result
  local bun_bin="${BUN_INSTALL:-$HOME/.bun}/bin"
  local cargo_root="${CARGO_INSTALL_ROOT:-${CARGO_HOME:-$HOME/.cargo}}" pkg scope
  local uv_root="${UV_TOOL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/uv/tools}"
  # OpenCode's own installer puts it here; on macOS, Homebrew provides OpenCode
  # and this copy is an alternate. On Linux it is the provider.
  local opencode_bin=''
  [[ "${OS_KIND:-}" != macos ]] || opencode_bin="$HOME/.opencode/bin"
  local status=0
  home=$(realpath "$HOME") || return 1
  [[ ! -d "$uv_root" ]] || uv_root=$(realpath "$uv_root") || return 1
  for link in "$directory/"*; do
    [[ -f "$link" && -x "$link" ]] || continue
    name=${link##*/}
    chosen=$(cli_provider_target "$link") || return 1
    # Bash 3.2 keeps process-substitution descriptors open until this function returns.
    candidates=$({
      type -ap "$name" || true
      printf '%s\n' "$HOME/.local/bin/$name" "$HOME/bin/$name" "$bun_bin/$name" "$cargo_root/bin/$name"
      [[ -z "$opencode_bin" || "$name" != opencode ]] || printf '%s\n' "$opencode_bin/$name"
    } | LC_ALL=C sort -u) || return 1
    while IFS= read -r candidate; do
      [[ "$candidate" == /* && ! "$candidate" -ef "$link" && ! "$candidate" -ef "$chosen" ]] || continue
      parent=${candidate%/*}
      if [[ ! -e "$candidate" ]]; then
        # A link beside its retired standalone executable can become dangling.
        if [[ -L "$candidate" && -O "$parent" \
          && ( "$parent" == "$HOME/.local/bin" || "$parent" == "$HOME/bin" || "$parent" == "$bun_bin" ) \
          && "$(realpath "$parent")" == "$home/${parent#"$HOME/"}" ]]; then
          actual=$(readlink "$candidate") || return 1
          actual=${actual#"$parent/"}
          if [[ "$actual" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ && -x "$directory/$actual" ]]; then
            reconcile_retire "dangling link $candidate" rm -- "$candidate" || status=1
          fi
        fi
        continue
      fi
      [[ -f "$candidate" && -x "$candidate" ]] || continue
      if [[ ( "$name" == npm || "$name" == npx ) && "${OS_KIND:-}" == macos && "$parent" == "$HOME/.local/bin" \
          && "$chosen" == "$HOME/.npm/packages/bin/$name" && -L "$candidate" \
          && "$(readlink "$candidate")" == "$BREW_PREFIX/opt/node@$NODE_MAJOR/bin/$name" ]]; then
        if [[ -n "${PLAN_ONLY:-}" ]]; then plan_item relink "$candidate → $chosen"
        else ln -sfn "$chosen" "$candidate" || status=1; fi
        continue
      fi
      # The OS, application bundles and project environments can ship their own tools.
      case "$parent" in
        /bin|/sbin|/usr/bin|/usr/sbin|*/.app/*|*/node_modules/.bin|*/.venv/bin) continue ;;
      esac
      actual=$(realpath "$candidate") || return 1
      # The two RTK projects use the same executable and Cargo package names.
      if [[ "$name" == rtk ]] && ! LC_ALL=C grep -aFq 'github.com/rtk-ai/rtk' "$actual"; then
        warn "rtk: could not identify $candidate as Rust Token Killer"
        continue
      fi
      case "$actual" in
        "$home/"*/lib/node_modules/*)
          pkg=${actual#*/lib/node_modules/}
          if [[ "$pkg" == @*/* ]]; then
            scope=${pkg%%/*}; pkg=${pkg#*/}
            pkg="$scope/${pkg%%/*}"
          else
            pkg=${pkg%%/*}
          fi
          result=0
          retire_npm_cli "$directory" "${actual%%/lib/node_modules/*}/lib/node_modules/$pkg" "$candidate" "$name" || result=$?
          case "$result" in
            0) reconcile_gone "$candidate" || status=1; continue ;;
            1) status=1; continue ;;
          esac
          ;;
        "$uv_root"/*/bin/"$name")
          pkg=${actual#"$uv_root/"}; pkg=${pkg%%/*}
          if [[ ( "$pkg" == "$name" || "$pkg:$name" == azure-cli:az ) \
            && "$actual" == "$uv_root/$pkg/bin/$name" ]]; then
            result=0
            retire_uv_cli "$directory" "$uv_root" "$pkg" "$name" || result=$?
            case "$result" in
              0) reconcile_gone "$candidate" || status=1; continue ;;
              1) status=1; continue ;;
            esac
          fi
          ;;
      esac
      if [[ "$parent" == "$cargo_root/bin" && -f "$cargo_root/.crates2.json" && -x "$directory/cargo" ]]; then
        pkg=$(jq -r --arg name "$name" '.installs | to_entries[] |
          select(.value.bins | index($name)) | .key | split(" ")[0]' "$cargo_root/.crates2.json") || return 1
        if [[ "$pkg" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
          reconcile_retire "alternate Cargo executable $name from $pkg" \
            "$directory/cargo" uninstall --root "$cargo_root" --bin "$name" "$pkg" </dev/null || status=1
          reconcile_gone "$candidate" || status=1
          continue
        fi
      fi
      if [[ "$parent" == "$HOME/.local/bin" || "$parent" == "$HOME/bin" || "$parent" == "$bun_bin" \
          || ( -n "$opencode_bin" && "$parent" == "$opencode_bin" ) ]]; then
        if [[ ! -L "$candidate" && -O "$candidate" && "$actual" == "$home/${candidate#"$HOME/"}" ]]; then
          kind=$(LC_ALL=C od -An -tx1 -N4 "$candidate" | tr -d '[:space:]') || return 1
          case "$kind" in
            7f454c46|feedface|cefaedfe|feedfacf|cffaedfe|cafebabe|cafebabf)
              reconcile_retire "standalone $name at $candidate" rm -- "$candidate" || status=1
              reconcile_gone "$candidate" || status=1
              continue ;;
          esac
        fi
        warn "$name: alternate at $candidate has no supported uninstall method"
      fi
    done <<< "$candidates"
    [[ -x "$link" && -x "$chosen" ]] || return 1
  done
  return "$status"
}


# install_verified_binary <label> <url> <expected sha256> <destination>
# Downloads a single-binary release, refuses it unless it hashes to what the
# publisher's checksum file says, and only then puts it in place. Without the
# hash a truncated or partial transfer installs as a working-looking executable
# that fails later, somewhere else.
install_verified_binary() {
  local label="$1" url="$2" want="$3" dst="$4" mode="${5:-install}" tmp got rc=0

  if [[ -z "$want" ]]; then
    warn "$label: could not read the published checksum — skipping rather than installing unverified"
    return 1
  fi
  tmp=$(mktemp -d) || return 1
  if ! curl -fsSL "$url" -o "$tmp/artifact"; then
    warn "$label: download failed ($url)"
    rm -rf "$tmp"
    return 1
  fi
  got=$(upstream_sha256 "$tmp/artifact")
  if [[ "$got" != "$want" ]]; then
    warn "$label: checksum mismatch — skipping for safety"
    warn "  expected $want"
    warn "  received ${got:-none}"
    rm -rf "$tmp"
    return 1
  fi
  if [[ "$mode" == upgrade ]]; then
    install_executable_replacing "$tmp/artifact" "$dst" "$label" || rc=1
  else
    install_executable_if_path_free "$tmp/artifact" "$dst" "$label" || rc=1
  fi
  rm -rf "$tmp"
  return "$rc"
}

# install_upstream_archive_tool <command> <asset> <member>
apex_matches_older_release() {
  local binary="$1" repo="$2" latest="$3" work="$4" version asset member
  # Apex embeds its version as a standalone string in the Linux executable.
  # Use it to locate the archive, then compare the actual executable bytes.
  version=$(LC_ALL=C strings -a "$binary" | awk '/^[0-9]+\.[0-9]+\.[0-9]+$/' | sort -u) || return 1
  [[ "$(upstream_artifact_state apex "$version" "$latest")" == stale ]] || return 1
  member="apex-$version-linux-x86_64/apex"
  asset="apex-$version-linux-x86_64.tar.gz"
  upstream_fetch_verified_asset "$repo" "v$version" "$asset" "$work/$asset" || return 1
  tar -xOzf "$work/$asset" "$member" | cmp -s "$binary" -
}

# Installs or upgrades ~/.local/bin/<command> from a .tar.gz or .zip asset of
# the command's declared project, verified against GitHub's recorded digest.
# {version} in <asset> and <member> stands for the release without a leading v.
install_upstream_archive_tool() (
  local label="$1" asset_pattern="$2" member_pattern="$3" dst="$HOME/.local/bin/$1"
  local repo tag version asset member tmp candidate probe=--version status=0 apex_compat=0 repair=0
  [[ "$label" == zmx ]] && probe=version
  if [[ "$label" == apex ]] && linux_x86_64_v3_unavailable; then apex_compat=1; fi
  if ! upstream_artifact_needed "$label" "$dst" "$dst" "$probe"; then
    [[ "$apex_compat" == 1 && -f "$dst" && -x "$dst" && ! -L "$dst" ]] || return 0
    upstream_version_probe "$dst" >/dev/null 2>&1 || status=$?
    upstream_compatibility_failure "$status" || return 0
    repair=1
  fi
  if [[ "$label" == zmx && -x "$dst" && -n "$("$dst" list --short 2>/dev/null)" ]]; then
    warn "zmx has active sessions; keeping its current binary until they end"
    return 0
  fi
  repo=$(upstream_project_repo "$label") || { warn "$label: no upstream project is declared"; return 1; }
  tag=$(upstream_latest_tag "$repo") || { warn "$label: could not resolve its current release"; return 1; }
  version=${tag#v}
  asset=${asset_pattern//\{version\}/$version}
  member=${member_pattern//\{version\}/$version}
  tmp=$(mktemp -d) || return 1
  trap 'rm -rf -- "$tmp"' EXIT
  upstream_fetch_verified_asset "$repo" "$tag" "$asset" "$tmp/$asset" || return 1
  case "$asset" in
    *.zip) unzip -o "$tmp/$asset" -d "$tmp" >/dev/null || return 1 ;;
    *)     tar -xzf "$tmp/$asset" -C "$tmp" || return 1 ;;
  esac
  candidate="$tmp/$member"
  if ((repair)) && ! cmp -s "$candidate" "$dst" \
      && ! apex_matches_older_release "$dst" "$repo" "$version" "$tmp"; then
    warn "preserving $dst: it does not match a verified $label release at or below $version"
    return 1
  fi
  if ((apex_compat)); then
    status=0
    upstream_version_probe "$candidate" >/dev/null || status=$?
    if upstream_compatibility_failure "$status"; then
      build_x86_64_baseline apex "$repo" "$tag" "$tmp" || return 1
      candidate="$tmp/apex"
    elif ((status != 0)); then
      return "$status"
    fi
  fi
  if ((repair)); then
    install_executable_replacing "$candidate" "$dst" "$label" || return 1
  else
    upstream_place_artifact "$label" "$candidate" "$dst" || return 1
  fi
  ok "$label $version → ~/.local/bin/$label"
)

install_rtk_deb() (
  local arch="$1" repo tag tmp deb version installed status=0 repair=0 asset="rtk_$1.deb"
  if apt_package_installed rtk && linux_x86_64_v3_unavailable; then
    upstream_version_probe /usr/bin/rtk >/dev/null 2>&1 || status=$?
    if upstream_compatibility_failure "$status"; then repair=1; fi
  fi
  if ((repair)) || ! apt_package_installed rtk || upstream_artifact_needed rtk /usr/bin/rtk /usr/bin/rtk --version; then
    repo=$(upstream_project_repo rtk) || return 1
    tag=$(upstream_latest_tag "$repo") || return 1
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf "$tmp"' EXIT
    upstream_fetch_verified_asset "$repo" "$tag" "$asset" "$tmp/$asset" || return 1
    [[ "$(dpkg-deb -f "$tmp/$asset" Package)" == rtk \
        && "$(dpkg-deb -f "$tmp/$asset" Architecture)" == "$arch" ]] || return 1
    deb="$tmp/$asset"
    if linux_x86_64_v3_unavailable; then
      dpkg-deb --extract "$deb" "$tmp/release" || return 1
      status=0
      upstream_version_probe "$tmp/release/usr/bin/rtk" >/dev/null || status=$?
      if upstream_compatibility_failure "$status"; then
        version=$(dpkg-deb -f "$deb" Version) || return 1
        build_rtk_baseline_deb "$repo" "$tag" "$tmp" "$version" || return 1
        deb="$tmp/rtk-baseline.deb"
      elif ((status != 0)); then
        return "$status"
      fi
      if apt_package_installed rtk; then
        installed=$(dpkg-query -W -f='${Version}' rtk) || return 1
        version=$(dpkg-deb -f "$deb" Version) || return 1
        if dpkg --compare-versions "$version" lt "$installed"; then
          warn "preserving newer RTK package $installed; the publisher offers $version"
          return 1
        fi
      fi
    fi
    apt_report_removals install '' "$deb" || return 1
    apt_install_packages "$deb" || return 1
  fi
  apt_package_installed rtk || return 1
  /usr/bin/rtk --version </dev/null
)

# legacy_tmux_state [zmx-planned] — one tab-separated line: absent, remove,
# preserve<TAB>reason (kept by design), or keep<TAB>reason (kept until fixed).
# zmx-planned treats a zmx this run installs as already present.
legacy_tmux_state() {
  local zmx_planned="${1:-}" removals
  if [[ "$PKGMGR" == brew ]]; then
    "$BREW_BIN" list --formula tmux >/dev/null 2>&1 || { printf 'absent\n'; return 0; }
    [[ -n "$zmx_planned" ]] || command -v zmx >/dev/null 2>&1 \
      || { printf 'keep\tzmx is unavailable\n'; return 0; }
  else
    dpkg --get-selections tmux 2>/dev/null | awk '$2 == "install" { found = 1 } END { exit !found }' \
      || { printf 'absent\n'; return 0; }
    [[ -n "$zmx_planned" || -x "$HOME/.local/bin/zmx" ]] || { printf 'keep\tzmx is unavailable\n'; return 0; }
  fi
  if command -v tmux >/dev/null 2>&1 && tmux has-session 2>/dev/null; then
    printf 'keep\ttmux has live sessions; exit them before removing its package\n'
    return 0
  fi
  if [[ "$PKGMGR" != brew ]]; then
    removals=$(apt_simulated_removals remove tmux) \
      || { printf 'keep\tcould not simulate removing tmux\n'; return 0; }
    if [[ -n "$removals" && "$removals" != tmux ]]; then
      printf 'preserve\tits removal would affect other packages: %s\n' "$(paste -sd' ' - <<< "$removals")"
      return 0
    fi
    [[ "$removals" == tmux ]] || { printf 'keep\tcould not confirm the tmux removal transaction\n'; return 0; }
  fi
  printf 'remove\n'
}

remove_legacy_tmux() {
  local state reason
  IFS=$'\t' read -r state reason < <(legacy_tmux_state)
  case "$state" in
    absent) return 0 ;;
    preserve) warn "preserving tmux because $reason"; return 0 ;;
    keep) warn "keeping tmux: $reason"; return 1 ;;
  esac
  if [[ "$PKGMGR" == brew ]]; then
    "$BREW_BIN" uninstall --formula tmux || return 1
  else
    sudo "${APT_ENV[@]}" "$PKGMGR" remove -y tmux || return 1
  fi
  ok "removed the legacy tmux package"
}

# install_or_upgrade_verified_binary <label> <url> <expected sha256> <dest>
# Replace only an identified older release; retain foreign or newer binaries.
install_or_upgrade_verified_binary() {
  local label="$1" url="$2" want="$3" dst="$4"

  if upstream_binary_is_current "$dst" "$want"; then
    ok "$label is the current upstream release"
    return 0
  fi
  if [[ -x "$dst" && -z "$want" ]]; then
    ok "$label is installed; the published release could not be confirmed"
    return 0
  fi
  if [[ -x "$dst" ]]; then
    if ! upstream_binary_identifies "$label" "$dst"; then
      warn "preserving an unrecognized $label executable at $dst"
      return 0
    fi
    local probe=--version
    [[ "$label" == cosign ]] && probe=version
    upstream_artifact_needed "$label" "$dst" "$dst" "$probe" || return 0
    install_verified_binary "$label" "$url" "$want" "$dst" upgrade \
      && ok "$label upgraded → $dst"
    return
  fi
  info "installing $label (upstream release)…"
  install_verified_binary "$label" "$url" "$want" "$dst" \
    && ok "$label installed → $dst"
}

# The yq release publishes one row per artifact with the hashes in the order
# named by a companion file, rather than the usual "<sha256>  <name>" list.
# Locating SHA-256 by name keeps this working if that order ever changes.
yq_published_sha256() {
  local artifact="$1" order sums column
  order=$(curl -fsSL "$YQ_RELEASE_BASE/checksums_hashes_order" 2>/dev/null) || return 1
  sums=$(curl -fsSL "$YQ_RELEASE_BASE/checksums" 2>/dev/null) || return 1
  column=$(awk '$1 == "SHA-256" { print NR + 1; exit }' <<< "$order")
  [[ -n "$column" ]] || return 1
  awk -v f="$artifact" -v c="$column" '$1 == f { print $c; exit }' <<< "$sums"
}

# Test the terminal database ncurses will use in an ordinary SSH session.
# Kitty exports TERMINFO inside its own windows, so an unqualified infocmp can
# accidentally validate Kitty's private application tree while the default
# database used by ssh, sudo, and detached remote sessions remains incomplete.
xterm_kitty_terminfo_available() {
  command -v infocmp >/dev/null 2>&1 || return 1
  (
    unset TERMINFO TERMINFO_DIRS
    infocmp xterm-kitty >/dev/null 2>&1
  )
}

ensure_xterm_kitty_terminfo() {
  if xterm_kitty_terminfo_available; then
    ok "xterm-kitty terminfo is available without Kitty's private environment"
    return 0
  fi

  local compiled_entry="$HOME/.terminfo/x/xterm-kitty"
  local setup_link_target="$HOME/.local/kitty.app/lib/kitty/terminfo/x/xterm-kitty"
  if [[ -L "$compiled_entry" ]]; then
    if [[ "$(readlink "$compiled_entry")" == "$setup_link_target" ]]; then
      # This exact link is setup-owned and cannot provide terminfo when the app
      # tree is absent or unreadable. The baseline entry below replaces it.
      rm -f -- "$compiled_entry"
      info "cleared setup-owned xterm-kitty link that is unavailable to ncurses"
    else
      fail "preserving user-owned terminfo link that blocks xterm-kitty: $compiled_entry"
    fi
  fi

  command -v tic >/dev/null 2>&1 \
    || fail "tic is required to install xterm-kitty terminfo for SSH sessions"

  local source_path='' downloaded_source=''
  local candidate
  for candidate in \
    "$HOME/.local/kitty.app/lib/kitty/terminfo/kitty.terminfo" \
    "${KITTY_TERMINFO_APP_SOURCES[@]}"; do
    if [[ -f "$candidate" ]]; then
      source_path="$candidate"
      break
    fi
  done

  if [[ -z "$source_path" ]]; then
    downloaded_source=$(mktemp "${TMPDIR:-/tmp}/kitty-terminfo.XXXXXX") \
      || fail "could not create a temporary file for xterm-kitty terminfo"
    info "downloading Kitty's official terminal capability definition…"
    if ! curl -fsSL "$KITTY_TERMINFO_SOURCE_URL" -o "$downloaded_source"; then
      rm -f -- "$downloaded_source"
      fail "could not download xterm-kitty terminfo from Kitty's official repository"
    fi
    source_path="$downloaded_source"
  fi

  mkdir -p "$HOME/.terminfo"
  if ! tic -x -o "$HOME/.terminfo" "$source_path"; then
    [[ -z "$downloaded_source" ]] || rm -f -- "$downloaded_source"
    fail "could not compile xterm-kitty terminfo into ~/.terminfo"
  fi
  [[ -z "$downloaded_source" ]] || rm -f -- "$downloaded_source"

  xterm_kitty_terminfo_available \
    || fail "xterm-kitty terminfo is still unavailable on the default search path"
  ok "xterm-kitty terminfo installed for graphical and headless sessions"
}

# The pkgs.k8s.io archive a legacy kubernetes.list names, spelled as written;
# kubernetes.io's instructions end it in `/deb/`. Empty for any other archive.
kubernetes_legacy_uri() {
  local uri
  uri=$(awk '$1 == "deb" { print $(NF - 1) }' "$1" 2>/dev/null || true)
  [[ "$uri" == "$KUBERNETES_APT_URI/"* && "${uri#"$KUBERNETES_APT_URI/"}" =~ ^v[0-9]+\.[0-9]+/deb/?$ ]] || uri=''
  printf '%s\n' "$uri"
}

kubernetes_apt_uri() {
  local version
  version=$(curl -fsSL "$KUBERNETES_STABLE_URL") || return 1
  [[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s/%s/deb\n' "$KUBERNETES_APT_URI" "${version%.*}"
}

apt_archive_uri() {
  case "$1" in
    git-ppa) printf 'ppa:git-core/ppa\n' ;;
    libreoffice-ppa) printf 'ppa:libreoffice/ppa\n' ;;
    github-cli) printf '%s\n' "$GITHUB_CLI_APT_URI" ;;
    yazi) printf '%s\n' "$YAZI_APT_URI" ;;
    kubernetes) printf '%s\n' "$KUBERNETES_APT_URI" ;;
    google-cloud) printf '%s\n' "$GOOGLE_CLOUD_APT_URI" ;;
    azure-cli) printf '%s\n' "$AZURE_CLI_APT_URI" ;;
    helm) printf '%s\n' "$HELM_APT_URI" ;;
    hashicorp) printf '%s\n' "$HASHICORP_APT_URI" ;;
    claude-desktop) printf '%s\n' "$CLAUDE_DESKTOP_APT_URI" ;;
    vscode) printf '%s\n' "$VSCODE_APT_URI" ;;
    nodesource) printf '%s\n' "$NODESOURCE_APT_URI" ;;
    kitware) printf '%s\n' "$KITWARE_APT_URI" ;;
    *) return 1 ;;
  esac
}

apt_archive_configured() {
  case "$1" in
    git-ppa) find /etc/apt/sources.list.d -name 'git-core-ubuntu-ppa*' 2>/dev/null | grep -q . ;;
    libreoffice-ppa) find /etc/apt/sources.list.d -name 'libreoffice-ubuntu-ppa*' 2>/dev/null | grep -q . ;;
    *) apt_repo_is_configured "$(apt_archive_uri "$1")" ;;
  esac
}

# apt_archive_wanted <archive> — whether this run registers or keeps it.
# Azure and Kitware publish suites per Ubuntu release, so their Release files decide.
apt_archive_wanted() {
  local codename arch
  codename=$(distro_codename)
  arch=$(dpkg --print-architecture 2>/dev/null || printf 'amd64')
  case "$1" in
    git-ppa) [[ "$DISTRO" == ubuntu ]] ;;
    libreoffice-ppa) [[ -z "${SKIP_LIBREOFFICE:-}" && "$DISTRO" == ubuntu ]] && ! libreoffice_installed ;;
    github-cli|yazi|nodesource) return 0 ;;
    kubernetes) [[ "$(vendor_command_state kubectl kubectl "$KUBERNETES_APT_URI" /usr/bin/kubectl)" != foreign ]] ;;
    google-cloud)
      [[ "$(vendor_command_state google-cloud-cli gcloud "$GOOGLE_CLOUD_APT_URI" /usr/bin/gcloud)" != foreign ]] ;;
    azure-cli)
      [[ -n "$codename" && ( "$arch" == amd64 || "$arch" == arm64 ) ]] \
        && curl -fsI "$AZURE_CLI_APT_URI/dists/$codename/Release" >/dev/null 2>&1 ;;
    helm) [[ "$(vendor_command_state helm helm "$HELM_APT_URI" /usr/bin/helm)" != foreign ]] ;;
    hashicorp)
      [[ -n "$codename" ]] \
        && [[ "$(vendor_command_state terraform terraform "$HASHICORP_APT_URI" /usr/bin/terraform)" != foreign ]] ;;
    claude-desktop) [[ -z "${SKIP_CLAUDE_DESKTOP:-}" && ( "$arch" == amd64 || "$arch" == arm64 ) ]] ;;
    vscode) [[ -z "${SKIP_VSCODE:-}" ]] && { apt_gui_app_wanted code '' || apt_repo_is_configured "$VSCODE_APT_URI"; } ;;
    kitware)
      [[ "$DISTRO" == ubuntu && -n "$codename" ]] || return 1
      { apt_package_installed kitware-archive-keyring && apt_repo_is_configured "$KITWARE_APT_URI"; } \
        || curl -fsI "${KITWARE_APT_URI}dists/${codename}/Release" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# Register every third-party archive, before a single package is fetched.
#
# apt resolves a name against the archives configured at that moment, so a
# repository added afterwards cannot influence an install that already ran.
# One index refresh then covers them all.
#
# Nothing here installs a toolbox package: this writes keyrings and source
# lists, refreshes the index once if any changed, and hands Kitware's keyring
# to the package that carries its next rotation.
register_third_party_apt_repos() {
  local codename changed='' arch source_changed kubernetes_uri previous_uri
  codename=$(distro_codename)
  arch=$(dpkg --print-architecture 2>/dev/null || printf 'amd64')

  # Downloading and verifying a key needs these; ask for them once rather than
  # ahead of every archive below.
  apt_report_removals install '' curl gnupg ca-certificates || return 1
  apt_install_packages curl gnupg ca-certificates || return 1

  # --- git — ppa:git-core/ppa, the PPA git-scm.com names for Ubuntu. ---
  if apt_archive_wanted git-ppa && ! apt_archive_configured git-ppa; then
    info "adding the Git maintainers' PPA (ppa:git-core/ppa)…"
    apt_install_candidate software-properties-common || return 1
    if sudo "${APT_ENV[@]}" add-apt-repository -y --no-update ppa:git-core/ppa </dev/null; then
      changed=1
    else
      warn "could not add ppa:git-core/ppa — the distribution Git will be used instead"
    fi
  fi

  # --- LibreOffice — the packaging team's PPA on Ubuntu. ---
  if apt_archive_wanted libreoffice-ppa && ! apt_archive_configured libreoffice-ppa; then
    info "adding the LibreOffice PPA (ppa:libreoffice/ppa)…"
    apt_install_candidate software-properties-common || return 1
    if sudo "${APT_ENV[@]}" add-apt-repository -y --no-update ppa:libreoffice/ppa </dev/null; then
      changed=1
    else
      warn "could not add the LibreOffice PPA — the distribution package will be used instead"
    fi
  fi

  # --- gh — GitHub's own archive (cli.github.com). ---
  if apt_trust_repo_key 'GitHub CLI' "$GITHUB_CLI_KEY_URL" \
      "$GITHUB_CLI_KEYRING" "${GITHUB_CLI_KEY_FINGERPRINTS[@]}"; then
    source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/github-cli.sources \
      "$GITHUB_CLI_APT_URI" stable main "$arch" "$GITHUB_CLI_KEYRING") || return 1
    if [[ -n "$source_changed" ]]; then
      info "added the GitHub CLI apt repo (cli.github.com)"
      changed=1
    fi
  fi

  if ! apt_repo_is_configured "$YAZI_APT_URI" \
      && apt_trust_repo_key Yazi "$YAZI_KEY_URL" "$YAZI_KEYRING" "$YAZI_KEY_FINGERPRINT"; then
    source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/yazi.sources \
      "$YAZI_APT_URI" stable main "$arch" "$YAZI_KEYRING") || return 1
    [[ -z "$source_changed" ]] || changed=1
  fi

  # --- kubectl — the Kubernetes project's archive (pkgs.k8s.io). ---
  if apt_archive_wanted kubernetes; then
    if kubernetes_uri=$(kubernetes_apt_uri) \
        && apt_trust_repo_key kubectl "$kubernetes_uri/Release.key" \
          "$KUBERNETES_KEYRING" "$KUBERNETES_KEY_FINGERPRINT"; then
      previous_uri=$(kubernetes_legacy_uri /etc/apt/sources.list.d/kubernetes.list)
      source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/kubernetes.sources \
        "$kubernetes_uri" / '' '' "$KUBERNETES_KEYRING" "$previous_uri") || return 1
      if [[ -n "$source_changed" ]]; then
        info "added the kubectl apt repo ($kubernetes_uri)"
        changed=1
      fi
    else
      warn "kubectl: could not resolve or trust the latest stable apt repository; keeping existing sources"
    fi
  fi

  if apt_archive_wanted google-cloud \
     && apt_trust_repo_key 'Google Cloud CLI' "$GOOGLE_CLOUD_KEY_URL" \
        "$GOOGLE_CLOUD_KEYRING" "$GOOGLE_CLOUD_KEY_FINGERPRINT"; then
    # Google's kubectl package uses an epoch and otherwise wins over pkgs.k8s.io.
    apt_write_sources "$GOOGLE_CLOUD_KUBECTL_PREFERENCES_FILE" \
      "$(printf 'Package: kubectl\nPin: origin packages.cloud.google.com\nPin-Priority: -1\n')" \
      >/dev/null || return 1
    source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/google-cloud-sdk.sources \
      "$GOOGLE_CLOUD_APT_URI" cloud-sdk main "$arch" "$GOOGLE_CLOUD_KEYRING") || return 1
    if [[ -n "$source_changed" ]]; then
      info "added the Google Cloud CLI apt repo"
      changed=1
    fi
  fi

  # Probe the actual suite; never substitute another distribution's release.
  if apt_archive_wanted azure-cli; then
    if apt_trust_repo_key 'Azure CLI' "$AZURE_CLI_KEY_URL" \
        "$AZURE_CLI_KEYRING" "$AZURE_CLI_KEY_FINGERPRINT"; then
      source_changed=$(apt_write_sources /etc/apt/sources.list.d/azure-cli.sources \
          "$(printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: main\nArchitectures: %s\nSigned-By: %s\n' \
            "$AZURE_CLI_APT_URI" "$codename" "$arch" "$AZURE_CLI_KEYRING")") || return 1
      if [[ -n "$source_changed" ]]; then
        info "added the Azure CLI apt repo ($codename)"
        changed=1
      fi
    fi
  else
    info "Azure CLI: could not confirm a Microsoft apt suite for $codename/$arch"
  fi

  # --- helm — helm.sh's current official archive (packages.buildkite.com). ---
  if apt_archive_wanted helm \
     && apt_trust_repo_key helm "$HELM_KEY_URL" \
        "$HELM_KEYRING" "$HELM_KEY_FINGERPRINT"; then
    source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/helm-stable-debian.sources \
      "$HELM_APT_URI" any main '' "$HELM_KEYRING") || return 1
    if [[ -n "$source_changed" ]]; then
      info "added the helm apt repo (packages.buildkite.com)"
      changed=1
    fi
  fi

  # --- terraform — HashiCorp's archive (apt.releases.hashicorp.com). The
  #     hashicorp.list HashiCorp's instructions write is migrated when it matches. ---
  if apt_archive_wanted hashicorp \
     && apt_trust_repo_key Terraform "$HASHICORP_KEY_URL" \
        "$HASHICORP_KEYRING" "$HASHICORP_KEY_FINGERPRINT"; then
    source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/hashicorp.sources \
      "$HASHICORP_APT_URI" "$codename" main "$arch" "$HASHICORP_KEYRING") || return 1
    if [[ -n "$source_changed" ]]; then
      info "added the HashiCorp apt repo (apt.releases.hashicorp.com)"
      changed=1
    fi
  fi

  # --- Claude Desktop — Anthropic's archive (downloads.claude.ai). ---
  if apt_archive_wanted claude-desktop; then
    if apt_trust_repo_key 'Claude Desktop' "$CLAUDE_DESKTOP_KEY_URL" \
        "$CLAUDE_DESKTOP_KEYRING" "$CLAUDE_DESKTOP_KEY_FINGERPRINT"; then
      source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/claude-desktop.sources \
        "$CLAUDE_DESKTOP_APT_URI" stable main 'amd64 arm64' "$CLAUDE_DESKTOP_KEYRING") || return 1
      if [[ -n "$source_changed" ]]; then
        info "added the Claude Desktop apt repo (downloads.claude.ai)"
        changed=1
      fi
    fi
  elif [[ -z "${SKIP_CLAUDE_DESKTOP:-}" ]] && ! apt_package_installed claude-desktop; then
    warn "Claude Desktop: no packages published for architecture '$arch' — skipping"
  fi

  # --- Visual Studio Code — packages.microsoft.com/repos/code. ---
  # A source the code package wrote is kept, so setup and the package do not
  # take turns rewriting the same file.
  if apt_archive_wanted vscode; then
    if vscode_source_trusted; then
      ok "Visual Studio Code's apt source is signed by Microsoft's key"
    elif apt_trust_repo_key 'Visual Studio Code' "$VSCODE_KEY_URL" \
        "$VSCODE_KEYRING" "$VSCODE_KEY_FINGERPRINT"; then
      source_changed=$(apt_write_repo_sources "$VSCODE_SOURCES" \
        "$VSCODE_APT_URI" stable main 'amd64 arm64' "$VSCODE_KEYRING") || return 1
      if [[ -n "$source_changed" ]]; then
        info "added the Visual Studio Code apt repo (packages.microsoft.com)"
        changed=1
      fi
    fi
  fi

  # --- Node.js — NodeSource (deb.nodesource.com), plus the pin that makes it
  #     the only source apt will accept for the runtime. Both are written here,
  #     before the batch install, because the distribution's nodejs is reachable
  #     as a dependency alternative — nodeenv, which pre-commit pulls in,
  #     declares `gcc | nodejs` — and the pin is what forecloses that for good. ---
  if apt_trust_repo_key 'Node.js' "$NODESOURCE_KEY_URL" \
      "$NODESOURCE_KEYRING" "$NODESOURCE_KEY_FINGERPRINT"; then
    # The pin is only meaningful alongside this repository, and only safe
    # alongside it: pinning the distribution build out while no NodeSource
    # archive is configured would leave the host with no installable Node at
    # all. It is written first so the two can never be out of step.
    install_nodesource_pin || return 1
    source_changed=$(apt_write_sources "$NODESOURCE_SOURCES" \
        "$(printf 'Types: deb\nURIs: %s\nSuites: nodistro\nComponents: main\nArchitectures: %s\nSigned-By: %s\n' \
          "$NODESOURCE_APT_URI" "$arch" "$NODESOURCE_KEYRING")") || return 1
    if [[ -n "$source_changed" ]]; then
      info "added the NodeSource apt repo (deb.nodesource.com, ${NODE_MAJOR}.x)"
      changed=1
    fi
  fi

  # --- cmake — Kitware's archive (apt.kitware.com). ---
  # Probe whether Kitware publishes a suite for this Ubuntu release.
  local kitware_registered=''
  if [[ "$DISTRO" == ubuntu && -n "$codename" ]]; then
    if ! apt_archive_wanted kitware; then
      info "Kitware publishes no CMake archive for Ubuntu $codename — using the distribution package"
    elif apt_package_installed kitware-archive-keyring \
       && apt_repo_is_configured "$KITWARE_APT_URI"; then
      kitware_registered=1  # its own keyring package owns the key and rotation
    elif apt_trust_repo_key CMake "$KITWARE_KEY_URL" \
        "$KITWARE_KEYRING" "$KITWARE_KEY_FINGERPRINT"; then
      kitware_registered=1
    fi
    if [[ -n "$kitware_registered" ]]; then
      source_changed=$(apt_write_repo_sources /etc/apt/sources.list.d/kitware.sources \
        "$KITWARE_APT_URI" "$codename" main '' "$KITWARE_KEYRING") || return 1
      if [[ -n "$source_changed" ]]; then
        info "added the Kitware CMake apt repo (apt.kitware.com, $codename)"
        changed=1
      fi
    fi
  fi

  # One index refresh for every archive above, rather than one per archive.
  if [[ -n "$changed" ]]; then
    sudo "${APT_ENV[@]}" "$PKGMGR" update \
      || warn "apt update failed after adding vendor repositories (installs may use a stale index)"
  fi

  # Kitware rotate the archive key every year and publish the replacement in
  # kitware-archive-keyring, so handing the file to that package is what keeps
  # the host trusting the archive once the pinned key expires. It needs the
  # refreshed index above, and only runs when apt can already see the package:
  # removing the verified key and then failing to replace it would leave the
  # repository untrusted.
  if [[ -n "$kitware_registered" ]] \
     && ! apt_package_installed kitware-archive-keyring \
     && [[ -n "$(apt-cache policy kitware-archive-keyring 2>/dev/null \
          | awk '/Candidate:/ && $2 != "(none)" {print $2}')" ]]; then
    sudo rm -f "$KITWARE_KEYRING"
    if ! apt_report_removals install '' kitware-archive-keyring \
        || ! apt_install_packages kitware-archive-keyring; then
      warn "kitware-archive-keyring did not install — restoring the pinned key"
      apt_trust_repo_key CMake "$KITWARE_KEY_URL" \
        "$KITWARE_KEYRING" "$KITWARE_KEY_FINGERPRINT" \
        || warn "the Kitware archive is no longer trusted; CMake stays on the distribution build"
    fi
  fi
}

# Make NodeSource the only source apt will accept for the Node runtime.
#
# Without this the distribution archive stays a live alternative: a release
# whose own `nodejs` sorts higher than the NodeSource build would win an
# ordinary upgrade, and `apt install npm` — the distribution's separately
# versioned npm, which depends on the distribution's nodejs — would pull that
# runtime in and displace NodeSource's, whose package already Provides: npm.
#
# The specific-form stanza raises NodeSource above the 500 an archive gets by
# default; the general-form stanza puts every other origin below zero, which
# apt treats as "never install". Rewritten only when the content differs, so
# the common case touches nothing.
install_nodesource_pin() {
  local desired
  desired=$(printf '%s\n' \
    "Package: ${NODESOURCE_PINNED_PACKAGES[*]}" \
    'Pin: origin deb.nodesource.com' \
    'Pin-Priority: 600' \
    '' \
    "Package: ${NODESOURCE_PINNED_PACKAGES[*]}" \
    'Pin: release *' \
    'Pin-Priority: -1')

  if [[ -r "$NODESOURCE_PREFERENCES_FILE" ]] \
     && printf '%s\n' "$desired" | cmp -s - "$NODESOURCE_PREFERENCES_FILE"; then
    return 0
  fi
  sudo install -m 0755 -d "$(dirname "$NODESOURCE_PREFERENCES_FILE")"
  if printf '%s\n' "$desired" | sudo tee "$NODESOURCE_PREFERENCES_FILE" >/dev/null; then
    sudo chmod 0644 "$NODESOURCE_PREFERENCES_FILE"
    info "pinned Node.js to NodeSource; the distribution build is no longer installable"
  else
    warn "could not write $NODESOURCE_PREFERENCES_FILE — the distribution Node.js stays installable"
    return 1
  fi
}

# The NodeSource package declares Conflicts/Replaces against the distribution's
# separate `npm` package, so apt retires that one on its own rather than
# refusing the install; the NodeSource build carries its own matching npm.
install_nodesource_package() {
  if apt_install_packages nodejs; then
    ok "Node.js $(dpkg-query -W -f='${Version}' nodejs 2>/dev/null || printf unknown) installed from NodeSource"
  else
    warn "Node.js install failed — see https://github.com/nodesource/distributions"
    return 1
  fi
}

# install_vendor_package <package> <command> <archive uri> <manual-install url>
# A package the distribution does not carry, installed only from the vendor
# archive that is meant to supply it.
install_vendor_package() {
  local pkg="$1" cmd="$2" uri="$3" docs="$4"
  local path
  if [[ "$pkg" == code ]]; then
    path=$(command -v "$cmd" 2>/dev/null || true)
  else
    path="/usr/bin/$cmd"
  fi
  case "$(vendor_command_state "$pkg" "$cmd" "$uri" "$path")" in
    managed)
      apt_install_candidate "$pkg" || return 1
      ;;
    foreign)
      warn "preserving $pkg from an unrecognized provider at $path"
      ;;
    *)
      if ! apt_repo_is_configured "$uri"; then
        warn "$pkg: its apt archive is not configured — not installing it from another source"
        warn "  install manually: $docs"
        return 0
      fi
      apt_install_candidate "$pkg" || { warn "  install manually: $docs"; return 1; }
      ;;
  esac
}

locale_en_us_missing() {
  ! locale -a 2>/dev/null | grep -qi '^en_US\.utf8$\|^en_US\.UTF-8$'
}

# Google Cloud's archive also publishes `kubectl`, versioned with an epoch that
# outranks pkgs.k8s.io. GOOGLE_CLOUD_KUBECTL_PREFERENCES_FILE stops new installs
# from it, but a host that already has that build keeps it and has no candidate
# at all; apt only moves it to the declared minor as an explicit downgrade.
# Prints "installed<TAB>target" for Google's build; target is empty without a replacement.
kubectl_google_replacement() {
  local installed
  apt_package_installed kubectl || return 1
  installed=$(dpkg-query -W -f='${Version}' kubectl 2>/dev/null) || return 1
  apt_version_from_archive kubectl "$installed" "$GOOGLE_CLOUD_APT_URI" || return 1
  printf '%s\t%s\n' "$installed" "$(apt_newest_from_archive kubectl "$KUBERNETES_APT_URI")"
}

kubectl_leave_google_build() {
  local installed target
  IFS=$'\t' read -r installed target < <(kubectl_google_replacement) || return 0
  if [[ -z "$target" ]]; then
    warn "kubectl $installed comes from Google Cloud's archive and $KUBERNETES_APT_URI offers no replacement"
    return 1
  fi
  info "replacing Google Cloud's kubectl $installed with $target from pkgs.k8s.io…"
  apt_report_removals install '' --allow-downgrades "kubectl=$target" || return 1
  apt_install_packages --allow-downgrades "kubectl=$target"
}

# Report whether the Codex app's updates still arrive from OpenAI's archive.
# The package's own maintainer script owns that source list and keyring, so
# this only observes them: a repository that no longer points at OpenAI, or a
# keyring that is no longer the key that signs it, is worth saying out loud
# because it is the channel every future unattended update comes through.
codex_app_verify_repository() {
  if ! apt_repo_is_configured "$CODEX_APP_REPO_URI"; then
    warn "Codex app: no apt source points at $CODEX_APP_REPO_URI — updates will not arrive through apt"
    return 1
  fi
  if ! apt_keyring_is_trusted "$CODEX_APP_KEYRING" "$CODEX_APP_KEY_FINGERPRINT"; then
    warn "Codex app: $CODEX_APP_KEYRING is not the key that signs OpenAI's archive"
    warn "  expected: $CODEX_APP_KEY_FINGERPRINT"
    return 1
  fi
  ok "Codex app updates come from OpenAI's signed apt repository"
}

# install_codex_app <dpkg-architecture>
# Installs from the repository when it is already registered, and otherwise
# performs OpenAI's documented one-time bootstrap: fetch the package they
# publish for this architecture and let apt install it, which is what puts the
# keyring and the source list in place.
install_codex_app() {
  local arch="$1" tmp deb rc=0
  if apt_package_installed "$CODEX_APP_PACKAGE" || apt_repo_is_configured "$CODEX_APP_REPO_URI"; then
    codex_app_verify_repository \
      && apt_install_candidate "$CODEX_APP_PACKAGE" 'Codex app' "$CODEX_APP_REPO_URI"
    return
  fi

  # apt reads a local package only from a path, and only when the name still
  # ends in .deb, so the download goes into a directory of its own.
  tmp=$(mktemp -d) || return 1
  deb="$tmp/chatgpt_${arch}.deb"
  info "downloading the Codex app package from OpenAI (this registers their apt repo)…"
  if ! curl -fsSL "${CODEX_APP_DEB_URL_BASE}/chatgpt_${arch}.deb" -o "$deb"; then
    warn "Codex app: could not download chatgpt_${arch}.deb — see https://learn.chatgpt.com/codex/linux/linux-app"
    rm -rf "$tmp"
    return 1
  fi
  if apt_report_removals install '' "$deb" && apt_install_packages "$deb"; then
    sudo "${APT_ENV[@]}" "$PKGMGR" update || rc=1
    codex_app_verify_repository || rc=1
  else
    warn "Codex app install failed — see https://learn.chatgpt.com/codex/linux/linux-app"
    rc=1
  fi
  rm -rf "$tmp"
  return "$rc"
}

# The VS Code source names Microsoft's archive and its Signed-By keyring holds
# only Microsoft's key, whichever of setup or the code package wrote it.
vscode_source_trusted() {
  local keyring
  [[ -f "$VSCODE_SOURCES" ]] && grep -qxF "URIs: $VSCODE_APT_URI" "$VSCODE_SOURCES" || return 1
  keyring=$(sed -n 's/^Signed-By:[[:space:]]*//p' "$VSCODE_SOURCES" | head -1)
  [[ -n "$keyring" ]] && apt_keyring_is_trusted "$keyring" "$VSCODE_KEY_FINGERPRINT"
}

# install_google_chrome <dpkg-architecture>
# Installs from Google's repository when a source already points at it, and
# otherwise installs the package Google publishes, which registers that source.
install_google_chrome() {
  local arch="$1" tmp deb rc=0
  if apt_repo_is_configured "$GOOGLE_CHROME_REPO_URI"; then
    apt_install_candidate "$GOOGLE_CHROME_PACKAGE" 'Google Chrome' "$GOOGLE_CHROME_REPO_URI"
    return
  fi
  if apt_package_installed "$GOOGLE_CHROME_PACKAGE"; then
    warn "Google Chrome is installed; no apt source points at $GOOGLE_CHROME_REPO_URI for updates"
    return 0
  fi
  tmp=$(mktemp -d) || return 1
  deb="$tmp/google-chrome-stable_current_${arch}.deb"
  info "downloading Google Chrome from Google (this registers their apt repo)…"
  if ! curl -fsSL "$GOOGLE_CHROME_DEB_URL_BASE/google-chrome-stable_current_${arch}.deb" -o "$deb"; then
    warn "Google Chrome: could not download google-chrome-stable_current_${arch}.deb"
    rm -rf "$tmp"
    return 1
  fi
  if apt_report_removals install '' "$deb" && apt_install_packages "$deb"; then
    sudo "${APT_ENV[@]}" "$PKGMGR" update || rc=1
    apt_repo_is_configured "$GOOGLE_CHROME_REPO_URI" \
      || { warn "Google Chrome: its package did not register $GOOGLE_CHROME_REPO_URI"; rc=1; }
  else
    warn "Google Chrome install failed"
    rc=1
  fi
  rm -rf "$tmp"
  return "$rc"
}

stage_packages() {
  local missing=()
  local pkg
  mkdir -p "$HOME/.local/bin"
  export PATH="$HOME/.local/bin:$PATH"

  if [[ "$PKGMGR" == brew ]]; then
    local tap
    for tap in "${BREW_TAPS[@]}"; do
      if "$BREW_BIN" tap | grep -Fxq "$tap"; then
        :
      else
        info "adding required Homebrew tap: $tap"
        "$BREW_BIN" tap "$tap"
      fi
    done

    for pkg in "${PACKAGES_BREW[@]}"; do
      [[ "$pkg" == container-compose && -n "${SKIP_CONTAINER:-}" ]] && continue
      # Homebrew's package-level trust keeps vendor taps scoped to this inventory.
      # https://docs.brew.sh/Tap-Trust
      [[ "$pkg" != */* ]] || "$BREW_BIN" trust --formula "$pkg" || return 1
      missing+=("$pkg")
    done
    if ((${#missing[@]})); then
      info "ensuring declared Homebrew formulae are current…"
      brew_managed install --formula "${missing[@]}" || return 1
    fi

    for pkg in ${PACKAGES_BREW_CLI_CASK[@]+"${PACKAGES_BREW_CLI_CASK[@]}"}; do
      [[ "$pkg" != */* ]] || "$BREW_BIN" trust --cask "$pkg" || return 1
      # Microsoft's documented formula-to-cask migration preserves ~/.azure.
      # https://learn.microsoft.com/cli/azure/install-azure-cli-macos
      if [[ "$pkg" == azure-cli ]] && "$BREW_BIN" list --formula azure-cli >/dev/null 2>&1; then
        brew_managed fetch --cask azure-cli || return 1
        brew_managed uninstall --formula azure-cli || return 1
      fi
      ensure_brew_cask "$pkg" || return 1
    done

  else  # Linux (apt)
    # First refresh the package index (apt update doesn't take -y; that's only
    # for apt install). Best-effort — if offline, we still try the installs.
    # APT_ENV makes this non-interactive (no debconf/needrestart prompts).
    sudo "${APT_ENV[@]}" "$PKGMGR" update || warn "apt update failed (continuing; installs may use a stale index)"

    # 0. Generate en_US.UTF-8. SSH clients forward their LANG (macOS sends
    #    en_US.UTF-8), and perl warns on every start when LANG names a locale
    #    that was never generated. Minimal images do not even install the
    #    `locales` package. locale-gen and the sed are no-ops once applied.
    if locale_en_us_missing; then
      info "generating the en_US.UTF-8 locale that SSH clients forward…"
      # Install the `locales` package first (absent on minimal images).
      if ! apt_package_installed locales; then
        apt_install_candidate locales || return 1
      fi
      # Uncomment the en_US.UTF-8 line in /etc/locale.gen if present + commented.
      if [[ -f /etc/locale.gen ]]; then
        sudo sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
      fi
      sudo "${APT_ENV[@]}" locale-gen en_US.UTF-8 || { warn "locale-gen en_US.UTF-8 failed"; return 1; }
    else
      ok "en_US.UTF-8 locale already generated"
    fi

    # 1. Register every vendor archive, before a single package is fetched,
    #    with a single index refresh covering whatever it adds.
    # Keep the verified provider across a Kubernetes minor's index replacement.
    local kubectl_state
    kubectl_state=$(vendor_command_state kubectl kubectl "$KUBERNETES_APT_URI" /usr/bin/kubectl)
    register_third_party_apt_repos || return 1

    # 2. apt selects current candidates for every declared package in one batch.
    #    Unavailable packages use their declared fallback or are reported.
    local apt_pkgs=() fallback
    for pkg in "${PACKAGES_APT[@]}"; do
      apt_manifest_package_wanted "$pkg" || continue
      if apt-cache show "$pkg" >/dev/null 2>&1; then
        apt_pkgs+=("$pkg")
      elif fallback=$(apt_upstream_fallback "$pkg"); then
        info "apt: this release has no $pkg; $fallback comes from its upstream release below"
      else
        warn "apt: this release has no $pkg — skipped"
      fi
    done
    if ((${#apt_pkgs[@]})); then
      info "ensuring declared apt packages are current…"
      apt_report_removals install '' "${apt_pkgs[@]}" || return 1
      apt_install_packages "${apt_pkgs[@]}" || return 1
    else
      ok "all apt packages already installed or unavailable (handled below)"
    fi

    # 3. Packages that exist only in a vendor archive. Each re-checks that its
    #    own archive is present, so a failed registration leaves the package
    #    uninstalled rather than letting another source answer to the name.
    if [[ -n "${SKIP_VSCODE:-}" ]]; then
      :
    elif apt_preserve_application code; then
      :
    else
      install_vendor_package code code "$VSCODE_APT_URI" \
        "https://code.visualstudio.com/docs/setup/linux"
    fi

    # GNOME Shell extensions are only manageable where the shell itself is
    # installed; on a host without it the app opens to nothing.
    if [[ -z "${SKIP_GNOME_EXTENSIONS:-}" ]] && pkg_installed gnome-shell; then
      local gnome_pkg
      for gnome_pkg in "${PACKAGES_APT_GNOME[@]}"; do
        apt_install_candidate "$gnome_pkg" || return 1
      done
    elif [[ -z "${SKIP_GNOME_EXTENSIONS:-}" ]]; then
      ok "GNOME Shell is not installed; skipped ${PACKAGES_APT_GNOME[*]}"
    fi

    kubectl_leave_google_build \
      || warn "kubectl stays on Google Cloud's build; postflight reports it"
    if [[ "$kubectl_state" == managed ]]; then
      apt_install_candidate kubectl || return 1
    else
      install_vendor_package kubectl kubectl "$KUBERNETES_APT_URI" \
        https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/
    fi
    install_vendor_package helm helm "$HELM_APT_URI" \
      https://helm.sh/docs/intro/install/
    install_vendor_package terraform terraform "$HASHICORP_APT_URI" \
      https://developer.hashicorp.com/terraform/install
    install_vendor_package google-cloud-cli gcloud "$GOOGLE_CLOUD_APT_URI" \
      https://docs.cloud.google.com/sdk/docs/install-sdk#deb
    if apt_repo_is_configured "$AZURE_CLI_APT_URI"; then
      apt_install_candidate azure-cli || return 1
    fi

    # 4. Node.js — the NodeSource build of the declared major. The repository
    #    and its pin went in at step 1, so apt cannot resolve `nodejs` to the
    #    distribution build here even as a dependency of something else.
    local node_installed node_major_installed=''
    node_installed=$(dpkg-query -W -f='${Version}' nodejs 2>/dev/null || true)
    [[ -n "$node_installed" ]] && node_major_installed=${node_installed%%.*}

    if [[ "$node_installed" == *nodesource* && "$node_major_installed" == "$NODE_MAJOR" ]]; then
      apt_install_candidate nodejs || return 1
    elif ! apt_repo_is_configured "$NODESOURCE_APT_URI"; then
      warn "Node.js: the NodeSource ${NODE_MAJOR}.x archive is not configured — leaving ${node_installed:-no Node} in place"
      warn "  see https://github.com/nodesource/distributions"
    else
      local node_note=''
      if [[ -n "$node_installed" && "$node_installed" != *nodesource* ]]; then
        info "replacing the distribution Node.js ($node_installed) with NodeSource ${NODE_MAJOR}.x…"
        node_note='they are distribution packages that depend on the build being replaced'
      else
        info "installing Node.js ${NODE_MAJOR}.x (NodeSource apt repo)…"
      fi
      apt_report_removals install "$node_note" nodejs || return 1
      install_nodesource_package || return 1
    fi

    # 5. GUI applications. Each is opt-out for a headless host.
    if [[ -n "${SKIP_LIBREOFFICE:-}" ]]; then
      info "skipping LibreOffice (SKIP_LIBREOFFICE=1)"
    elif apt_preserve_application libreoffice; then
      :
    elif ! apt_package_installed libreoffice && libreoffice_versioned_bundle_installed; then
      ok "LibreOffice is already installed from its versioned DEB bundle"
    else
      apt_install_candidate libreoffice LibreOffice || return 1
    fi

    if [[ -n "${SKIP_CLAUDE_DESKTOP:-}" ]]; then
      info "skipping Claude Desktop (SKIP_CLAUDE_DESKTOP=1)"
    elif apt_repo_is_configured "$CLAUDE_DESKTOP_APT_URI"; then
      apt_install_candidate claude-desktop 'Claude Desktop' "$CLAUDE_DESKTOP_APT_URI" || return 1
    elif apt_package_installed claude-desktop; then
      warn "Claude Desktop is installed; its apt repository is unavailable for updates"
    fi

    # 6. The Codex app. This one cannot be pre-registered: OpenAI publish no
    #    standalone signing key, so the package they publish is what installs
    #    the keyring and the source list. It is fetched only while that
    #    repository is absent; afterwards it is an ordinary apt package.
    if [[ -n "${SKIP_CODEX_APP:-}" ]]; then
      info "skipping the Codex app (SKIP_CODEX_APP=1)"
    else
      local codex_arch; codex_arch=$(dpkg --print-architecture 2>/dev/null || true)
      case "$codex_arch" in
        amd64|arm64) install_codex_app "$codex_arch" || return 1 ;;
        *) warn "Codex app: no packages published for architecture '${codex_arch:-unknown}' — skipping" ;;
      esac
    fi

    # 6b. Google Chrome, which the browser MCP servers and agent-browser drive.
    if [[ -n "${SKIP_CHROME:-}" ]]; then
      info "skipping Google Chrome (SKIP_CHROME=1)"
    else
      local chrome_arch; chrome_arch=$(dpkg --print-architecture 2>/dev/null || true)
      case "$chrome_arch" in
        amd64|arm64) install_google_chrome "$chrome_arch" || return 1 ;;
        *) warn "Google Chrome: no packages published for architecture '${chrome_arch:-unknown}' — skipping" ;;
      esac
    fi

    # 7. Tools NOT in apt at all — install via their official providers.
    #    Exact user-path artifacts are probed so another same-named command on
    #    PATH cannot accidentally satisfy the declared provider.
    mkdir -p "$HOME/.local/bin"
    local uname_m; uname_m=$(uname -m)
    local rust_triple=""
    case "$uname_m" in
      x86_64)        rust_triple=x86_64-unknown-linux-gnu   ;;
      aarch64|arm64) rust_triple=aarch64-unknown-linux-gnu  ;;
      *) warn "unsupported arch $uname_m — skipping GitHub-release installs" ;;
    esac

    if [[ -n "$rust_triple" ]]; then
      local zmx_arch=$uname_m
      [[ "$zmx_arch" == arm64 ]] && zmx_arch=aarch64
      install_upstream_archive_tool zmx "zmx-{version}-linux-${zmx_arch}.tar.gz" zmx
      install_upstream_archive_tool apex "apex-{version}-linux-${zmx_arch}.tar.gz" \
        "apex-{version}-linux-${zmx_arch}/apex"
      # --- ruff (Astral Python linter/formatter, not in apt) ---
      # The release is an archive rather than a bare binary, so currency is
      # decided by the version ruff reports against the version the project
      # published; the download is checked against GitHub's recorded digest.
      install_upstream_archive_tool ruff "ruff-${rust_triple}.tar.gz" "ruff-${rust_triple}/ruff"
      # --- himalaya (CLI email client, not in apt). Kept current: its
      #     completion interface changed between 1.x and 2.x. ---
      install_upstream_archive_tool himalaya "himalaya.${zmx_arch}-linux.tgz" himalaya

      # --- toolbox commands this release's apt does not carry ---
      # Where apt has the package it owns the command; otherwise the upstream
      # release does. See APT_UPSTREAM_FALLBACKS.
      local lazygit_arch=x86_64
      [[ "$rust_triple" == aarch64-* ]] && lazygit_arch=arm64
      if ! apt-cache show git-delta >/dev/null 2>&1; then
        install_upstream_archive_tool delta \
          "delta-{version}-${rust_triple}.tar.gz" "delta-{version}-${rust_triple}/delta"
      fi
      if ! apt-cache show eza >/dev/null 2>&1; then
        install_upstream_archive_tool eza "eza_${rust_triple}.tar.gz" eza
      fi
      if ! apt-cache show lazygit >/dev/null 2>&1; then
        install_upstream_archive_tool lazygit \
          "lazygit_{version}_linux_${lazygit_arch}.tar.gz" lazygit
      fi
    fi

    # --- yq and cosign — the upstream releases macOS also gets. ---
    # Both are packaged by the distribution, but not as the same software:
    # Ubuntu's `yq` is a different program and its `cosign` a major behind. They
    # sit outside the rust_triple block because their publishers name artifacts
    # by dpkg architecture, which every supported host reports.
    local dpkg_arch; dpkg_arch=$(dpkg --print-architecture 2>/dev/null || true)
    case "$dpkg_arch" in
      amd64|arm64)
        install_rtk_deb "$dpkg_arch" || return 1
        # The published checksum decides both questions at once: whether the
        # artifact needs installing and whether the one already there is the
        # current release. Nothing is downloaded when the bytes already match.
        install_or_upgrade_verified_binary yq \
          "$YQ_RELEASE_BASE/yq_linux_${dpkg_arch}" \
          "$(yq_published_sha256 "yq_linux_${dpkg_arch}")" \
          "$HOME/.local/bin/yq"

        install_or_upgrade_verified_binary cosign \
          "$COSIGN_RELEASE_BASE/cosign-linux-${dpkg_arch}" \
          "$(curl -fsSL "$COSIGN_RELEASE_BASE/cosign_checksums.txt" 2>/dev/null \
             | awk -v f="cosign-linux-${dpkg_arch}" '$2 == f { print $1; exit }')" \
          "$HOME/.local/bin/cosign"
        ;;
      *)
        warn "yq and cosign publish no release for architecture '${dpkg_arch:-unknown}' — skipping"
        ;;
    esac

    # Linux uv is installed by Astral's standalone installer in stage_toolchains.

    # --- apt name aliases: some apt packages install binaries under a different
    #     name than what the dotfiles or muscle memory expect. Create symlinks
    #     in ~/.local/bin/ so they're on PATH without requiring a bash alias. ---
    local alias_entry
    for alias_entry in "${APT_COMMAND_ALIASES[@]}"; do
      ensure_local_command_alias "${alias_entry%%:*}" "${alias_entry#*:}"
    done
  fi

  # TERM describes the client terminal, not whether this host has a desktop.
  # Keep this outside SKIP_FONT and every GUI-specific stage so a plain Kitty
  # SSH session can run ncurses applications on a headless target.
  ensure_xterm_kitty_terminfo
  remove_legacy_tmux || warn "the legacy tmux package stays installed; postflight reports it"
  stage_command_providers
}
