#!/usr/bin/env bash
set -euo pipefail

TEST_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/terminal-ux-test.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT

fail_test() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

# Nano must preserve literal tabs globally: Make recipes depend on byte 0x09.
if grep -qE '^[[:space:]]*set[[:space:]]+tabstospaces([[:space:]]|$)' \
    "$TEST_ROOT/dotfiles/nanorc"; then
  fail_test 'nanorc globally converts tabs to spaces'
fi
if grep -qE '^[[:space:]]*include[[:space:]]+"?/usr/share/nano/' \
    "$TEST_ROOT/dotfiles/nanorc"; then
  fail_test 'nanorc hard-codes Ubuntu syntax paths and is not portable to Homebrew'
fi

# Ubuntu's /etc/ssh/ssh_config enables GSSAPI and ssh reads it after the user's
# file, first value winning; the shipped Host * has to decide it first.
if command -v ssh >/dev/null 2>&1; then
  cp "$TEST_ROOT/dotfiles/ssh/config" "$TEST_TMP/shipped-ssh-config"
  chmod 0600 "$TEST_TMP/shipped-ssh-config"
  printf '%s\n' "Include \"$TEST_TMP/shipped-ssh-config\"" 'Host *' \
    '    GSSAPIAuthentication yes' > "$TEST_TMP/ssh-with-ubuntu-default"
  [[ "$(ssh -G -F "$TEST_TMP/ssh-with-ubuntu-default" example.invalid 2>/dev/null \
        | awk '$1 == "gssapiauthentication" { print $2 }')" == no ]] \
    || fail_test 'shipped ssh config leaves Ubuntu GSSAPI authentication on'
  ssh -G -F "$TEST_TMP/shipped-ssh-config" example.invalid 2>/dev/null \
    | awk '$1 == "setenv" { for (i = 2; i <= NF; i++) if ($i == "TERM=xterm-256color") found = 1 }
           END { exit !found }' \
    || fail_test 'plain SSH does not negotiate a portable terminal type'
fi

# Writes are deliberate; reads remain confirmation-gated to protect clipboard
# secrets from local and remote programs.
clipboard_line=$(grep -E '^[[:space:]]*clipboard_control[[:space:]]' \
  "$TEST_ROOT/dotfiles/config/kitty/kitty.conf" || true)
for capability in write-clipboard write-primary read-clipboard-ask read-primary-ask; do
  [[ " $clipboard_line " == *" $capability "* ]] \
    || fail_test "kitty clipboard policy lacks $capability"
done
if [[ " $clipboard_line " == *' read-clipboard '* \
    || " $clipboard_line " == *' read-primary '* ]]; then
  fail_test 'kitty allows silent clipboard reads'
fi

# Kitty is installed as a desktop application, but terminal selection belongs
# to the active desktop and the user. The exact setup-owned preference is
# cleared; a user-authored list remains untouched.
(
  HOME="$TEST_TMP/terminal-preference-home"
  export HOME
  mkdir -p "$HOME/.config"
  # shellcheck disable=SC1091
  . "$TEST_ROOT/lib/log.sh"
  # shellcheck disable=SC1091
  . "$TEST_ROOT/scripts/stage_fonts_terminal.sh"

  printf 'kitty.desktop\n' > "$HOME/.config/xdg-terminals.list"
  clear_setup_terminal_preference >/dev/null
  [[ ! -e "$HOME/.config/xdg-terminals.list" ]] \
    || fail_test 'setup-owned Kitty default terminal preference was retained'

  printf 'org.gnome.Ptyxis.desktop\nkitty.desktop\n' > "$HOME/.config/xdg-terminals.list"
  clear_setup_terminal_preference >/dev/null
  grep -Fxq 'org.gnome.Ptyxis.desktop' "$HOME/.config/xdg-terminals.list" \
    || fail_test 'user-owned terminal preference was changed'
) || exit 1

# Ctrl+Shift+P belongs to terminal applications and coding agents; do not
# intercept it at the emulator layer.
if grep -qE '^[[:space:]]*map[[:space:]]+ctrl\+shift\+p([[:space:]>]|$)' \
    "$TEST_ROOT/dotfiles/config/kitty/platform-linux.conf"; then
  fail_test 'Linux kitty keymap intercepts Ctrl+Shift+P'
fi
grep -qE '^[[:space:]]*map[[:space:]]+ctrl\+shift\+f3[[:space:]]+command_palette' \
  "$TEST_ROOT/dotfiles/config/kitty/platform-linux.conf" \
  || fail_test 'Linux kitty keymap lacks the non-conflicting command-palette binding'

