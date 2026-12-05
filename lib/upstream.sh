#!/usr/bin/env bash
# lib/upstream.sh — keeping publisher-installed tools on their current release.
#
# apt carries a packaged tool forward when its candidate moves. A tool
# installed straight from its publisher has nothing doing that, so each run
# compares what is installed against what the project publishes.
#
# One rule governs the rest: upgrade only what identifies itself. An
# unreachable publisher, an unparseable version, or a file this project did not
# place all mean leave it alone and say so.

# upstream_latest_tag <owner/repo> — the current release tag as published.
# Empty when it cannot be determined.
#
# Read from the releases/latest redirect, not the API: the API is rate limited
# per address, and being rate limited must not look like "nothing to upgrade".
upstream_latest_tag() {
  local repo="$1" location
  location=$(curl -fsSI "https://github.com/${repo}/releases/latest" 2>/dev/null \
    | awk 'tolower($1) == "location:" { print $2 }' | tr -d '\r')
  [[ -n "$location" ]] || return 1
  # A repository that has been transferred redirects to the new project rather
  # than to a tag. Anything that is not a tag URL is not a version.
  case "$location" in
    */releases/tag/*) ;;
    *) return 1 ;;
  esac
  printf '%s\n' "${location##*/releases/tag/}"
}

# upstream_latest_version <owner/repo> — the current release, without a leading
# "v". Empty when it cannot be determined.
upstream_latest_version() {
  local tag
  tag=$(upstream_latest_tag "$1") || return 1
  printf '%s\n' "${tag#v}"
}

