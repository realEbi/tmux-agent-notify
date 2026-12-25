# Shared by notify and install. Source it; do not run it.
# Adapters source it too, so they work when a test loads one on its own. Load
# it once only: a second load would reset PANE_FILE under a running watcher.
[ -n "${TMUX_AGENT_NOTIFY_LIB-}" ] && return 0
TMUX_AGENT_NOTIFY_LIB=1
LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)

tmux_cmd() {
  if [ -n "${TMUX-}" ]; then tmux -S "${TMUX%%,*}" "$@"; else tmux "$@"; fi
}

load_adapter() {
  case $1 in '' | *[!abcdefghijklmnopqrstuvwxyz]*) return 1 ;; esac
  [ -f "$LIB_DIR/agents/$1.sh" ] || return 1
  . "$LIB_DIR/agents/$1.sh"
}

shell_quote() {
  local escaped=${1//\'/\'\\\'\'}
  printf "'%s'" "$escaped"
}

# True when the terminal that started the agent is the frontmost app.
terminal_is_front() {
  local bundle=${__CFBundleIdentifier-} front
  if [ -n "$bundle" ]; then
    front=$(osascript -e 'tell application "System Events" to get bundle identifier of first application process whose frontmost is true') || return 1
    [ "$front" = "$bundle" ]
    return
  fi
  front=$(osascript -e 'tell application "System Events" to get name of first application process whose frontmost is true') || return 1
  case "$front" in Terminal|iTerm2|Ghostty|WezTerm|kitty|Alacritty) return 0 ;; esac
  return 1
}

# True when the pane is on screen: active pane, active window, attached session.
pane_is_visible() {
  local out active window attached
  out=$(tmux_cmd display-message -p -t "$1" '#{pane_active} #{window_active} #{session_attached}') || return 1
  read -r active window attached <<<"$out"
  [ "$active" = 1 ] && [ "$window" = 1 ] && [ "${attached:-0}" -ge 1 ] 2>/dev/null
}

looking_at() { terminal_is_front && pane_is_visible "$1"; }

# Post a notification. Clicking it runs focus-pane. When terminal-notifier is
# missing or fails, osascript posts it instead, and a click cannot reach the pane.
notify() {
  local title=$1 body=$2 group=$3 pane=$4 socket= click
  [ -n "${TMUX-}" ] && socket=${TMUX%%,*}
  click="$(shell_quote "$LIB_DIR/focus-pane") $(shell_quote "${__CFBundleIdentifier-}") $(shell_quote "$socket") $(shell_quote "$pane")"
  terminal-notifier -title "$title" -message "$body" -sound Glass -group "$group" -execute "$click" ||
    osascript -e 'on run argv
  display notification (item 2 of argv) with title (item 1 of argv) sound name (item 3 of argv)
end run' -- "$title" "$body" Glass || true
}

# Print VALUE when it is a non-negative decimal, else DEFAULT.
number_or() {
  [[ $1 =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)$ ]] && printf '%s\n' "$1" || printf '%s\n' "$2"
}

# Print VALUE when it is a whole number above zero, of nine digits at most.
count_or() {
  if [[ $1 =~ ^[0-9]{1,9}$ ]] && [ "$((10#$1))" -gt 0 ]; then
    printf '%s\n' "$((10#$1))"
  else
    printf '%s\n' "$2"
  fi
}

# eval jq @sh assignments. Payload text is never executed.
json_eval() { eval "$(printf '%s' "$1" | jq -r "$2" 2>/dev/null)"; }

# True when MARKER is in the last three non-blank lines of SCREEN, ignoring
# case: Claude Code 2.1.358 changed "Esc to cancel" to "esc to cancel". Three
# lines, because a narrow pane wraps the footer; the same words further up, in
# the conversation, do not count.
footer_has() {
  local line a= b= c= footer marker
  while IFS= read -r line; do
    [[ $line == *[![:space:]]* ]] || continue
    a=$b b=$c c=$line
  done <<<"$1"
  # tr, because bash 3.2 has no ${var,,}.
  footer=$(printf '%s\n%s\n%s' "$a" "$b" "$c" | tr '[:upper:]' '[:lower:]')
  marker=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  [[ $footer == *"$marker"* ]]
}

