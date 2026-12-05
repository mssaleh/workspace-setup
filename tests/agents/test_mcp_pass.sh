#!/usr/bin/env bash
# The MCP pass installs a server into every declared agent, and only where absent.
set -uo pipefail
# shellcheck disable=SC2034  # read by helpers.sh
TEST_NAME=test_mcp_pass
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

root=$(sandbox_new); sandbox_env "$root"
trap 'sandbox_rm "$root"' EXIT

export MANIFEST_DIR="$root/manifests"; mkdir -p "$MANIFEST_DIR"
printf 'acme/pack\talpha\tselect\n' > "$MANIFEST_DIR/skills.tsv"
{ printf 'devtools\tstdio\tdevtools-mcp@latest\tclaude-code,codex,opencode\n'
  printf 'docs\thttp\thttps://docs.example/mcp\tclaude-code,codex,opencode\n'
} > "$MANIFEST_DIR/mcp.tsv"
printf "claude-code\twidgets\tacme/widgets\twidget\n" > "$MANIFEST_DIR/plugins.tsv"

. "$REPO_DIR/lib/agents/log.sh"; . "$REPO_DIR/lib/agents/manifest.sh"; . "$REPO_DIR/lib/agents/agentcfg.sh"
. "$REPO_DIR/lib/agents/mcp.sh"; . "$REPO_DIR/lib/agents/plugins.sh"; . "$REPO_DIR/lib/agents/verify.sh"

out=$(mcp_converge 2>&1)
assert_contains "installs devtools into all three" "$out" "installing devtools into claude-code,codex,opencode"
assert_eq "claude has both servers"   "$(agent_mcp_names claude-code | tr '\n' ' ')" "devtools docs "
assert_eq "codex has both servers"   "$(agent_mcp_names codex       | tr '\n' ' ')" "devtools docs "
assert_eq "opencode has both"         "$(agent_mcp_names opencode    | tr '\n' ' ')" "devtools docs "

# Second run must write nothing: the manifest is checked against the agent config.
# Deltas are counted from the output, not the DELTAS variable: a command
# substitution runs in a subshell, so the caller's counter never moves.
out=$(mcp_converge 2>&1)
assert_eq "second run makes no changes" "$(grep -c '^~' <<< "$out")" "0"
assert_contains "second run reports presence" "$out" "docs correct for installed targets in claude-code,codex,opencode"

# One agent losing a server is repaired without touching the others.
sandbox_del_mcp codex devtools
agent_mcp_invalidate
out=$(mcp_converge 2>&1)
assert_contains "repairs only the agent that drifted" "$out" "installing devtools into codex"
assert_eq "exactly one change" "$(grep -c '^~' <<< "$out")" "1"

# A project-scoped Claude server is reported, never rewritten.
sandbox_set_project_mcp /tmp/proj stray http https://x
agent_mcp_invalidate
out=$(mcp_report_project_scope 2>&1)
assert_contains "names the project-only server" "$out" "'stray' exists only under /tmp/proj"
assert_eq "project config untouched" "$(claude_project_mcp)" "$(printf 'stray\t/tmp/proj')"

# Undeclared servers can belong to desktop integrations.
sandbox_set_mcp codex node_repl stdio node-repl-pkg
agent_mcp_invalidate
out=$(mcp_report_undeclared 2>&1)
assert_contains "reports the undeclared server" "$out" "codex: 'node_repl' configured but not declared"
assert_contains "node_repl survives" "$(agent_mcp_names codex)" "node_repl"
# What a Codex plugin or the Codex desktop app supplies is not user configuration.
sandbox_set_mcp codex app_tools stdio "$CODEX_HOME/plugins/cache/openai-bundled/app-tools/1/launch"
sandbox_set_mcp codex app_repl stdio /usr/lib/chatgpt/resources/cua_node/bin/node_repl
sandbox_set_mcp codex mac_use stdio /Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl
agent_mcp_invalidate
out=$(mcp_report_undeclared 2>&1)
assert_absent "a plugin's server is not reported" "$out" "'app_tools'"
assert_absent "a Linux desktop app's server is not reported" "$out" "'app_repl'"
assert_absent "a macOS app bundle's server is not reported" "$out" "'mac_use'"
assert_contains "the user's own still is" "$out" "codex: 'node_repl' configured but not declared"