# macOS zsh keeps directory jumping available.
grep -Fq 'zoxide init zsh' "$TEST_ROOT/dotfiles/zshrc" \
  || fail_test 'zsh does not initialize zoxide'

# Plain ssh stays unwrapped; OpenSSH config owns its terminal negotiation.
for shell_rc in bashrc zshrc; do
  if grep -qE '^[[:space:]]*function[[:space:]]+ssh\(' \
      "$TEST_ROOT/dotfiles/$shell_rc"; then
    fail_test "$shell_rc overrides the standard ssh command"
  fi
  grep -Fq 'TERM=xterm-256color command ssh -S none "$@"' \
    "$TEST_ROOT/dotfiles/$shell_rc" \
    || fail_test "$shell_rc compatibility SSH helper is missing"
  # Terminal.app and VTE move the cursor to the last saved position (top-left
  # when none) for ?1049l on the normal screen; a preceding \e7 makes it a no-op.
  bare=$(grep -o '\\e\[?1049l' "$TEST_ROOT/dotfiles/$shell_rc" | wc -l)
  saved=$(grep -o '\\e7\\e\[?1049l' "$TEST_ROOT/dotfiles/$shell_rc" | wc -l)
  [[ "$bare" -gt 0 && "$bare" == "$saved" ]] \
    || fail_test "$shell_rc leaves the alternate screen without saving the cursor first"
done

# A second source in the same Bash process must not duplicate PROMPT_COMMAND.
mkdir -p "$TEST_TMP/home"
cp "$TEST_ROOT/dotfiles/bashrc" "$TEST_TMP/home/.bashrc"
# An interactive SSH shell must start without a graphical environment and keep
# the agent socket supplied by sshd.
# shellcheck disable=SC2016 # expansion belongs to the child Bash process
ssh_agent_value=$(env -i HOME="$TEST_TMP/home" USER=test HOSTNAME=remote \
    TERM=xterm-256color PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    SSH_CONNECTION='192.0.2.10 50000 192.0.2.20 22' \
    SSH_CLIENT='192.0.2.10 50000 22' SSH_TTY=/dev/pts/1 \
    SSH_AUTH_SOCK=/tmp/ssh-forwarded-agent \
    /bin/bash --noprofile --rcfile "$TEST_TMP/home/.bashrc" -ic \
      'printf "%s" "$SSH_AUTH_SOCK"' 2>/dev/null)
[[ "$ssh_agent_value" == /tmp/ssh-forwarded-agent ]] \
  || fail_test 'headless interactive SSH startup changed the sshd agent socket'

# shellcheck disable=SC2016 # expansions belong to the child Bash process
if ! env -i HOME="$TEST_TMP/home" USER=test TERM=dumb \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/bash --noprofile --rcfile "$TEST_TMP/home/.bashrc" -ic '
      before=$(declare -p PROMPT_COMMAND 2>/dev/null || true)
      . "$HOME/.bashrc"
      after=$(declare -p PROMPT_COMMAND 2>/dev/null || true)
      [[ "$before" == "$after" ]] || exit 1
    ' >/dev/null 2>&1; then
  fail_test 're-sourcing bashrc changes PROMPT_COMMAND'
fi

# Ubuntu login shells reach ~/.bashrc with PROMPT_COMMAND already an array
# (systemd's 80-systemd-osc-context.sh, VTE's vte-2.91.sh); a scalar is the
# older convention. The signal hook must be installed either way.
for preset in 'PROMPT_COMMAND=(__vte_osc7)' 'PROMPT_COMMAND=__vte_prompt_command'; do
  printf '%s\n. "$HOME/.bashrc"\n' "$preset" > "$TEST_TMP/home/preset-rc"
  # shellcheck disable=SC2016 # expansion belongs to the child Bash process
  hooks=$(env -i HOME="$TEST_TMP/home" USER=test TERM=dumb \
      PATH=/usr/bin:/bin:/usr/sbin:/sbin \
      /bin/bash --noprofile --rcfile "$TEST_TMP/home/preset-rc" -ic \
        'printf "%s\n" "${PROMPT_COMMAND[@]}"' 2>/dev/null) || hooks=""
  # Bash 5 keeps an array element per hook; older bash joins them in one string.
  grep -Eq '(^|[; ])__restore_term(;|$)' <<< "$hooks" \
    || fail_test "bashrc did not install its signal hook after: $preset"
done

