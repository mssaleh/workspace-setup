#!/usr/bin/env bash
# lib/manifest.sh — source-only ownership manifest.
#
# This file describes who owns each installed capability. It is part of the
# disposable setup payload and is never copied into the configured machine.
# The stages consume these arrays and detect packages from installed artifacts.
# shellcheck disable=SC2034 # arrays are consumed by separately sourced stages

# Host runtime release lines; package managers select their current patches.
NODE_MAJOR=26
PYTHON_MINOR=3.14

# macOS system/toolbox formulae. This list is consumed only where PKGMGR is
# brew, so it carries nothing a Mac does not want: xsel is an X11 clipboard
# client and lives in PACKAGES_APT alone.
#
# These taps are maintained by the software's authors. Homebrew also supplies
# the baseline toolbox below.
# https://developers.openai.com/api/docs/libraries/openai-cli
# https://platform.claude.com/docs/en/cli-sdks-libraries/cli/quickstart
# https://opencode.ai/v2/docs/
# https://developer.hashicorp.com/terraform/install
BREW_TAPS=(
  oven-sh/bun
  rtk-ai/tap
  neurosnap/tap
  ttscoff/thelab
  openai/tools
  anthropics/tap
  anomalyco/tap
  hashicorp/tap
)

PACKAGES_BREW=(
  bash bash-completion@2 zsh-autosuggestions zsh-syntax-highlighting coreutils
  eza fd bat ripgrep zoxide yazi fzf chafa
  git git-delta lazygit git-filter-repo pre-commit gh shellcheck
  neurosnap/tap/zmx rsync rclone nmap curl wget
  jq yq pandoc sevenzip
  direnv
  cmake ninja
  "node@$NODE_MAJOR" "python@$PYTHON_MINOR"
  oven-sh/bun/bun rtk-ai/tap/rtk
  helm kubernetes-cli cosign container-compose hashicorp/tap/terraform
  ffmpeg poppler nano
  himalaya ncdu smartmontools pkgconf
  anomalyco/tap/opencode-v2
  ttscoff/thelab/apex
  agent-browser
)

PACKAGES_BREW_CASK=(
  font-jetbrains-mono-nerd-font
)

# Vendor-maintained CLI casks, plus Microsoft's documented Homebrew fallback
# for Azure CLI. Documentation alone does not make that cask first-party.
# https://learn.microsoft.com/cli/azure/install-azure-cli-macos
PACKAGES_BREW_CLI_CASK=(azure-cli openai/tools/openai anthropics/tap/ant)
BREW_CLI_COMMANDS=(opencode openai ant az)

MACOS_DIRECT_APPS=(visual-studio-code libreoffice maccy google-chrome)
MACOS_APP_ARTIFACTS=(
  "visual-studio-code:/Applications/Visual Studio Code.app"
  "google-chrome:/Applications/Google Chrome.app"
  "libreoffice:/Applications/LibreOffice.app"
  "chatgpt:/Applications/ChatGPT.app"
  "claude:/Applications/Claude.app"
  "maccy:/Applications/Maccy.app"
)
VSCODE_MACOS_DOWNLOAD_BASE=https://update.code.visualstudio.com/latest
LIBREOFFICE_DOWNLOAD_BASE=https://download.documentfoundation.org/libreoffice/stable
# OpenAI's desktop download link; the disk image contains ChatGPT.app.
# https://learn.chatgpt.com/docs/app
CHATGPT_MACOS_DOWNLOAD_URL=https://persistent.oaistatic.com/codex-app-prod/Codex.dmg
CLAUDE_MACOS_RELEASES_URL=https://downloads.claude.ai/releases/darwin/universal/RELEASES.json
MACCY_MACOS_DOWNLOAD_URL=https://github.com/p0deje/Maccy/releases/latest/download/Maccy.app.zip
# Google's universal disk image; Chrome then updates itself.
GOOGLE_CHROME_MACOS_DOWNLOAD_URL=https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg
GOOGLE_CLOUD_MACOS_DOWNLOAD_BASE=https://dl.google.com/dl/cloudsdk/channels/rapid/downloads
GOOGLE_CLOUD_MACOS_COMMANDS=(gcloud bq gsutil git-credential-gcloud.sh docker-credential-gcloud)