# One watcher per pane. A watcher that sees its prompt writes its pid; an
# earlier one stops when it reads another id. PANE_FILE stays empty when the
# file cannot be written; the watcher then runs without the check.
PANE_FILE=

# Named after the tmux socket and pane id: every server has a pane %0.
pane_file() {
  local dir="${TMPDIR:-/tmp}/tmux-agent-notify" socket= pane
  local safe=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789
  [ -n "${TMUX-}" ] && socket=${TMUX%%,*}
  socket=${socket//[!$safe]/_}
  pane=${2//[!%$safe]/_}
  [ "${#socket}" -gt 100 ] && socket=${socket:$((${#socket} - 100))}
  printf '%s\n' "$dir/$1-$socket-${pane:0:40}"
}

hold() { { mkdir -p "${1%/*}" && printf '%s\n' "$$" >"$1"; } 2>/dev/null; }

held_by_other() {
  local holder=
  [ -n "$1" ] || return 1
  { read -r holder <"$1"; } 2>/dev/null || return 1
  [ -n "$holder" ] && [ "$holder" != "$$" ]
}

let_go() {
  local holder=
  [ -n "$1" ] || return 0
  { read -r holder <"$1"; } 2>/dev/null || return 0
  if [ "$holder" = "$$" ]; then
    rm -f "$1"
  fi
}

pane_claim() {
  local file
  file=$(pane_file pane "$1")
  hold "$file" && PANE_FILE=$file
  return 0
}
pane_taken() { held_by_other "$PANE_FILE"; }
pane_release() { let_go "$PANE_FILE"; }

turn_start() { hold "$(pane_file turn "$1")" && printf '%s\n' "$$"; return 0; }
turn_end() { rm -f "$(pane_file turn "$1")" 2>/dev/null; return 0; }

squeeze() {
  local words
  read -r -a words <<<"$1"
  printf '%s\n' "${words[*]-}"
}

# Print the id and start time of the agent this hook runs under: the ancestor
# whose parent is the pane's shell. Empty when hooks run in a background process.
pane_agent() {
  local shell listing pid ppid start pid_of=() start_of=() at=$PPID hops=0
  shell=$(tmux_cmd display-message -p -t "$1" '#{pane_pid}' 2>/dev/null) || return 0
  [[ $shell =~ ^[0-9]+$ ]] || return 0
  listing=$(ps -axo pid=,ppid=,lstart= 2>/dev/null) || return 0
  while read -r pid ppid start; do
    [[ $pid =~ ^[0-9]+$ && $ppid =~ ^[0-9]+$ ]] || continue
    pid_of[pid]=$ppid start_of[pid]=$start
  done <<<"$listing"
  while [ "$at" -gt 1 ] && [ "$hops" -lt 64 ] && [ -n "${pid_of[at]-}" ]; do
    if [ "${pid_of[at]}" = "$shell" ]; then
      printf '%s %s\n' "$at" "$(squeeze "${start_of[at]}")"
      return 0
    fi
    at=${pid_of[at]} hops=$((hops + 1))
  done
}

process_alive() {
  local now
  now=$(ps -o lstart= -p "$1" 2>/dev/null) || return 1
  [ "$(squeeze "$now")" = "$2" ]
}

# An empty token, from a file that could not be written, is always current.
turn_is() {
  local holder=
  [ -n "$2" ] || return 0
  { read -r holder <"$(pane_file turn "$1")"; } 2>/dev/null || return 1
  [ "$holder" = "$2" ]
}

folder_name() {
  local folder=$1
  while [[ $folder == */ ]]; do folder=${folder%/}; done
  printf '%s\n' "${folder##*/}"
}

watch_settings() {
  delay=$(number_or "${NOTIFY_APPROVAL_DELAY-}" 0.4)
  interval=$(number_or "${NOTIFY_APPROVAL_INTERVAL-}" 0.5)
  slow=$(number_or "${NOTIFY_APPROVAL_SLOW_INTERVAL-}" 2)
  polls=$(count_or "${NOTIFY_APPROVAL_POLLS-}" 240)
  appear=$(count_or "${NOTIFY_APPROVAL_APPEAR_POLLS-}" 40)
  max=$(count_or "${NOTIFY_APPROVAL_MAX_SECONDS-}" 3600)
}

poll_sleep() {
  i=$((i + 1))
  if [ "$i" -lt "$polls" ]; then sleep "$interval"; else sleep "$slow"; fi
}