# `ds` uses its own SSH connection and requests a terminal for zmx.
stub_bin="$TEST_TMP/stub-bin"
mkdir -p "$stub_bin"
for stub in ssh kitten; do
  printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" > "%s/ds-argv"\n' "$stub" "$TEST_TMP" \
    > "$stub_bin/$stub"
  chmod +x "$stub_bin/$stub"
done
for kitty_window in '' 7; do
  rm -f "$TEST_TMP/ds-argv"
  env -i HOME="$TEST_TMP/home" USER=test TERM=dumb KITTY_WINDOW_ID="$kitty_window" \
      PATH="$stub_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      /bin/bash --noprofile --rcfile "$TEST_TMP/home/.bashrc" -ic 'ds devhost' \
      >/dev/null 2>&1 || true
  expected='ssh -S none -t -- devhost zmx attach main'
  [[ "$(cat "$TEST_TMP/ds-argv" 2>/dev/null)" == "$expected" ]] \
    || fail_test "ds did not run: $expected"
done
# An fzf older than 0.48 (Ubuntu 22.04 ships 0.29) has no --bash and rejects
# the shipped colour names; a remote host carrying these dotfiles must start
# silently with fzf's defaults, while a current fzf gets the options.
# Each stub lives in its home's ~/.local/bin, which ~/.bashrc puts ahead of
# Homebrew, so no installed fzf answers instead.
for fzf_case in old new; do
  fzf_home="$TEST_TMP/$fzf_case-fzf-home"
  mkdir -p "$fzf_home/.local/bin"
  cp "$TEST_TMP/home/.bashrc" "$fzf_home/.bashrc"
  if [[ "$fzf_case" == old ]]; then
    cat > "$fzf_home/.local/bin/fzf" <<'STUB'
#!/bin/sh
case "$FZF_DEFAULT_OPTS" in
  *selected-bg*) echo 'invalid color specification: selected-bg:#45475a' >&2; exit 2 ;;
esac
[ "$1" = --bash ] && { echo 'unknown option: --bash' >&2; exit 2; }
exit 0
STUB
  else
    printf '#!/bin/sh\n[ "$1" = --bash ] && echo "true"\nexit 0\n' > "$fzf_home/.local/bin/fzf"
  fi
  chmod +x "$fzf_home/.local/bin/fzf"
  # shellcheck disable=SC2016 # expansion belongs to the child Bash process
  fzf_opts=$(env -i HOME="$fzf_home" USER=test TERM=dumb \
      PATH=/usr/bin:/bin:/usr/sbin:/sbin \
      /bin/bash --noprofile --rcfile "$fzf_home/.bashrc" -ic \
        'printf "%s" "${FZF_DEFAULT_OPTS:-}"' 2> "$TEST_TMP/fzf.err") || fzf_opts=""
  if grep -q 'invalid color specification' "$TEST_TMP/fzf.err"; then
    fail_test "bashrc startup with the $fzf_case fzf printed a colour error"
  fi
  case "$fzf_case:$fzf_opts" in
    old:) ;;
    new:*selected-bg*) ;;
    *) fail_test "bashrc applied fzf options incorrectly for the $fzf_case fzf" ;;
  esac
done

# The interactive helpers bypass a shared connection whose link may have died.
for helper in s ks; do
  rm -f "$TEST_TMP/ds-argv"
  env -i HOME="$TEST_TMP/home" USER=test TERM=dumb KITTY_WINDOW_ID= \
      PATH="$stub_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      /bin/bash --noprofile --rcfile "$TEST_TMP/home/.bashrc" -ic "$helper devhost" \
      >/dev/null 2>&1 || true
  [[ "$(cat "$TEST_TMP/ds-argv" 2>/dev/null)" == 'ssh -S none devhost' ]] \
    || fail_test "$helper did not bypass the shared SSH connection"
done
rm -f "$TEST_TMP/ds-argv"
env -i HOME="$TEST_TMP/home" USER=test TERM=dumb \
    PATH="$stub_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    /bin/bash --noprofile --rcfile "$TEST_TMP/home/.bashrc" -ic 'ds devhost work' \
    >/dev/null 2>&1 || true
[[ "$(cat "$TEST_TMP/ds-argv")" == 'ssh -S none -t -- devhost zmx attach work' ]] \
  || fail_test 'ds did not pass a named zmx session'
rm -f "$TEST_TMP/ds-argv"
env -i HOME="$TEST_TMP/home" USER=test TERM=dumb \
    PATH="$stub_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    /bin/bash --noprofile --rcfile "$TEST_TMP/home/.bashrc" -ic 'ds devhost "bad;name"' \
    >/dev/null 2>&1 || true