# Prefer a publisher's checksum sidecar; use GitHub's recorded digest when
# there is none. Sidecars avoid GitHub's shared anonymous API quota.
upstream_release_asset_sha256() {
  local repo="$1" tag="$2" asset="$3" checksum
  checksum=$(curl -fsSL "https://github.com/${repo}/releases/download/${tag}/${asset}.sha256" 2>/dev/null \
    | awk 'NR == 1 { print $1 }') || checksum=''
  if [[ "$checksum" =~ ^[0-9a-fA-F]{64}$ ]]; then
    printf '%s\n' "$checksum" | tr 'A-F' 'a-f'
    return
  fi
  checksum=$(curl -fsSL "https://api.github.com/repos/${repo}/releases/tags/${tag}" 2>/dev/null \
    | jq -r --arg name "$asset" '.assets[] | select(.name == $name) | .digest // empty' 2>/dev/null \
    | sed -n 's/^sha256:\([0-9a-f]\{64\}\)$/\1/p') || checksum=''
  if [[ -n "$checksum" ]]; then
    printf '%s\n' "$checksum"
    return
  fi
  # GitHub's October 2026 release view exposes the same asset digest without
  # API quota. Match its named copy control; a changed view fails closed.
  checksum=$(curl -fsSL "https://github.com/${repo}/releases/expanded_assets/${tag}" \
    | awk -v control="aria-label=\"Copy to clipboard digest for $asset\"" '
      index($0, control) && match($0, /value="sha256:[0-9a-f]+"/) {
        print substr($0, RSTART + 14, RLENGTH - 15)
      }') || return 1
  [[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$checksum"
}

# upstream_fetch_verified_asset <owner/repo> <tag> <asset> <destination>
# Downloads one release asset and keeps it only when it matches that digest.
upstream_fetch_verified_asset() {
  local repo="$1" tag="$2" asset="$3" dst="$4" want got
  want=$(upstream_release_asset_sha256 "$repo" "$tag" "$asset")
  if [[ -z "$want" ]]; then
    warn "$asset: could not read the published digest — skipping rather than installing unverified"
    return 1
  fi
  if ! curl -fsSL "https://github.com/${repo}/releases/download/${tag}/${asset}" -o "$dst" 2>/dev/null; then
    warn "$asset: download failed"
    return 1
  fi
  got=$(upstream_sha256 "$dst")
  if [[ "$got" != "$want" ]]; then
    warn "$asset: checksum mismatch — skipping for safety"
    rm -f "$dst"
    return 1
  fi
}

# upstream_installed_version <command...> — the first dotted version the
# command prints. Empty when it prints nothing versionlike.
#
# The first one, because version blocks carry unrelated numbers further down
# (`cosign version` reports its Go toolchain as "GoVersion: go1.25.0"), and not
# necessarily on the first line: yazi prints "Yazi" above "Version: 26.9.1".
upstream_installed_version() {
  local output
  output=$("$@" </dev/null 2>/dev/null) || return 1
  grep -oE '[0-9]+\.[0-9]+\.[0-9]+' <<< "$output" | head -n1
}

# upstream_artifact_state <label> <installed version> <published version>
#   current   the installed artifact is the published release
#   stale     the published release is newer
#   newer     the installed release is newer
#   unknown   one of them could not be determined
upstream_artifact_state() {
  # A leading v is tag naming, not a version difference, and is normalised at
  # the comparison so every caller gets the same answer for 1.2.3 and v1.2.3.
  local label="$1" installed="${2#v}" published="${3#v}"
  if [[ -z "$installed" || -z "$published" ]]; then
    printf 'unknown\n'
  elif [[ ! "$installed" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ \
       || ! "$published" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'unknown\n'
  elif [[ "$installed" == "$published" ]]; then
    printf 'current\n'
  else
    jq -nr --arg installed "$installed" --arg published "$published" '
      ($installed | split(".") | map(tonumber)) as $i |
      ($published | split(".") | map(tonumber)) as $p |
      if $i == $p then "current" elif $i < $p then "stale" else "newer" end' \
      || printf 'unknown\n'
  fi
}

# upstream_report_state <label> <state> <installed> <published>
# One line per artifact, so a host that is behind says so on every run instead
# of looking converged.
upstream_report_state() {
  local label="$1" state="$2" installed="$3" published="$4"
  case "$state" in
    current) ok "$label $installed is the current upstream release" ;;
    stale)   info "$label $installed is behind the published $published — upgrading…" ;;
    newer)   ok "$label $installed is newer than the published $published; keeping it" ;;
    unknown) ok "$label is installed; the published release could not be confirmed" ;;
  esac
}

# upstream_binary_is_current <path> <published sha256>
# Matching bytes provide a fast convergence check for single-binary releases.
upstream_binary_is_current() {
  local path="$1" want="$2" got
  [[ -x "$path" && -n "$want" ]] || return 1
  got=$(upstream_sha256 "$path") || return 1
  [[ -n "$got" && "$got" == "$want" ]]
}

# Native publisher identifiers, observed in yq 4.53 and cosign 3.1 output.
upstream_binary_identifies() {
  case "$1" in
    yq) "$2" --version 2>/dev/null | grep -F 'https://github.com/mikefarah/yq/' >/dev/null ;;
    cosign) "$2" version 2>/dev/null | grep -F 'cosign: A tool for Container Signing' >/dev/null ;;
    *) return 1 ;;
  esac
}

# upstream_sha256 <file> — the digest, from whichever tool the host has.
# macOS ships `shasum` and no `sha256sum`.
upstream_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" 2>/dev/null | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1
  else
    return 1
  fi
}

# install_executable_if_path_free <source> <destination> <label>
# Installs only onto a path nothing else occupies. This is what protects a
# binary somebody else put there; it never overwrites.
install_executable_if_path_free() {
  local src="$1" dst="$2" label="$3" dir base tmp
  if [[ -x "$dst" ]]; then
    return 0
  fi
  if [[ -e "$dst" || -L "$dst" ]]; then
    warn "preserving existing path that blocks the $label artifact: $dst"
    return 0
  fi
  dir=$(dirname "$dst")
  base=$(basename "$dst")
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/.${base}.install.XXXXXX") || return 1
  if ! cp "$src" "$tmp" || ! chmod 0755 "$tmp" || ! mv "$tmp" "$dst"; then
    rm -f "$tmp"
    return 1
  fi
}