# --- the name-collision defect this repo exists to prevent ---
# A server that kept its name while its target was overwritten must be repaired,
# and must never be reported as satisfied.
sandbox_set_mcp claude-code docs remote https://WRONG.example/mcp
agent_mcp_invalidate
out=$( { verify_mcp; } 2>&1 )
assert_contains "verify rejects a name pointing elsewhere" "$out" "'docs' in claude-code points elsewhere"
out=$(mcp_converge 2>&1)
assert_contains "converge warns about the mismatch" "$out" "does not match the manifest"
assert_contains "converge reinstalls the wrong one" "$out" "installing docs into claude-code"
assert_eq "target is repaired" "$(agent_mcp_target claude-code docs)" "$(printf 'remote\thttps://docs.example/mcp\ttrue')"
out=$( { verify_mcp; } 2>&1 )
assert_absent "verify is satisfied after repair" "$out" "points elsewhere"

sandbox_set_mcp opencode docs remote https://WRONG.example/mcp
agent_mcp_invalidate
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
assert_eq "OpenCode replaces an incorrect target through its native add" \
  "$(agent_mcp_target opencode docs)" "$(printf 'remote\thttps://docs.example/mcp\ttrue')"

# A stdio row is matched on the package, not on the npx runner in front of it.
assert_eq "stdio target normalises past npx" "$(agent_mcp_target codex devtools)" \
  "$(printf 'stdio\tdevtools-mcp@latest\ttrue')"

# --- a server present with the right URL but switched off is not satisfied ---
sandbox_set_mcp codex devtools stdio devtools-mcp@latest
# awk into a temporary file, because BSD sed needs an argument after -i and
# GNU sed refuses one.
awk '{ print }
     /^args = / { print "enabled = false" }' \
  "$CODEX_HOME/config.toml" > "$CODEX_HOME/config.toml.new"
mv "$CODEX_HOME/config.toml.new" "$CODEX_HOME/config.toml"
agent_mcp_invalidate
out=$( { verify_mcp; } 2>&1 )
assert_contains "verify rejects a disabled server" "$out" "codex → disabled"
out=$(mcp_converge 2>&1)
assert_contains "converge reinstalls a disabled server" "$out" "installing devtools into codex"
agent_mcp_invalidate
out=$( { verify_mcp; } 2>&1 )
assert_absent "verify is satisfied once it is enabled" "$out" "disabled"

# A settled row has nothing to say. This is where the three lists in
# mcp_row_state are all empty at once, and bash 3.2 — the bash macOS ships —
# calls an empty array unbound under `set -u`, so an array here would print
# three errors per row on every macOS run while the value stayed correct.
err=$( { mcp_converge >/dev/null; } 2>&1 )
assert_eq "a converged mcp pass writes nothing to stderr" "$err" ""

# --- a stdio row names a package, not a way of starting it ---
# The runner is already stripped; the directory a binary was installed into and
# the version it resolved at are no more the server's identity than `npx` is.
assert_eq "a global binary is the package it runs" \
  "$(mcp_stdio_identity /Users/x/.npm/packages/bin/devtools-mcp)" "devtools-mcp"
assert_eq "so is a versioned package spec" \
  "$(mcp_stdio_identity devtools-mcp@1.2.3)" "devtools-mcp"
assert_eq "a scope is not a version" \
  "$(mcp_stdio_identity @acme/devtools-mcp)" "@acme/devtools-mcp"
assert_eq "and a scoped spec still loses only the version" \
  "$(mcp_stdio_identity @acme/devtools-mcp@2.0.0)" "@acme/devtools-mcp"