[[ ! -e "$TEST_TMP/ds-argv" ]] || fail_test 'ds accepted an unsafe session name'

if [[ -x /bin/zsh ]]; then
  cp "$TEST_ROOT/dotfiles/zshenv" "$TEST_TMP/home/.zshenv"
  cp "$TEST_ROOT/dotfiles/zshrc" "$TEST_TMP/home/.zshrc"
  printf '#!/bin/sh\nexit 255\n' > "$stub_bin/ssh"
  chmod +x "$stub_bin/ssh"
  for helper in ds ks s; do
    zsh_status=0
    env -i HOME="$TEST_TMP/home" USER=test TERM=dumb \
        PATH="$stub_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        /bin/zsh -dfc 'source "$HOME/.zshenv"; source "$HOME/.zshrc"; "$1" devhost' \
        zsh "$helper" >"$TEST_TMP/zsh-$helper.log" 2>&1 || zsh_status=$?
    [[ "$zsh_status" == 255 ]] \
      || fail_test "zsh $helper did not preserve the SSH exit status"
  done
fi

# Postflight must reject an old helper retained by a customized shell file.
# shellcheck disable=SC1091
. "$TEST_ROOT/lib/log.sh"
# shellcheck disable=SC1091
. "$TEST_ROOT/scripts/stage_postflight.sh"
original_home=$HOME
HOME="$TEST_TMP/home"
OS_KIND=linux
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
postflight_durable_ssh >/dev/null 2>&1
[[ "$POSTFLIGHT_FAILURES" == 0 && "$POSTFLIGHT_PASSES" == 1 ]] \
  || fail_test 'postflight rejected the zmx helper'
cp "$TEST_TMP/home/.bashrc" "$TEST_TMP/current-bashrc"
printf '\nfunction ds() { command ssh "$1" tmux attach; }\n' >> "$TEST_TMP/home/.bashrc"
POSTFLIGHT_PASSES=0 POSTFLIGHT_FAILURES=0
postflight_durable_ssh >/dev/null 2>&1
[[ "$POSTFLIGHT_FAILURES" == 1 ]] \
  || fail_test 'postflight accepted a retained tmux helper'
mv "$TEST_TMP/current-bashrc" "$TEST_TMP/home/.bashrc"
HOME=$original_home

# A broken SSH link exits 255 rather than with a signal. Every helper must
# leave the alternate screen and disable remote mouse reporting before the
# local prompt accepts input again.
if command -v script >/dev/null 2>&1 \
    && script --version 2>/dev/null | grep -q util-linux; then
  cat > "$stub_bin/ssh" <<'STUB'
#!/bin/sh
printf '\033[?1049h\033[?1000h\033[?1006h'
exit 255
STUB
  chmod +x "$stub_bin/ssh"
  for helper in ds ks s; do
    script -qfec "env -i HOME='$TEST_TMP/home' USER=test TERM=xterm-256color PATH='$stub_bin:/usr/bin:/bin' /bin/bash --noprofile --rcfile '$TEST_TMP/home/.bashrc' -ic '$helper devhost'" \
      "$TEST_TMP/$helper-drop.log" >/dev/null 2>&1 || true
    LC_ALL=C grep -aFq $'\e7\e[?1049l' "$TEST_TMP/$helper-drop.log" \
      || fail_test "$helper did not leave the alternate screen after a dropped connection"
    LC_ALL=C grep -aFq $'\e[?1000l' "$TEST_TMP/$helper-drop.log" \
      || fail_test "$helper left mouse reporting enabled after a dropped connection"
    LC_ALL=C grep -aFq $'\e[<u' "$TEST_TMP/$helper-drop.log" \
      || fail_test "$helper left the Kitty keyboard mode enabled after a dropped connection"
  done

  # A signal-killed program is followed by the reset at the next prompt, in a
  # shell that started with Ubuntu's login-time PROMPT_COMMAND array.
  printf 'PROMPT_COMMAND=(__vte_osc7)\n__vte_osc7() { :; }\n. "$HOME/.bashrc"\n' \
    > "$TEST_TMP/home/login-rc"
  printf '%s\n' 'sh -c "kill -INT \$\$"' 'exit' \
    | script -qfec "env -i HOME='$TEST_TMP/home' USER=test TERM=xterm-256color PATH='/usr/bin:/bin' /bin/bash --noprofile --rcfile '$TEST_TMP/home/login-rc' -i" \
      "$TEST_TMP/signal.log" >/dev/null 2>&1 || true
  LC_ALL=C grep -aFq $'\e7\e[?1049l\e[?1000l' "$TEST_TMP/signal.log" \
    || fail_test 'a login-style shell did not reset the terminal after a signal-killed program'

  # zoxide 0.4 (Ubuntu 22.04) prepends a hook that returns 0; the signal check
  # must still see the killed program's status.
  zoxide_home="$TEST_TMP/old-zoxide-home"
  mkdir -p "$zoxide_home/.local/bin"
  cp "$TEST_TMP/home/.bashrc" "$TEST_TMP/home/login-rc" "$zoxide_home/"
  cat > "$zoxide_home/.local/bin/zoxide" <<'STUB'