# install_executable_replacing <source> <destination> <label>
# Replaces an artifact that has identified itself as an older release of the
# tool being managed. Everything else goes through the path-free installer.
install_executable_replacing() {
  local src="$1" dst="$2" label="$3" dir base tmp
  dir=$(dirname "$dst")
  base=$(basename "$dst")
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/.${base}.upgrade.XXXXXX") || return 1
  if ! cp "$src" "$tmp" || ! chmod 0755 "$tmp" || ! mv -f "$tmp" "$dst"; then
    rm -f "$tmp"
    warn "$label: could not replace $dst"
    return 1
  fi
}

# upstream_project_repo <command> — the owner/repo declared for this tool.
upstream_project_repo() {
  local label="$1" entry
  for entry in "${UPSTREAM_RELEASE_PROJECTS[@]}"; do
    if [[ "${entry%%:*}" == "$label" ]]; then
      printf '%s\n' "${entry#*:}"
      return 0
    fi
  done
  return 1
}

# Which action upstream_artifact_needed decided on, read by
# upstream_place_artifact. An out-parameter, because these functions also
# report to the user and stdout carries that reporting.
UPSTREAM_ARTIFACT_ACTION=install

# upstream_artifact_decision <command> <path> <version probe...>
# Prints one tab-separated line: "install", "blocked", "undeclared", or an
# upstream_artifact_state result followed by the installed and published versions.
upstream_artifact_decision() {
  local label="$1" path="$2" repo installed published
  shift 2
  if [[ ! -e "$path" && ! -L "$path" ]]; then printf 'install\n'; return 0; fi
  if [[ ! -x "$path" ]]; then printf 'blocked\n'; return 0; fi
  repo=$(upstream_project_repo "$label") || { printf 'undeclared\n'; return 0; }
  installed=$(upstream_installed_version "$@")
  published=$(upstream_latest_version "$repo" 2>/dev/null || true)
  printf '%s\t%s\t%s\n' "$(upstream_artifact_state "$label" "$installed" "$published")" "$installed" "$published"
}

# upstream_artifact_needed <command> <path> <version probe...>
# True when the artifact is missing, or reports a version older than the one
# its project publishes. False — leave it alone — when it is current, when the
# published version cannot be resolved, or when the path holds something else.
upstream_artifact_needed() {
  local label="$1" path="$2" state installed published
  IFS=$'\t' read -r state installed published < <(upstream_artifact_decision "$@")
  case "$state" in
    install)
      UPSTREAM_ARTIFACT_ACTION=install
      info "installing $label (upstream release)…"
      return 0 ;;
    blocked)
      warn "preserving existing path that blocks the upstream $label artifact: $path"
      return 1 ;;
    undeclared)
      ok "$label is installed; no upstream project is declared for it"
      return 1 ;;
  esac
  upstream_report_state "$label" "$state" "$installed" "$published"
  [[ "$state" == stale ]] || return 1
  UPSTREAM_ARTIFACT_ACTION=upgrade
}

# upstream_place_artifact <label> <source> <destination>
# Overwrites only when the decision above was an upgrade.
upstream_place_artifact() {
  local label="$1" src="$2" dst="$3"
  if [[ "${UPSTREAM_ARTIFACT_ACTION:-install}" == upgrade ]]; then
    install_executable_replacing "$src" "$dst" "$label"
  else
    install_executable_if_path_free "$src" "$dst" "$label"
  fi
}

# glibc reports CPU and OS support together, including usable AVX state.
linux_x86_64_v3_unavailable() {
  local help
  [[ "${OS_KIND:-}" == linux && "$(uname -m)" == x86_64 ]] || return 1
  help=$(LC_ALL=C /lib64/ld-linux-x86-64.so.2 --help) || return 1
  [[ "$help" == *'x86-64-v3'* && "$help" != *'x86-64-v3 (supported,'* ]]
}

upstream_compatibility_failure() {
  # SIGILL or an ELF loader rejection on a CPU below x86-64-v3.
  [[ "$1" == 132 || "$1" == 127 ]] && linux_x86_64_v3_unavailable
}