assert_eq "@latest is satisfied by the installed binary" \
  "$(mcp_stdio_matches 'devtools-mcp@latest' '/usr/local/bin/devtools-mcp' && echo yes)" "yes"
assert_eq "and by any version of the package" \
  "$(mcp_stdio_matches 'devtools-mcp@latest' 'devtools-mcp@0.4.1' && echo yes)" "yes"
assert_eq "but never by a different package" \
  "$(mcp_stdio_matches 'devtools-mcp@latest' '/usr/local/bin/other-mcp' || echo no)" "no"
# A row that pins a version means it: that is the only reason to write one.
assert_eq "a pinned row rejects another version" \
  "$(mcp_stdio_matches 'devtools-mcp@1.2.3' 'devtools-mcp@2.0.0' || echo no)" "no"
assert_eq "a pinned row rejects an unversioned binary" \
  "$(mcp_stdio_matches 'devtools-mcp@1.2.3' '/usr/local/bin/devtools-mcp' || echo no)" "no"
assert_eq "a pinned row accepts itself" \
  "$(mcp_stdio_matches 'devtools-mcp@1.2.3' 'devtools-mcp@1.2.3' && echo yes)" "yes"

# So a host already running the package is left alone, not rewritten.
sandbox_set_mcp claude-code devtools stdio /opt/homebrew/bin/devtools-mcp
agent_mcp_invalidate
out=$(mcp_converge 2>&1)
assert_eq "an installed binary is not rewritten" "$(grep -c '^~' <<< "$out")" "0"
out=$( { verify_mcp; } 2>&1 )
assert_absent "and verification is satisfied by it" "$out" "points elsewhere"
out=$(mcp_report_variants 2>&1)
assert_contains "what it actually runs is named" "$out" \
  "claude-code → /opt/homebrew/bin/devtools-mcp"

# --- an agent that lacks the row gets what the others already run ---
sandbox_set_mcp claude-code devtools stdio /opt/homebrew/bin/devtools-mcp
sandbox_set_mcp codex       devtools stdio /opt/homebrew/bin/devtools-mcp
sandbox_del_mcp opencode devtools
agent_mcp_invalidate
assert_eq "the host's own spelling is what gets installed" \
  "$(mcp_host_target devtools stdio 'devtools-mcp@latest' claude-code,codex,opencode)" \
  "/opt/homebrew/bin/devtools-mcp"
out=$(mcp_converge 2>&1)
assert_contains "and the plan says so" "$out" \
  "installing devtools into opencode as /opt/homebrew/bin/devtools-mcp, which the other agents already run"
agent_mcp_invalidate
assert_eq "so the host runs one server one way" \
  "$(agent_mcp_target opencode devtools)" "$(printf 'stdio\t/opt/homebrew/bin/devtools-mcp\ttrue')"
out=$(mcp_converge 2>&1)
assert_eq "and it settles" "$(grep -c '^~' <<< "$out")" "0"

# --- agents that all satisfy the row but start it differently ---
sandbox_set_mcp claude-code devtools stdio /opt/homebrew/bin/devtools-mcp
sandbox_set_mcp codex       devtools stdio devtools-mcp@latest
sandbox_set_mcp opencode    devtools stdio devtools-mcp@latest
agent_mcp_invalidate
out=$(mcp_converge 2>&1)
assert_eq "no row is unsatisfied, so nothing is installed" "$(grep -c '^~' <<< "$out")" "0"
out=$(mcp_report_variants 2>&1)
assert_contains "but the split is reported" "$out" "'devtools' is started differently by different agents"
assert_contains "naming what each one runs" "$out" "claude-code → /opt/homebrew/bin/devtools-mcp"
assert_contains "and saying nothing here repairs it" "$out" "pick one and install it into all of them"

sandbox_set_mcp claude-code devtools stdio devtools-mcp@latest
agent_mcp_invalidate
out=$(mcp_report_variants 2>&1)
assert_absent "agreement is not a split" "$out" "started differently"
assert_absent "and matching the row exactly says nothing" "$out" "started another way"