macos_app_path() {
  local entry
  for entry in "${MACOS_APP_ARTIFACTS[@]}"; do
    [[ "${entry%%:*}" == "$1" ]] || continue
    printf '%s\n' "${entry#*:}"
    return 0
  done
  return 1
}

# Ubuntu packages requested from the distribution repository. Unavailable
# package names are skipped; non-apt providers are listed
# explicitly below instead of being smuggled into this array.
PACKAGES_APT=(
  bash-completion coreutils
  fd-find bat ripgrep zoxide fzf yazi
  git lazygit gh shellcheck
  git-filter-repo pre-commit git-delta
  rsync rclone nmap wget curl
  jq pandoc 7zip
  direnv
  cmake ninja-build
  "python$PYTHON_MINOR" "python$PYTHON_MINOR-venv"
  ffmpeg poppler-utils nano
  ncdu smartmontools xsel pkg-config
  ca-certificates gnupg lsb-release unzip xz-utils fontconfig ncurses-bin
  eza chafa
  # Each of these otherwise arrives only as a recommendation of something above,
  # and a headless run installs without recommendations: Rust links through the
  # C toolchain, git pages through less and fetches over openssh-client, and
  # rclone mounts through fuse3.
  build-essential less openssh-client patch bzip2 fuse3
  # AWS CLI formats its help pages with groff.
  groff
  # Git Credential Manager's self-contained .NET 10 build requires Ubuntu's ICU.
  # https://learn.microsoft.com/dotnet/core/install/linux-ubuntu-install#dependencies
  libicu78
  flatpak
  # Remote shells inherit TERM=xterm-kitty even when this host has no GUI.
  # This package is only terminal capability metadata; it does not install
  # Kitty, X11, Wayland, or any graphical runtime.
  kitty-terminfo
  # Kitty's automatic backend selection also supports an X11 desktop session.
  libxcb-xkb1
)

# Upstream projects installed directly, as "<command>:<owner/repo>". Each run
# compares what is installed against what the project publishes. Colon-
# delimited rather than an associative array: macOS ships bash 3.2 as
# /bin/bash, which is what a fresh Mac runs this with.
UPSTREAM_RELEASE_PROJECTS=(
  zmx:neurosnap/zmx
  ruff:astral-sh/ruff
  rtk:rtk-ai/rtk
  himalaya:pimalaya/himalaya
  copilot:github/copilot-cli
  git-credential-manager:git-ecosystem/git-credential-manager
  uv:astral-sh/uv
  delta:dandavison/delta
  eza:eza-community/eza
  lazygit:jesseduffield/lazygit
  yq:mikefarah/yq
  cosign:sigstore/cosign
  openai:openai/openai-cli
  ant:anthropics/anthropic-cli
  gddy:godaddy/cli
  apex:ApexMarkdown/apex
  container:apple/container
)

# Packages with upstream providers when the configured apt archive lacks them.
# Each entry maps the package to the command installed into ~/.local/bin.
APT_UPSTREAM_FALLBACKS=(git-delta:delta eza:eza lazygit:lazygit)
APT_COMMAND_ALIASES=(fd:fdfind bat:batcat 7zz:7z)

# CLI packages installed outside the toolbox batch.
APT_CLI_PACKAGES=(nodejs kubectl helm terraform google-cloud-cli azure-cli rtk docker-ce-cli code)

# Commands whose declared installers expose them in ~/.local/bin.
LOCAL_CLI_COMMON=(uv uvx aws aws_completer claude codex copilot gddy agy markitdown)
LOCAL_CLI_LINUX=(zmx ruff himalaya yq cosign apex git-credential-manager opencode openai ant kitty kitten)
LOCAL_CLI_MACOS=(ruff kitty kitten)

# Python applications installed with `uv tool install`, which gives each its own
# environment and a launcher in ~/.local/bin. Preferred over pipx or a shared
# virtualenv because uv is already a dependency of this setup.
#
# MarkItDown's documented Python installation supports the requested extras.
UV_TOOLS_COMMON=('markitdown[all]')
UV_TOOLS_MACOS=(ruff)
# Azure uses uv only when Microsoft publishes no apt suite for this host.
# macOS uses the Homebrew cask.
UV_TOOLS_LINUX=(azure-cli)