#!/bin/sh
[ "$1" = init ] || exit 0
cat <<'INIT'
_zoxide_hook() { _ZO_PWD=$PWD; true; }
PROMPT_COMMAND="_zoxide_hook;${PROMPT_COMMAND#;}"
INIT
STUB
  chmod +x "$zoxide_home/.local/bin/zoxide"
  printf '%s\n' 'sh -c "kill -INT \$\$"' 'exit' \
    | script -qfec "env -i HOME='$zoxide_home' USER=test TERM=xterm-256color PATH='/usr/bin:/bin' /bin/bash --noprofile --rcfile '$zoxide_home/login-rc' -i" \
      "$TEST_TMP/old-zoxide.log" >/dev/null 2>&1 || true
  LC_ALL=C grep -aFq $'\e7\e[?1049l\e[?1000l' "$TEST_TMP/old-zoxide.log" \
    || fail_test 'a prompt hook that resets $? hid a signal-killed program'
fi

# A forwarded locale this host lacks becomes C.UTF-8 in every bash, as Ubuntu's
# own profile script does for login shells, so startup prints no setlocale
# warnings.
if [[ -x /usr/bin/locale-check ]]; then
  # shellcheck disable=SC2016 # expansion belongs to the child Bash process
  locale_value=$(env -i HOME="$TEST_TMP/home" USER=test TERM=dumb \
      LANG=en_ZZ.UTF-8 PATH=/usr/bin:/bin:/usr/sbin:/sbin \
      /bin/bash --noprofile --rcfile "$TEST_TMP/home/.bashrc" -ic 'printf "%s" "$LANG"' \
      2> "$TEST_TMP/locale.err") || locale_value=""
  [[ "$locale_value" == C.UTF-8 ]] \
    || fail_test "bashrc kept a locale this host lacks: ${locale_value:-<empty>}"
  if grep -q setlocale "$TEST_TMP/locale.err"; then
    fail_test 'bashrc startup printed setlocale warnings for a missing locale'
  fi
fi

# ── GNOME terminal: share behaviour, never appearance ──────────────────────
# Ptyxis keeps Ubuntu's palette and font on purpose. Looking different from
# kitty is how you tell at a glance which terminal a window belongs to, so a
# well-meant "make them match" change is a regression, not an improvement.
kitty_conf="$TEST_ROOT/dotfiles/config/kitty/kitty.conf"
stage_profile="$TEST_ROOT/scripts/stage_terminal_profile.sh"

# gsettings_converge takes its key on the continuation line, so the check is
# line-oriented over the stage with comments stripped — the rationale above the
# code names these keys, and naming them is not setting them.
stage_code=$(grep -vE '^[[:space:]]*#' "$stage_profile")
for appearance_key in palette font-name use-system-font cursor-blink-mode \
                      default-columns default-rows opacity bold-is-bright; do
  if grep -qE "^[[:space:]]*${appearance_key}[[:space:]]" <<< "$stage_code"; then
    fail_test "GNOME terminal stage sets $appearance_key; appearance must stay distinct from kitty"
  fi
done

# Behaviour, though, must not differ. Scrollback is read out of the kitty config
# rather than repeated here, so raising one and not the other fails this test.
kitty_scrollback=$(sed -n 's/^scrollback_lines[[:space:]]*\([0-9]*\)$/\1/p' "$kitty_conf")
[[ -n "$kitty_scrollback" ]] \
  || fail_test 'could not read kitty scrollback_lines to compare against'
grep -Fq "scrollback-lines $kitty_scrollback" "$stage_profile" \
  || fail_test "GNOME terminal scrollback does not match kitty's ($kitty_scrollback)"

