#!/usr/bin/env bash
# Desktop notification for Claude Code hooks (Notification, and Stop via turn-timer.sh).
# Usage: notify.sh <completed|waiting> [body]   (hook JSON on stdin)
#
# Inside tmux on macOS the notification is clickable (terminal-notifier):
# tmux-jump.sh focuses Ghostty and switches to the pane. The click runs with
# launchd's minimal PATH, so the hook's PATH is passed along.
#
# On machines without terminal-notifier (e.g. Raspberry Pis), or outside tmux
# where hooks have no controlling tty, the OSC 777 sequence is written to a
# terminal that supports it (e.g. Ghostty over SSH) for a native notification;
# otherwise tmux display-message is used as a last resort.

event="${1:-completed}"
input=$(cat)

project=$(basename "$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)")
ntype=$(jq -r '.notification_type // empty' <<<"$input" 2>/dev/null)
if [ -n "$2" ]; then
  body=$2
elif [ "$ntype" = idle_prompt ]; then
  body="Idle, ready for the next prompt"
elif [ "$event" = "waiting" ]; then
  body=$(jq -r '.message // "Waiting for input"' <<<"$input" 2>/dev/null)
else
  body="Finished"
fi
title="Claude Code${project:+ · $project}"

emit_osc777() {  # $1 title, $2 body — write to the parent's tty if writable
  local title body tty
  title=${1//[;$'\a'$'\e']/ }  # strip chars that would terminate the escape sequence
  body=${2//[;$'\a'$'\e']/ }
  tty=$(ps -o tty= -p "$PPID" 2>/dev/null | tr -d ' ')
  if [ -n "$tty" ] && [ "$tty" != "??" ] && [ -w "/dev/$tty" ]; then
    printf '\033]777;notify;%s;%s\007' "$title" "$body" >"/dev/$tty"
    return 0
  fi
  return 1
}

if [ -n "$ZELLIJ_PANE_ID" ]; then
  zellij pipe --name "zellij-attention::$event::$ZELLIJ_PANE_ID"
elif [ -n "$TMUX_PANE" ] && command -v terminal-notifier >/dev/null 2>&1; then
  # idle_prompt only: skip when the pane is already in view (active pane of the
  # active window, and a client on its session has terminal focus).
  if [ "$ntype" = idle_prompt ]; then
    IFS=$'\t' read -r active sid < <(tmux display -p -t "$TMUX_PANE" '#{pane_active}#{window_active}	#{session_id}' 2>/dev/null)
    if [ "$active" = 11 ] && tmux list-clients -t "$sid" -F '#{client_flags}' 2>/dev/null | grep -qw focused; then
      exit 0
    fi
  fi
  # Title: "session › window". Subtitle: the pane title, which Claude Code sets
  # to a summary of the conversation (tmux defaults it to the hostname).
  IFS=$'\t' read -r where topic < <(tmux display -p -t "$TMUX_PANE" '#S › #W	#{pane_title}' 2>/dev/null)
  topic=$(sed -E 's/^[^[:alnum:]]+//' <<<"$topic")  # drop Claude's status glyph (✳, spinner)
  [ "$topic" = "$(hostname)" ] && topic=
  args=(-title "Claude Code${where:+ · $where}" -message "$body")
  [ -n "$topic" ] && args+=(-subtitle "$topic")
  terminal-notifier "${args[@]}" \
    -group "claude-$TMUX_PANE" \
    -execute "PATH='$PATH' $HOME/.claude/hooks/tmux-jump.sh $TMUX_PANE" >/dev/null 2>&1
else
  # No terminal-notifier (Linux/Pi) or not in tmux: try OSC 777 first, then
  # fall back to a tmux message if we're inside tmux without a usable tty.
  if ! emit_osc777 "$title" "$body" && [ -n "$TMUX_PANE" ]; then
    tmux display-message -d 4000 "Claude Code${project:+ · $project} — $body" 2>/dev/null
  fi
fi
exit 0