NPM_TOOLS_COMMON=(npm cf)
# agent-browser installs its platform binary as an optional dependency, so npm's
# blocked install scripts do not affect it (0.45). macOS uses its formula.
NPM_TOOLS_LINUX=(bun agent-browser)
NPM_REGISTRY_URL=https://registry.npmjs.org
AWS_CLI_INSTALL_URL=https://awscli.amazonaws.com/v2/install.sh
CLAUDE_INSTALL_URL=https://claude.ai/install.sh
CODEX_INSTALL_URL=https://chatgpt.com/codex/install.sh
COPILOT_INSTALL_URL=https://gh.io/copilot-install
OPENCODE_INSTALL_URL=https://opencode.ai/v2/install
GODADDY_INSTALL_URL=https://github.com/godaddy/cli/releases/latest/download/install.sh
ANTIGRAVITY_INSTALL_URL=https://antigravity.google/cli/install.sh

# Build dependencies used only if a publisher's x86-64 binary cannot run.
CARGO_DEB_REPO=kornelski/cargo-deb
APEX_YAML_BUILD_PACKAGE=libyaml-dev

# Git Credential Manager ships no default store on Linux, so an unconfigured
# install silently persists nothing. secretservice keeps the secret encrypted in
# the login keyring; it needs a graphical session, which is acceptable here
# because GitHub already authenticates over SSH and never reaches this helper.
# The alternatives are gpg (needs a key, pass and pinentry-tty), cache (memory
# only) and plaintext.
GCM_CREDENTIAL_STORE=secretservice

# Flatpak runtime and the Flathub remote, per https://flathub.org/setup/Ubuntu.
# The GNOME Software plugin is a graphical component and is installed only when
# the flatpak stage runs. flatpak itself is in PACKAGES_APT, which
# apt_manifest_package_wanted filters by SKIP_FLATPAK.
FLATHUB_REMOTE_URL=https://dl.flathub.org/repo/flathub.flatpakrepo
PACKAGES_APT_FLATPAK_DESKTOP=(gnome-software-plugin-flatpak)

# Supplementary groups a workstation user needs for direct device access. The
# docker group is deliberately absent: stage_docker owns it, and it only exists
# once Docker Engine is installed.
#   dialout  serial adapters (/dev/ttyUSB*, /dev/ttyACM*)
#   kvm      /dev/kvm, required by the VM-backed sandboxes the coding agents run
#   render   GPU compute — /dev/dri/renderD*, and /dev/kfd on AMD
#   video    /dev/dri/card*, webcams
#   audio    /dev/snd/*, for sound from SSH sessions and user services
# logind grants an ACL over some of these to whoever holds the graphical seat,
# which does not cover SSH sessions, cron or systemd units.
WORKSTATION_GROUPS=(dialout kvm render video audio)

# Single-binary releases installed into ~/.local/bin, which the shipped shell
# files put ahead of /usr/bin. Each publisher names the artifact by dpkg
# architecture and posts a checksum beside it. The checksum travels over the
# same TLS session, so it proves the download arrived intact, not who built it.
YQ_RELEASE_BASE=https://github.com/mikefarah/yq/releases/latest/download
COSIGN_RELEASE_BASE=https://github.com/sigstore/cosign/releases/latest/download

KITTY_INSTALL_URL=https://sw.kovidgoyal.net/kitty/installer.sh
KITTY_LATEST_VERSION_URL=https://sw.kovidgoyal.net/kitty/current-version.txt
KITTY_MACOS_REQUIREMENT='=anchor apple generic and identifier "net.kovidgoyal.kitty" and certificate leaf[subject.OU] = "NTY7FVCEKP"'
NERD_FONTS_REPO=ryanoasis/nerd-fonts
NERD_FONT_ASSET=JetBrainsMono.tar.xz

# Where an installed Kitty keeps the terminfo source this setup compiles when
# the host database has no xterm-kitty entry. The per-user tree is probed first
# and is derived from $HOME at the point of use; these are the macOS
# application-bundle layouts, which are absolute.
KITTY_TERMINFO_APP_SOURCES=(
  /Applications/kitty.app/Contents/Resources/kitty/terminfo/kitty.terminfo
  /Applications/kitty.app/Contents/Resources/terminfo/kitty.terminfo
)

