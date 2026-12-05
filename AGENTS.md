# Project guidance

Use the current branch. Create branches and pull requests only when requested. Commit only when requested; push only
when separately requested.

The only supported hosts are Ubuntu 26.04 LTS and macOS 27.

## Toolchain and verification

`setup.sh` is the public entry point. It provisions and verifies the host before configuring agents. `host` runs
provisioning only; `agents` runs synchronization without loading provisioning stages. `plan` reports a run's pending
package, tool, and system changes without making them; when a stage gains or changes a decision, put the decision in a
helper that `scripts/plan.sh` also calls. Keep the agent process separate because it collects independent pass failures
while host stages stop on failure.

Use Bash 3.2-compatible syntax and BSD-compatible flags for shared and macOS code. Linux-only code may use the
distribution's Bash. Agent synchronization uses Bash, coreutils, POSIX `awk`, `sed`, `npx skills`, and native agent
CLIs; do not add a parser runtime to it. Host provisioning already uses `jq`. Empty arrays under Bash 3.2 and `set -u`
need `${array[@]+"${array[@]}"}`. Use `-ef` for symlink identity and name stdin for BSD `paste`: `paste -sd, -`.

Bash 3.2's `set -e` ignores a failing `[[ ]]`, so a test ends each `[[ ]]` assertion with `|| exit 1`, or with
`|| return 1` inside a function.

Run `bash tests/run.sh`. It runs both host and agent tests with isolated homes. Use `--only host` or `--only agents` for
focused checks. Agent shell changes also require the suite on macOS 27 under Apple's Bash 3.2 before claiming
portability. Changes to native agent command integration require `bash tests/integration.sh`, which uses disposable
container state and real CLIs. Do not substitute stubs for native command verification.

After changing `dotfiles/`, run `bash tools/record-known-hashes.sh`. After changing Markdown, run `uvx rumdl fmt .` then
`uvx rumdl check .`.

## Entry points and ownership

`setup.sh` runs from a checkout and through `curl | bash`. Piped execution has no `BASH_SOURCE[0]`; use its `:-`
fallback and `$REPO_DIR` for payload files. Close bootstrap commands' stdin. Agent mutations use `run()`, which closes
stdin so children cannot consume manifests or the streamed script. Keep the agent worker's header contiguous because its
help prints that header.

Host providers belong in `lib/manifest.sh`; agent sources and targets belong in `manifests/`. The top-level manifests
are the core every user gets; stack-specific sets belong in `manifests/profiles/`, and personal rows in the user's
`~/.config/workspace-setup/agents/`, including Claude settings only one user wants (`claude-settings.json`). The core
selects only skills for tools nearly every project uses. Stack- or vendor-specific skills belong in profiles, project
installs, or personal rows. Do not ship a skill for what a CLI documents itself or a core documentation server provides.
Shipped skill rows use `select` mode and first-party sources. Shipped agent settings add missing keys and keep the
values a user already chose; `CONFIG_ADOPT` reverses that for every file and setting it names, backup first. Agent
locations belong in `lib/agents/paths.sh`. Keep configuration ordinary and independent of the disposable payload.

Prefer apt packages and Homebrew formulae or casks that package the intended upstream tool, including packages
maintained by Ubuntu and Homebrew. Use the project's existing user-level package managers when a platform package is
unavailable. Use standalone binaries or installers where needed and containers as a last resort. Select commands by
their declared provider's installed executable. After postflight, retire conflicting standalone executables and
positively identified alternate packages. Respect package ownership and bundled application tools.
`PRESERVE_CLI_DUPLICATES=1` keeps alternate installations. Normal host runs update declared CLI providers within the
selected runtime lines. Install missing desktop apps from vendor downloads, preserve existing apps, and leave their
updates to the apps' own mechanisms.

Use native MCP commands to write agent configuration. Claude uses user scope; replacing a name requires native removal
first. Codex and OpenCode named adds replace names. OpenCode V2 requires `--global`; V1 does not. Neither OpenCode
version has native MCP removal: report requested removal as unresolved. Copilot is optional and requires native removal
before replacement and native enable to clear disabled state. Antigravity is optional; `agy mcp add` replaces a name and
`agy mcp enable` clears disabled state. `agy mcp list` has no JSON, so read its `mcp_config.json`. Preserve unsupported
and undeclared entries.

Compare MCP names, remote-versus-stdio kind, complete URLs, enabled state, and stdio package identity. An explicitly
versioned target requires that version, and declared stdio arguments require those arguments. Read effective native
configuration after writes. Dry runs subtract only their recorded plan; real verification reads the resulting state.

The skills CLI owns its lock file. Install missing sources and payloads, and adopt declared skills the lock does not
record, keeping a differing previous copy; refresh only with `agents --update`. Prune only with the requested pruning
option. Retain all entries from declared whole sources and preserve skills outside the lock. Verify that each mirror
resolves to its own payload.

Link each installed agent's user-level instruction file to the one shared file, classifying and handling each path on
its own as the README's Instructions section describes. Install `dotfiles/agents/instructions.md` only when no path
holds text, adopt a single text, and never merge or overwrite different text without `CONFIG_ADOPT` set to `all` or
`AGENTS.md`. Keep the shipped file under Antigravity's 24,000-byte rule-file limit.

## Host changes

Preserve existing kernel, mount, sysctl, firewall, security, and power settings unless their modification is explicitly
authorized. Optional `system/` files remain manual and include commands that verify their effective runtime values.

Keep package transactions and failures visible. Simulate and report removals with `apt_report_removals`, pass `-y`, and
preserve failures. Do not suppress an apt transaction's output and exit status together.

## Documentation

Keep comments concise and limited to non-obvious current behavior. Cite the upstream version or source beside
undocumented CLI behavior. Keep history in version control. Update the README in place; add documents only when
requested.