# Agents that disagree give nothing to follow, so the row stands.
sandbox_set_mcp codex devtools stdio devtools-mcp@0.9.0
sandbox_del_mcp opencode devtools
agent_mcp_invalidate
assert_eq "a disagreement falls back to the manifest" \
  "$(mcp_host_target devtools stdio 'devtools-mcp@latest' claude-code,codex,opencode)" \
  "devtools-mcp@latest"
assert_eq "a remote row is never inferred from the host" \
  "$(mcp_host_target docs http 'https://docs.example/mcp' claude-code,opencode)" \
  "https://docs.example/mcp"
sandbox_set_mcp codex devtools stdio /opt/homebrew/bin/devtools-mcp
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate

# A different package under the declared name is still the collision.
sandbox_set_mcp claude-code devtools stdio /opt/homebrew/bin/impostor-mcp
agent_mcp_invalidate
out=$( { verify_mcp; } 2>&1 )
assert_contains "a different package is rejected" "$out" "'devtools' in claude-code points elsewhere"
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
assert_eq "and repaired to what the rest of the host runs" \
  "$(agent_mcp_target claude-code devtools)" "$(printf 'stdio\tdevtools-mcp@latest\ttrue')"

# --- a second name for a declared endpoint ---
sandbox_set_mcp claude-code docs-alias remote https://docs.example/mcp
agent_mcp_invalidate
assert_eq "the duplicate is found" "$(mcp_duplicates claude-code)" \
  "$(printf 'docs-alias\thttps://docs.example/mcp\tdocs')"
out=$(mcp_report_undeclared 2>&1)
assert_contains "it is called out, not just listed" "$out" "is a second name for"
assert_absent   "and not listed twice" "$out" "'docs-alias' configured but not declared"

PRUNE_DUPLICATE_MCP="" mcp_prune_duplicates >/dev/null 2>&1
agent_mcp_invalidate
assert_contains "nothing is removed without the flag" "$(agent_mcp_names claude-code)" "docs-alias"

out=$(PRUNE_DUPLICATE_MCP=1 mcp_prune_duplicates 2>&1)
assert_contains "with the flag it is removed" "$out" "removing 'docs-alias'"
agent_mcp_invalidate
assert_absent   "the duplicate is gone"          "$(agent_mcp_names claude-code)" "docs-alias"
assert_contains "the row it duplicated survives" "$(agent_mcp_names claude-code)" "docs"

# A same-endpoint entry in an agent outside the declaration is independent.
sandbox_set_mcp github-copilot standalone-docs remote https://docs.example/mcp
agent_mcp_invalidate
PRUNE_DUPLICATE_MCP=1 mcp_prune_duplicates >/dev/null 2>&1
agent_mcp_invalidate
assert_contains "pruning preserves an endpoint used outside the declaration" \
  "$(agent_mcp_names github-copilot)" standalone-docs
sandbox_del_mcp github-copilot standalone-docs
agent_mcp_invalidate

# Native removal uses an exact name.
sandbox_set_mcp claude-code doc remote https://docs.example/mcp
agent_mcp_invalidate
out=$(PRUNE_DUPLICATE_MCP=1 mcp_prune_duplicates 2>&1)
assert_contains "a duplicate with a shorter name is removed" "$out" "removing 'doc'"
agent_mcp_invalidate
assert_contains "the declared server survives exact-name removal" \
  "$(agent_mcp_names claude-code)" "docs"
assert_eq "only the duplicate is removed" \
  "$(agent_mcp_names claude-code | grep -cxF doc || true)" "0"

sandbox_set_mcp opencode docs-alias remote https://docs.example/mcp
agent_mcp_invalidate
out=$(PRUNE_DUPLICATE_MCP=1 mcp_prune_duplicates 2>&1)
assert_contains "OpenCode's missing native removal is reported" "$out" "no native MCP remove command"
agent_mcp_invalidate
assert_contains "the unsupported removal preserves configuration" \
  "$(agent_mcp_names opencode)" "docs-alias"