upstream_version_probe() (
  ulimit -c 0
  "$1" --version </dev/null
)

build_apex_cmake() {
  git -C "$1" submodule update --init --recursive --depth 1 </dev/null || return 1
  cmake -S "$1" -B "$2" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS=-march=x86-64 || return 1
  cmake --build "$2" --target apex_cli
}

# Build the same release tag. RTK and GoDaddy use their locked Rust workspace;
# Apex's CMake build uses its recorded cmark-gfm submodule and system libyaml,
# whose headers are removed again when this build installed them.
build_x86_64_baseline() (
  local label="$1" repo="$2" tag="$3" work="$4" source="$4/source" built status yaml="$APEX_YAML_BUILD_PACKAGE"
  info "$label $tag: building for baseline x86-64"
  git clone --quiet --depth 1 --branch "$tag" "https://github.com/$repo.git" "$source" </dev/null || return 1
  case "$label" in
    apex)
      if apt_package_installed "$yaml"; then
        build_apex_cmake "$source" "$work/build" || return 1
      else
        apt_install_candidate "$yaml" || return 1
        status=0
        build_apex_cmake "$source" "$work/build" || status=1
        info "removing $yaml, installed only to build apex"
        if ! apt_report_removals remove '' "$yaml" \
            || ! sudo "${APT_ENV[@]}" "$PKGMGR" remove -y "$yaml"; then
          warn "could not remove $yaml after building apex"
          status=1
        fi
        ((status == 0)) || return 1
      fi
      built="$work/build/apex"
      ;;
    rtk|gddy)
      if [[ "$label" == gddy ]]; then cd "$source/rust" || return 1
      else cd "$source" || return 1; fi
      export RUSTFLAGS='-C target-cpu=x86-64' CFLAGS='-march=x86-64'
      # RTK's glibc target omits the musl allocator implicated in rtk-ai/rtk#5043.
      "$HOME/.cargo/bin/rustup" run stable cargo build --release --locked \
        --target x86_64-unknown-linux-gnu --target-dir "$work/build" --bin "$label" </dev/null || return 1
      built="$work/build/x86_64-unknown-linux-gnu/release/$label"
      ;;
    *) return 1 ;;
  esac
  [[ "$(upstream_installed_version "$built" --version)" == "${tag#v}" ]] || return 1
  install -m 0755 "$built" "$work/$label"
)

build_rtk_baseline_deb() (
  local repo="$1" tag="$2" work="$3" package_version="$4" packager_tag asset
  ensure_rust_stable || return 1
  build_x86_64_baseline rtk "$repo" "$tag" "$work" || return 1
  packager_tag=$(upstream_latest_tag "$CARGO_DEB_REPO") || return 1
  asset="cargo-deb_${packager_tag#v}-1_amd64.deb"
  upstream_fetch_verified_asset "$CARGO_DEB_REPO" "$packager_tag" "$asset" "$work/cargo-deb.deb" || return 1
  dpkg-deb --extract "$work/cargo-deb.deb" "$work/packager" || return 1
  cd "$work/source" || return 1
  export PATH="$work/packager/usr/bin:$PATH"
  # RTK's release workflow packages the built binary via its Cargo metadata.
  CARGO_TARGET_DIR="$work/build" "$HOME/.cargo/bin/rustup" run stable cargo deb --no-build \
    --target x86_64-unknown-linux-gnu --package rtk --deb-version "$package_version+baseline1" \
    --output "$work/rtk-baseline.deb" </dev/null
)

# Replace a staged bundle on the same filesystem with GNU mv.
upstream_place_bundle() {
  local src="$1" dst="$2" move=mv
  [[ "${OS_KIND:-}" != macos ]] || move="$BREW_PREFIX/bin/gmv"
  if [[ -d "$dst" && ! -L "$dst" ]]; then
    "$move" -T --no-copy --exchange "$src" "$dst"
  else
    "$move" -T --no-copy --update=none-fail "$src" "$dst"
  fi
}