# Official source used only when the host's package database has no
# xterm-kitty entry, without requiring Kitty or a graphical session.
KITTY_TERMINFO_SOURCE_URL=https://raw.githubusercontent.com/kovidgoyal/kitty/master/terminfo/kitty.terminfo

# Documentation/inventory for non-default-repository providers. These names
# are intentionally not fed to brew or apt.
PROVIDERS_COMMON_UPSTREAM=(rustup uv-standalone kitty gddy agy aws-cli claude codex copilot)
PROVIDERS_MACOS_UPSTREAM=(apple-container-signed-pkg rosetta google-cloud-cli visual-studio-code libreoffice maccy google-chrome chatgpt claude-desktop)
# yq and cosign are packaged by the distribution, but not as the same software
# macOS gets: Ubuntu's `yq` is kislyuk's jq wrapper rather than the mikefarah
# program, and its `cosign` is a major behind. Both come from the upstream
# release instead — see YQ_RELEASE_BASE and COSIGN_RELEASE_BASE above.
PROVIDERS_LINUX_UPSTREAM=(zmx ruff himalaya yq cosign git-credential-manager apex uv-standalone claude codex copilot opencode openai ant)
# Capabilities the distribution either does not package or packages too far
# behind to use, taken from the vendor's own signed archive instead.
PROVIDERS_LINUX_OFFICIAL_REPO=(
  kubectl helm terraform docker-engine docker-compose-v2 claude-desktop nodejs
  cmake gh chatgpt google-chrome-stable code google-cloud-cli azure-cli yazi
)

# Equivalent application packages: apt package, store, application id.
# Library packages and host toolchains still require their declared providers.
# https://www.libreoffice.org/download-other/
# https://code.visualstudio.com/docs/setup/linux
# https://mattjakeman.com/apps/extension-manager/
APT_APPLICATION_EQUIVALENTS=(
  libreoffice:flatpak:org.libreoffice.LibreOffice
  libreoffice:snap:libreoffice
  code:flatpak:com.visualstudio.code
  code:snap:code
  gnome-shell-extension-manager:flatpak:com.mattjakeman.ExtensionManager
)

# Desktop applications that only make sense where GNOME Shell is installed.
# Presence of the shell is what decides, not the session type: a host can be
# provisioned over ssh and used at its own display later.
PACKAGES_APT_GNOME=(gnome-shell-extension-manager)

# apt pin making NodeSource the only permitted source of the Node runtime. The
# first stanza outranks an archive's default 500; the second denies every other
# origin, so neither `apt install nodejs` nor `apt install npm` can reach the
# distribution build. NodeSource's package already Provides: npm.
NODESOURCE_PREFERENCES_FILE=/etc/apt/preferences.d/nodesource.pref
NODESOURCE_PINNED_PACKAGES=(nodejs npm nodejs-doc libnode-dev)

# Ubuntu Launchpad PPAs.
# git-scm.com names ppa:git-core/ppa as the way to get the current stable Git
# on Ubuntu; the distribution trails it by two minor releases.
PROVIDERS_UBUNTU_PPA=(libreoffice git)

# ── vendor apt archives ────────────────────────────────────────────────────
# One declaration per archive: key source, required fingerprint, keyring path,
# and what the source line points at. All are registered before anything is
# installed. A .asc keyring path keeps the key armoured, matching what that
# publisher documents; apt accepts either form.

# kubectl resolves the stable release at install time, then uses its apt minor.
# https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/
KUBERNETES_STABLE_URL=https://dl.k8s.io/release/stable.txt
KUBERNETES_APT_URI=https://pkgs.k8s.io/core:/stable:
KUBERNETES_KEYRING=/etc/apt/keyrings/kubernetes-apt-keyring.gpg
KUBERNETES_KEY_FINGERPRINT=DE15B14486CD377B9E876E1A234654DA9A296436