sandbox_del_mcp opencode docs-alias

# Plugins: install what is listed, report what is not, never uninstall.
out=$(plugins_converge 2>&1)
assert_contains "registers the marketplace" "$out" "registering marketplace widgets"
assert_contains "installs the plugin" "$out" "installing plugin widget@widgets"
out=$(plugins_converge 2>&1)
assert_eq "plugins converge is idempotent" "$(grep -c '^~' <<< "$out")" "0"
out=$(UPDATE_SKILLS=1 plugins_converge 2>&1)
assert_contains "updating refreshes the marketplace" "$out" "refreshing marketplace widgets"
assert_contains "updating refreshes the installed plugin" "$out" "updating plugin widget@widgets"
assert_contains "plugin updates use user scope" "$(cat "$SANDBOX/calls/claude")" "plugin update widget@widgets --scope user"
out=$(CLAUDE_STUB_FAIL_UPDATE=1 "$REPO_DIR/setup.sh" agents --only plugins --update 2>&1); status=$?
assert_eq "a failed marketplace update exits nonzero" "$status" "1"
assert_contains "a failed marketplace update is reported" "$out" "could not update marketplace widgets"

sandbox_add_plugin 'bloat@somewhere'
out=$(plugins_report_undeclared 2>&1)
assert_contains "reports the undeclared plugin" "$out" "'bloat@somewhere' installed but not declared"
assert_contains "undeclared plugin is not uninstalled" "$(claude_installed_plugins)" "bloat@somewhere"
# Plugins Claude Code ships or syncs from the account are not user configuration.
sandbox_add_plugin 'shipped@builtin'
sandbox_add_plugin "$(printf 'account@synced\tsynced')"
out=$(plugins_report_undeclared 2>&1)
assert_absent "a builtin plugin is not reported" "$out" "'shipped@builtin'"
assert_absent "a synced plugin is not reported" "$out" "'account@synced'"
assert_contains "a user install still is" "$out" "'bloat@somewhere' installed but not declared"

out=$( { verify_mcp; verify_plugins; } 2>&1 )
assert_absent "verification finds no problems" "$out" "✗"

# A failed native config read must stop reconciliation before any writes.
saved_opencode_config="$OPENCODE_CONFIG"
export OPENCODE_CONFIG="$root/unavailable.json"
agent_mcp_invalidate
out=$(bash "$REPO_DIR/setup.sh" agents --only mcp 2>&1); status=$?
assert_eq "an unavailable effective config exits nonzero" "$status" "1"
assert_contains "the native config read failure is reported" "$out" \
  "cannot read effective agent configuration"
assert_absent "a failed read does not plan installations" "$out" "installing"
export OPENCODE_CONFIG="$saved_opencode_config"
agent_mcp_invalidate

# V2 reads nested servers and writes global scope through its native command.
export OPENCODE_STUB_V2=1
sandbox_set_mcp opencode docs remote https://WRONG.example/mcp
agent_mcp_invalidate
out=$(mcp_converge 2>&1)
assert_contains "V2 repairs an incorrect target" "$out" "installing docs into opencode"
assert_contains "V2 uses global scope" "$(cat "$SANDBOX/calls/opencode")" "mcp add docs --global --url https://docs.example/mcp"
agent_mcp_invalidate
assert_eq "V2 reads the repaired target" "$(agent_mcp_target opencode docs)" "$(printf 'remote\thttps://docs.example/mcp\ttrue')"
sed 's/"disabled": false/"disabled": true/' "$OPENCODE_CONFIG" > "$OPENCODE_CONFIG.new"
mv "$OPENCODE_CONFIG.new" "$OPENCODE_CONFIG"
agent_mcp_invalidate
out=$(verify_mcp 2>&1)
assert_contains "V2 detects disabled servers" "$out" "opencode → disabled"
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
out=$(verify_mcp 2>&1)
assert_absent "V2 verifies enabled servers after repair" "$out" "✗"
out=$(mcp_converge 2>&1)
assert_eq "V2 converges without further writes" "$(grep -c '^~' <<< "$out")" "0"

