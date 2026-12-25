# Codex CLI adapter. Sourced by notify and install; do not run it.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/../lib.sh"
AGENT_LABEL=Codex
# Measured on Codex CLI 0.162.1 and 0.180.0. PermissionRequest runs just
# before the approval screen is drawn.
AGENT_PROMPT_APPEARS_LATER=1
AGENT_CONFIG=.codex/hooks.json
AGENT_CONFIG_SHAPE=nested
AGENT_INSTALL_NOTE='Codex skips new hooks until you trust them: start codex and choose "Trust all and continue", or run /hooks inside Codex.'

# Interrupt is left out, so a turn you interrupt or deny with Esc is silent.
agent_hooks() { printf '%s\t\n' Stop PermissionRequest; }

agent_parse() {
  local event=$1 input=$2 object= tool= command= line file=
  kind= session= folder= detail= title=
  case $event in Stop | PermissionRequest) ;; *) return 0 ;; esac
  json_eval "$input" '
    objects |
    ((.tool_input | objects | .command) // null) as $command |
    @sh "object=1",
    @sh "session=\(.session_id | strings // "")",
    @sh "folder=\(.cwd | strings // "")",
    @sh "tool=\(.tool_name | strings // "")",
    @sh "command=\($command | if type == "array" then map(tostring) | join(" ") else strings // "" end)"
  '
  [ "$object" = 1 ] || return 0
  case $event in
    Stop) kind=finished title="$AGENT_LABEL finished" ;;
    PermissionRequest)
      kind=attention title="$AGENT_LABEL needs approval"
      if [ "$tool" = apply_patch ]; then
        while IFS= read -r line; do
          case $line in
            '*** Add File: '* | '*** Update File: '* | '*** Delete File: '*)
              file=${line#*: }
              break
              ;;
          esac
        done <<<"$command"
        detail="Edit ${file##*/}"
        [ -n "${file##*/}" ] || detail='Edit files'
      else
        detail=${command%%$'\n'*}
        [ -n "$detail" ] || detail=$tool
      fi
      ;;
  esac
}

agent_prompt_on_screen() { footer_has "$1" 'enter to confirm or esc to cancel'; }

codex_is_client() {
  [[ $1 =~ (^|/)codex(\ |$) ]] && [[ " $1 " != *' app-server '* ]]
}

codex_dir() {
  local dir=$1
  (cd -- "$dir" 2>/dev/null && pwd -P) && return 0
  while [[ $dir == ?*/ ]]; do dir=${dir%/}; done
  printf '%s\n' "$dir"
}

# Codex may run hooks in a shared daemon, so TMUX, TMUX_PANE and
# __CFBundleIdentifier can belong to wherever the daemon started. When the
# parent is that daemon, take them from the session whose cwd is the payload folder.
agent_locate() {
  local parent want listing pid tty cmd pids= line found= environment token
  local tmux= pane= bundle=
  local -a tokens

  parent=$(ps -o command= -p "$PPID" 2>/dev/null)
  case " $parent " in *codex*' app-server '*) ;; *) return 0 ;; esac
  [ -n "$folder" ] || return 0
  want=$(codex_dir "$folder")

  listing=$(ps -axo pid=,tty=,command= 2>/dev/null)
  while read -r pid tty cmd; do
    if [[ $pid =~ ^[0-9]+$ ]] && [ "$tty" != '??' ] && codex_is_client "$cmd"; then
      pids="$pids,$pid"
    fi
  done <<<"$listing"
  pids=${pids#,}
  [ -n "$pids" ] || return 0

  # lsof may live in /usr/sbin, which is not always on PATH.
  listing=$(PATH="$PATH:/usr/sbin" lsof -a -d cwd -p "$pids" -Fpn 2>/dev/null)
  pid=
  while IFS= read -r line; do
    case $line in
      p*) pid=${line#p} ;;
      n*)
        if [ -n "$pid" ] && [ "$(codex_dir "${line#n}")" = "$want" ]; then
          found=$pid
          break
        fi
        ;;
    esac
  done <<<"$listing"
  [ -n "$found" ] || return 0

  # The environment follows the arguments, so the last value of each name wins.
  environment=$(ps eww -o command= -p "$found" 2>/dev/null)
  [ -n "$environment" ] || return 0
  IFS=' ' read -r -a tokens <<<"$environment"
  for token in ${tokens[@]+"${tokens[@]}"}; do
    case $token in
      TMUX=*) tmux=${token#TMUX=} ;;
      TMUX_PANE=*) pane=${token#TMUX_PANE=} ;;
      __CFBundleIdentifier=*) bundle=${token#__CFBundleIdentifier=} ;;
    esac
  done

  if [[ $pane =~ ^%[0-9]+$ ]] && [[ $tmux =~ ^/.*,[0-9]+,[0-9]+$ ]]; then
    export TMUX="$tmux" TMUX_PANE="$pane"
  else
    unset TMUX TMUX_PANE
  fi
  if [ -n "$bundle" ]; then export __CFBundleIdentifier="$bundle"; else unset __CFBundleIdentifier; fi
}