# https://yazi-rs.github.io/docs/installation/#debian-and-ubuntu
YAZI_APT_URI=https://yazi-rs.github.io/builds/
YAZI_KEY_URL=${YAZI_APT_URI}yazi-keyring.gpg
YAZI_KEY_FINGERPRINT=B77B412E5B653539B78695DC9243857960560E6C
YAZI_KEYRING=/usr/share/keyrings/yazi-keyring.gpg

# helm. Ubuntu does not publish a binary package by this name;
# the Emacs framework owns `helm` as a source package and ships it as
# elpa-helm. The Buildkite-hosted archive is helm.sh's current official path;
# its "any/ any" suite supplies Ubuntu.
HELM_APT_URI=https://packages.buildkite.com/helm-linux/helm-debian/any/
HELM_KEY_URL=https://packages.buildkite.com/helm-linux/helm-debian/gpgkey
HELM_KEYRING=/usr/share/keyrings/helm.gpg
HELM_KEY_FINGERPRINT=DDF78C3E6EBB2D2CC223C95C62BA89D07698DBC6

# Terraform — HashiCorp's archive, one suite per Ubuntu codename. The keyring
# path is the one HashiCorp documents, so a source added by hand converges.
# HashiCorp rotated this key on 2026-09-10 (HCSEC-2026-33).
# https://developer.hashicorp.com/terraform/install
# https://discuss.hashicorp.com/t/hcsec-2026-33-hashicorp-linux-signing-gpg-key-update-ca026560/77734
HASHICORP_APT_URI=https://apt.releases.hashicorp.com
HASHICORP_KEY_URL=https://apt.releases.hashicorp.com/gpg
HASHICORP_KEYRING=/usr/share/keyrings/hashicorp-archive-keyring.gpg
HASHICORP_KEY_FINGERPRINT=D55C0D1AC78A8D8126CB631CFC9CA96ACA026560

# Claude Desktop. Linux support is beta and publishes for amd64/arm64 only.
CLAUDE_DESKTOP_APT_URI=https://downloads.claude.ai/claude-desktop/apt/stable
CLAUDE_DESKTOP_KEY_URL=https://downloads.claude.ai/claude-desktop/key.asc
CLAUDE_DESKTOP_KEYRING=/usr/share/keyrings/claude-desktop-archive-keyring.asc
CLAUDE_DESKTOP_KEY_FINGERPRINT=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE

# Visual Studio Code — Microsoft's own archive. The suite is `stable` rather
# than a release codename: one repository serves every distribution version.
# Signed with Microsoft's long-standing key, not the 2025 key the Ubuntu prod
# repository moved to, so the two cannot share a keyring.
VSCODE_APT_URI=https://packages.microsoft.com/repos/code
VSCODE_KEY_URL=https://packages.microsoft.com/keys/microsoft.asc
VSCODE_KEYRING=/usr/share/keyrings/microsoft-archive-keyring.asc
VSCODE_KEY_FINGERPRINT=BC528686B50D79E339D3721CEB3E94ADBE1229CF
# The code package's maintainer script rewrites this file on every update, with
# its own keyring and only the host architecture (code 1.148 postinst).
VSCODE_SOURCES=/etc/apt/sources.list.d/vscode.sources

# Node.js. NodeSource publish a setup_<major>.x script meant to be piped into
# `sudo bash`; it is not used here because it rewrites the keyring and the
# source list on every invocation, so a re-run is never a no-op.
NODESOURCE_APT_URI="https://deb.nodesource.com/node_${NODE_MAJOR}.x"
NODESOURCE_KEY_URL=https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key
NODESOURCE_KEYRING=/usr/share/keyrings/nodesource.gpg
NODESOURCE_SOURCES=/etc/apt/sources.list.d/nodesource.sources
NODESOURCE_KEY_FINGERPRINT=6F71F525282841EEDAF851B42F59B5F99B1BE0B4

# Docker Engine + Compose v2. The per-distribution URLs serve the same key.
# The keyring path keeps the .asc suffix Docker's own instructions use.
DOCKER_APT_URI_BASE=https://download.docker.com/linux
DOCKER_KEYRING=/etc/apt/keyrings/docker.asc
DOCKER_KEY_FINGERPRINT=9DC858229FC7DD38854AE2D88D81803C0EBFCD88