# Copilot uses its native user commands and carries enabled state in list output.
printf 'copilot-tools\tstdio\ttools-mcp@latest\tgithub-copilot\n' >> "$MANIFEST_DIR/mcp.tsv"
printf 'copilot-docs\thttp\thttps://docs.example/mcp\tgithub-copilot\n' >> "$MANIFEST_DIR/mcp.tsv"
agent_mcp_invalidate
out=$(mcp_converge 2>&1)
assert_contains "Copilot receives declared servers" "$out" "installing copilot-tools into github-copilot"
agent_mcp_invalidate
assert_eq "Copilot reads back stdio targets" "$(agent_mcp_target github-copilot copilot-tools)" "$(printf 'stdio\ttools-mcp@latest\ttrue')"
sandbox_set_mcp github-copilot copilot-docs remote https://wrong.example/mcp
agent_mcp_invalidate
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
assert_eq "Copilot replaces existing names natively" "$(agent_mcp_target github-copilot copilot-docs)" "$(printf 'remote\thttps://docs.example/mcp\ttrue')"
# Disabled state survives remove and add, as in Copilot; only enable clears it.
printf 'copilot-docs\n' >> "$SANDBOX/state/disabled-github-copilot"
"$SANDBOX/bin/sandbox-render"
agent_mcp_invalidate
out=$(verify_mcp 2>&1)
assert_contains "Copilot disabled state is detected" "$out" "github-copilot → disabled"
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
out=$(verify_mcp 2>&1)
assert_absent "Copilot enables repaired servers" "$out" "✗"
sandbox_set_mcp github-copilot alias remote https://docs.example/mcp
agent_mcp_invalidate
PRUNE_DUPLICATE_MCP=1 mcp_prune_duplicates >/dev/null 2>&1
agent_mcp_invalidate
assert_absent "Copilot duplicate removal uses the exact name" "$(agent_mcp_names github-copilot)" alias
mv "$root/bin/copilot" "$root/bin/copilot.disabled"
test_bash=$(command -v bash)
out=$(PATH="$root/bin:${test_bash%/*}:/usr/bin:/bin" "$REPO_DIR/setup.sh" agents --only mcp 2>&1); status=$?
assert_eq "Copilot targets are optional when the CLI is absent" "$status" 0
mv "$root/bin/copilot.disabled" "$root/bin/copilot"

# --- * names every installed agent; Antigravity uses agy's own commands ---
printf 'every\thttp\thttps://every.example/mcp\t*\n' > "$MANIFEST_DIR/mcp.tsv"
agent_mcp_invalidate
out=$(mcp_converge 2>&1)
assert_contains "* installs into every installed agent" "$out" \
  "installing every into claude-code,codex,opencode,github-copilot,antigravity"
assert_contains "agy adds a remote server by type" "$(cat "$SANDBOX/calls/antigravity")" "mcp add --type http every https://every.example/mcp"
assert_contains "agy's file is read back from serverUrl" \
  "$(agent_mcp_target antigravity every)" "$(printf 'remote\thttps://every.example/mcp\ttrue')"
out=$(mcp_converge 2>&1)
assert_eq "a converged * row writes nothing" "$(grep -c '^~' <<< "$out")" "0"

printf 'every\n' > "$SANDBOX/state/disabled-antigravity"
"$SANDBOX/bin/sandbox-render"
agent_mcp_invalidate
out=$(verify_mcp 2>&1)
assert_contains "agy's disabled flag is read" "$out" "antigravity → disabled"
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
out=$(verify_mcp 2>&1)
assert_absent "agy re-enables the server" "$out" "✗"