# A login shell is the only kind that reads /etc/profile.d, which is where the
# STM32CubeCLT PATH correction lives. Without it a Ptyxis window silently gets
# the vendor cmake/make/ninja that system/profile.d exists to remove.
grep -Fq 'login-shell true' "$stage_profile" \
  || fail_test 'GNOME terminal does not start a login shell; /etc/profile.d would be skipped'

# Both bells: silencing only the audible one leaves every beep a window flash.
grep -qE '^enable_audio_bell[[:space:]]+no$' "$kitty_conf" \
  || fail_test 'kitty no longer disables the audio bell; the Ptyxis comparison is stale'
grep -qE '^visual_bell_duration[[:space:]]+0$' "$kitty_conf" \
  || fail_test 'kitty no longer disables the visual bell; the Ptyxis comparison is stale'
for bell_key in audible-bell visual-bell; do
  grep -Fq "$bell_key false" "$stage_profile" \
    || fail_test "GNOME terminal does not set $bell_key false; kitty silences both"
done

# ── The convergence rule: never overwrite a setting the user chose ─────────
# dconf reads empty for a key that has never been set, which is the GSettings
# equivalent of the pristine-default case in lib/config.sh.
(
  # shellcheck disable=SC2034 # read by the sourced stage, not by this file
  OS_KIND=linux
  # shellcheck disable=SC1091
  . "$TEST_ROOT/lib/log.sh"
  # shellcheck disable=SC1091
  . "$TEST_ROOT/lib/config.sh"
  # shellcheck disable=SC1090
  . "$stage_profile"

  DCONF_STATE="$TEST_TMP/dconf-state"
  : > "$DCONF_STATE"
  # shellcheck disable=SC2329 # called by gsettings_converge in the sourced stage
  dconf() {
    case "$1" in
      read) sed -n "s|^$2=||p" "$DCONF_STATE" | tail -n 1 ;;
      *) return 0 ;;
    esac
  }
  # shellcheck disable=SC2329 # called by gsettings_converge in the sourced stage
  gsettings() { return 0; }

  # Unset key -> the stage sets it.
  TERMINAL_PROFILE_SET_COUNT=0 TERMINAL_PROFILE_UNCHANGED_COUNT=0 TERMINAL_PROFILE_PRESERVED_COUNT=0
  gsettings_converge schema /path/ akey avalue "'avalue'" >/dev/null 2>&1
  [[ "$TERMINAL_PROFILE_SET_COUNT" == 1 ]] || fail_test 'stage did not set an unset terminal key'

  # Key already holding our value -> no write.
  printf "%s\n" "/path/akey='avalue'" > "$DCONF_STATE"
  TERMINAL_PROFILE_SET_COUNT=0 TERMINAL_PROFILE_UNCHANGED_COUNT=0 TERMINAL_PROFILE_PRESERVED_COUNT=0
  gsettings_converge schema /path/ akey avalue "'avalue'" >/dev/null 2>&1
  [[ "$TERMINAL_PROFILE_UNCHANGED_COUNT" == 1 && "$TERMINAL_PROFILE_SET_COUNT" == 0 ]] \
    || fail_test 'stage rewrote a terminal key that already held the right value'

  # Key holding something else -> the user chose it; preserve and report.
  printf "%s\n" "/path/akey='theirs'" > "$DCONF_STATE"
  TERMINAL_PROFILE_SET_COUNT=0 TERMINAL_PROFILE_UNCHANGED_COUNT=0 TERMINAL_PROFILE_PRESERVED_COUNT=0
  gsettings_converge schema /path/ akey avalue "'avalue'" >/dev/null 2>&1
  [[ "$TERMINAL_PROFILE_PRESERVED_COUNT" == 1 && "$TERMINAL_PROFILE_SET_COUNT" == 0 ]] \
    || fail_test 'stage overwrote a terminal setting the user had chosen'

  # ...unless CONFIG_ADOPT asks for setup's values.
  TERMINAL_PROFILE_SET_COUNT=0 TERMINAL_PROFILE_UNCHANGED_COUNT=0 TERMINAL_PROFILE_PRESERVED_COUNT=0
  CONFIG_ADOPT=all gsettings_converge schema /path/ akey avalue "'avalue'" >/dev/null 2>&1
  [[ "$TERMINAL_PROFILE_SET_COUNT" == 1 && "$TERMINAL_PROFILE_PRESERVED_COUNT" == 0 ]] \
    || fail_test 'CONFIG_ADOPT=all did not replace a terminal setting the user had chosen'
) || exit 1

printf 'terminal UX tests: ok\n'
