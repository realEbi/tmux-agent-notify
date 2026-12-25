# Claude Code adapter. Sourced by notify and install; do not run it.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/../lib.sh"
AGENT_LABEL=Claude
# Notification fires six seconds after the prompt appears, so it is up already.
AGENT_PROMPT_APPEARS_LATER=0
AGENT_CONFIG=.claude/settings.json
AGENT_CONFIG_SHAPE=nested

agent_hooks() { printf '%s\t%s\n' Stop '' StopFailure '' Notification permission_prompt; }

agent_parse() {
  local event=$1 input=$2 object= type=
  kind= session= folder= detail= title=
  case $event in Stop | StopFailure | Notification) ;; *) return 0 ;; esac
  json_eval "$input" '
    objects |
    @sh "object=1",
    @sh "type=\(.notification_type | strings // "")",
    @sh "session=\(.session_id | strings // "")",
    @sh "folder=\(.cwd | strings // "")"
  '
  [ "$object" = 1 ] || return 0
  case $event in
    Stop) kind=finished title="$AGENT_LABEL finished" ;;
    StopFailure) kind=failed title="$AGENT_LABEL hit an error" ;;
    Notification)
      if [ "$type" = permission_prompt ]; then
        kind=attention title="$AGENT_LABEL is waiting for you"
      fi
      ;;
  esac
}

# The footer of the approval and question prompts, checked on Claude Code
# 2.1.294, 2.1.296 and 2.1.358. Other prompts were not checked.
agent_prompt_on_screen() { footer_has "$1" 'Esc to cancel'; }