# Distribution packages that conflict with the official Docker Engine. Docker's
# own instructions remove these first; containerd and runc are superseded by
# containerd.io, and docker-compose is the retired v1.
DOCKER_CONFLICTING_PACKAGES=(
  docker.io docker-compose docker-compose-v2 docker-doc podman-docker containerd runc
)

# CMake from Kitware's archive, with the distribution package as fallback
# until Kitware publishes a matching suite. Kitware rotate the signing key and ship
# `kitware-archive-keyring` to carry the replacement, which is installed once
# the repository is trusted.
KITWARE_APT_URI=https://apt.kitware.com/ubuntu/
KITWARE_KEY_URL=https://apt.kitware.com/keys/kitware-archive-latest.asc
KITWARE_KEYRING=/usr/share/keyrings/kitware-archive-keyring.gpg
KITWARE_KEY_FINGERPRINT=4DBEBE3EEC96E7B8C6EC5BE99E92FDC6C5B9BA75

# GitHub's archive for the `gh` CLI. GitHub sign it with multiple keys and rotate
# them, so every key in the downloaded keyring must be one of these — an
# unrecognised key means the keyring is not the one GitHub published.
GITHUB_CLI_APT_URI=https://cli.github.com/packages
GITHUB_CLI_KEY_URL=https://cli.github.com/packages/githubcli-archive-keyring.gpg
GITHUB_CLI_KEYRING=/etc/apt/keyrings/githubcli-archive-keyring.gpg
GITHUB_CLI_KEY_FINGERPRINTS=(
  2C6106201985B60E6C7AC87323F3D4EA75716059
  7F38BBB59D064DBCB3D84D725612B36462313325
)

# https://docs.cloud.google.com/sdk/docs/install-sdk#deb
GOOGLE_CLOUD_APT_URI=https://packages.cloud.google.com/apt
GOOGLE_CLOUD_KEY_URL=https://packages.cloud.google.com/apt/doc/apt-key.gpg
GOOGLE_CLOUD_KEYRING=/usr/share/keyrings/cloud.google.gpg
GOOGLE_CLOUD_KEY_FINGERPRINT=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
GOOGLE_CLOUD_KUBECTL_PREFERENCES_FILE=/etc/apt/preferences.d/google-cloud-kubectl.pref

# https://learn.microsoft.com/cli/azure/install-azure-cli-linux?pivots=apt
AZURE_CLI_APT_URI=https://packages.microsoft.com/repos/azure-cli
AZURE_CLI_KEY_URL=https://packages.microsoft.com/keys/microsoft.asc
AZURE_CLI_KEYRING=/etc/apt/keyrings/azure-cli.gpg
AZURE_CLI_KEY_FINGERPRINT=BC528686B50D79E339D3721CEB3E94ADBE1229CF

# The Codex desktop app, published by OpenAI as the `chatgpt` package. OpenAI
# document no standalone key URL: the downloaded package's maintainer script is
# what installs the keyring and registers the repository, and every later
# version arrives through that repository. The bootstrap package is therefore
# fetched only when the repository is not already configured.
CODEX_APP_PACKAGE=chatgpt
CODEX_APP_DEB_URL_BASE=https://persistent.oaistatic.com/codex-app-prod/linux/deb/latest
CODEX_APP_REPO_URI=https://persistent.oaistatic.com/codex-app-prod/linux/deb
CODEX_APP_KEYRING=/usr/share/keyrings/chatgpt-archive-keyring.gpg
CODEX_APP_KEY_FINGERPRINT=3BFA0E4AE8B8CC16A2D9BA684A3B4A566C4660E4

# Google Chrome, for the browser tools agents use. Like the Codex app, Google's
# package installs the keyring and writes its own source
# (/etc/apt/sources.list.d/google-chrome.sources), so the published package is
# fetched only while no source points at Google's archive. The prefix matches
# the current chrome-stable/deb path and the older chrome/deb one.
GOOGLE_CHROME_PACKAGE=google-chrome-stable
GOOGLE_CHROME_DEB_URL_BASE=https://dl.google.com/linux/direct
GOOGLE_CHROME_REPO_URI=https://dl.google.com/linux/chrome
