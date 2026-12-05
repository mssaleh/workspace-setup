---
name: workspace-tools
description: Available CLI and TUI tools include agent-browser, bat, bun, cf, chafa, delta, eza, fd, fzf, gh, jq, lazygit, markitdown, ncdu, pandoc, rclone, rg, rsync, rtk, ruff, shellcheck, terraform, uv, yazi, yq, zmx, zoxide. Also covers running sudo when the session has no terminal for its password prompt.
---

# Workspace tools

- `agent-browser` – drive a browser; `agent-browser skills get core` prints its workflow · Example:
  `agent-browser open localhost:3000 && agent-browser snapshot -i`
- `bat` – read highlighted lines · Example: `bat --paging=never --line-range :80 README.md`
- `bun` – run JavaScript tests · Example: `bun test`
- `cf` – discover Cloudflare CLI operations · Example: `cf cli search 'list workers scripts'`
- `chafa` – preview images in a terminal · Example: `chafa --size 40x20 logo.png`
- `delta` – highlight diffs · Example: `git diff --no-color | delta --paging=never`
- `eza` – show a directory tree · Example: `eza --tree --level=2 src`
- `fd` – find files by name or extension · Example: `fd -e ts . src`
- `fzf` – fuzzy match without opening the TUI · Example: `fd -t f | fzf --filter config`
- `gh` – query GitHub pull requests · Example: `gh pr list --json number,title`
- `jq` – extract JSON fields · Example: `jq -r '.name' package.json`
- `lazygit` – inspect and stage Git changes in a TUI · Example: `lazygit`
- `markitdown` – extract Markdown from documents · Example: `markitdown report.docx`
- `ncdu` – inspect disk usage in a read-only TUI · Example: `ncdu -r .`
- `pandoc` – convert between document formats · Example: `pandoc README.md -o readme.html`
- `rclone` – list files on a storage remote · Example: `rclone lsf remote:path`
- `rg` – search code by type · Example: `rg -n -t sh 'TODO'`
- `rsync` – preview a directory sync · Example: `rsync -avn source/ dest/`
- `rtk` – summarize verbose output for reading; run the original command when a parser needs exact output · Example:
  `rtk git status`
- `ruff` – lint Python · Example: `ruff check .`
- `shellcheck` – lint shell scripts · Example: `shellcheck setup.sh`
- `terraform` – preview infrastructure changes without prompting for unset variables · Example:
  `terraform plan -input=false`
- `uv` – run in a project's Python environment · Example: `uv run pytest`
- `yazi` – browse files in a TUI · Example: `yazi .`
- `yq` – extract YAML fields · Example: `yq '.services | keys' compose.yaml`
- `zmx` – list persistent terminal sessions · Example: `zmx list`
- `zoxide` – find frequently visited directories · Example: `zoxide query workspace-setup`

## Root commands without a terminal

When `sudo` needs a password and the session has no TTY ("a terminal is required"), start a new kitty window as a
background command and run the root step in it:

```sh
kitty --title "<purpose>" sh -c 'sudo <command>; s=$?; echo "exit status $s; press Enter to close"; read -r _'
```

- Read `$?` immediately after the root command, before anything else runs.
- For another host, use `ssh -t <host> sudo <command>` in place of `sudo <command>`.
- Without a graphical session, give the owner the command to run.
- The owner types the password; never type or store it.
- You cannot see the window, so verify the result from system state: package records, `systemctl` or `launchctl print`,
  or a log the command writes with `tee`.
- Combine several commands that need sudo or other authorization into one run: a multi-line command with `&& \` ending
  each line, a heredoc, or a script. Run it in one window, or give the owner the single command that runs it.
