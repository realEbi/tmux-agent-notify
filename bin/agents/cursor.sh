# Cursor adapter. Sourced by notify and install; do not run it.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/../lib.sh"
AGENT_LABEL=Cursor
AGENT_PROMPT_APPEARS_LATER=1
AGENT_CONFIG=.cursor/hooks.json
AGENT_CONFIG_SHAPE=flat

agent_hooks() { printf '%s\t\n' stop beforeShellExecution beforeMCPExecution beforeSubmitPrompt; }

agent_parse() {
  local event=$1 input=$2 status=
  kind= session= folder= detail= title=
  case $event in
    stop)
      json_eval "$input" '
        @sh "status=\(.status | strings // "")",
        @sh "session=\(.conversation_id | strings // "")",
        @sh "folder=\(.workspace_roots[0]? | strings // "")"
      '
      case $status in
        completed) kind=finished title="$AGENT_LABEL finished" ;;
        error) kind=failed title="$AGENT_LABEL hit an error" ;;
        *) kind=ended ;;
      esac
      ;;
    beforeShellExecution | beforeMCPExecution)
      json_eval "$input" '
        objects |
        @sh "kind=attention",
        @sh "detail=\(.command // .tool_name // "" | tostring)",
        @sh "session=\(.conversation_id | strings // "")",
        @sh "folder=\(.workspace_roots[0]? | strings // "")"
      '
      title="$AGENT_LABEL needs approval"
      ;;
    beforeSubmitPrompt)
      # AskQuestion fires no hook (a confirmed Cursor bug), so the whole turn is
      # watched for its card. Once preToolUse fires for it, that hook can
      # replace the turn watcher:
      # https://forum.cursor.com/t/cursor-cli-askquestion-tool-skips-pretooluse-and-posttooluse-hooks/161836
      json_eval "$input" '
        objects |
        @sh "kind=turn",
        @sh "session=\(.conversation_id | strings // "")",
        @sh "folder=\(.workspace_roots[0]? | strings // "")"
      '
      title="$AGENT_LABEL has a question"
      ;;
  esac
}

# Card titles from cursor-agent 2026.09.28 (6949.index.js).
card_is_shown() {
  case "$1" in
    *'Run this command?'* | *'Run this command outside the sandbox?'* | *'Run this MCP tool?'*) return 0 ;;
  esac
  return 1
}

card_is_for() {
  local screen=${1//$'\n'/} cmd=${2//$'\n'/}
  [ "${#cmd}" -lt 8 ] && return 0
  [[ $screen == *"${cmd:0:24}"* ]]
}

# Footer and input placeholder from cursor-agent 2026.10.01 (9969.index.js).
# Lines are joined first, so a footer wrapped by a narrow pane still counts.
question_is_shown() {
  local screen
  screen=$(printf '%s' "$1" | tr -s '[:space:]' ' ')
  case "$screen" in
    *'Enter next/submit · Esc to skip'* | *'Answer questions (Enter to select/next, Esc to skip)'*) return 0 ;;
  esac
  return 1
}

# Only the bottom of the pane counts, so a card that has scrolled up into the
# conversation does not. 15 is a chosen size, not a measured one.
agent_prompt_on_screen() {
  local screen
  screen=$(printf '%s\n' "$1" | tail -n 15)
  if [ "${3-}" = question ]; then
    question_is_shown "$screen"
    return
  fi
  card_is_shown "$screen" && card_is_for "$screen" "$2"
}