# agy escapes & < > in its JSON; the address it holds is still the declared one.
printf 'query\thttp\thttps://query.example/mcp?a=1&b=<2>\tantigravity\n' > "$MANIFEST_DIR/mcp.tsv"
agent_mcp_invalidate
mcp_converge >/dev/null 2>&1
assert_contains "agy's file holds the escaped address" "$(cat "$HOME/.gemini/config/mcp_config.json")" 'a=1\u0026b=\u003c2\u003e'
agent_mcp_invalidate
out=$( { mcp_converge; verify_mcp; } 2>&1)
assert_eq "an escaped address converges" "$(grep -c '^~' <<< "$out")" "0"
assert_absent "and verifies" "$out" "✗"

printf 'every\thttp\thttps://every.example/mcp\t*\n' > "$MANIFEST_DIR/mcp.tsv"
printf 'legacy\tsse\thttps://legacy.example/sse\t*\n' >> "$MANIFEST_DIR/mcp.tsv"
agent_mcp_invalidate
out=$(mcp_converge 2>&1)
assert_contains "* leaves out the agents with no SSE client" "$out" \
  "installing legacy into claude-code,opencode,github-copilot"

mv "$root/bin/agy" "$root/bin/agy.disabled"
agent_mcp_invalidate
out=$(PATH="$root/bin:${test_bash%/*}:/usr/bin:/bin"; agents_detect; mcp_converge 2>&1)
assert_absent "without agy, * does not name Antigravity" "$out" "antigravity"
mv "$root/bin/agy.disabled" "$root/bin/agy"

# --- declared arguments are part of the target ---
printf 'quiet\tstdio\tquiet-mcp@latest --no-usage-statistics\tclaude-code,antigravity\n' > "$MANIFEST_DIR/mcp.tsv"
agent_mcp_invalidate
mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
assert_eq "declared arguments reach the command" \
  "$(agent_mcp_command antigravity quiet | tr '\t' ' ')" "npx -y quiet-mcp@latest --no-usage-statistics"
sandbox_set_mcp claude-code quiet stdio quiet-mcp@latest
agent_mcp_invalidate
out=$(verify_mcp 2>&1)
assert_contains "an entry without the declared arguments is wrong" "$out" "claude-code → arguments ''"
out=$(mcp_converge 2>&1)
assert_contains "and is reinstalled as declared" "$out" "installing quiet into claude-code"
agent_mcp_invalidate
assert_eq "with the declared arguments" \
  "$(agent_mcp_command claude-code quiet | tr '\t' ' ')" "npx -y quiet-mcp@latest --no-usage-statistics"
out=$(mcp_converge 2>&1)
assert_eq "and then converges" "$(grep -c '^~' <<< "$out")" "0"

printf 'playwright\tstdio\t@playwright/mcp@latest\tclaude-code,codex,opencode\n' > "$MANIFEST_DIR/mcp.tsv"
sandbox_set_mcp codex playwright stdio '@playwright/mcp@latest'
claude mcp add --scope user --transport stdio playwright -- npx -y @playwright/mcp@latest --isolated >/dev/null
agent_mcp_invalidate
MCP_HEADLESS=1 mcp_converge >/dev/null 2>&1
agent_mcp_invalidate
for agent in codex opencode; do
  assert_eq "$agent uses sandboxed headless Playwright" \
    "$(mcp_command_args "$(agent_mcp_command "$agent" playwright)")" '--headless --sandbox'
done
assert_eq "the existing Claude arguments are kept" \
  "$(mcp_command_args "$(agent_mcp_command claude-code playwright)")" --isolated
out=$(MCP_HEADLESS=0 mcp_converge 2>&1)
assert_eq "a workstation sync preserves existing Playwright arguments" "$(grep -c '^~' <<< "$out")" "0"
codex mcp add playwright -- npx -y @playwright/mcp@0.0.86 >/dev/null
agent_mcp_invalidate
out=$(MCP_HEADLESS=1 mcp_converge 2>&1)
assert_eq "headless setup preserves an explicitly versioned invocation" "$(grep -c '^~' <<< "$out")" "0"

test_summary
