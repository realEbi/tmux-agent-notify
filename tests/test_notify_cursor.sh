#!/usr/bin/env bash
set -u
source "$(dirname "$0")/harness.sh"

run_hook() {
  short_watch
  run_notify_hook cursor "$1" "$2"
}

shell_json='{"command":"npm install deps","conversation_id":"c1","workspace_roots":["/tmp/app"]}'
mcp_json='{"tool_name":"search_docs","tool_input":"{\"query\":\"long enough\"}","conversation_id":"c1","workspace_roots":["/tmp/app"]}'
prompt_shell=$'line1\nRun this command?\nAllow once (y)\nnpm install deps'
prompt_mcp=$'Run this MCP tool?\nAllow once\nsearch_docs'
submit_json='{"prompt":"pick a color","conversation_id":"c1","workspace_roots":["/tmp/app"]}'
aborted_json='{"status":"aborted","conversation_id":"c1","workspace_roots":["/tmp/app"]}'
prompt_question=$'Clarifying Questions (1)\n› [ ] red\n  [ ] blue\n↑/↓ option · ←/→ question · Space select · Enter next/submit · Esc to skip\n→ Answer questions (Enter to select/next, Esc to skip)'

watch_hook() { hook_watch cursor beforeShellExecution "${1-$shell_json}"; }
turn_hook() { hook_watch cursor "$1" "$2"; }

approval_scene() {
  harness_use_fakes
  export NOTIFY_APPROVAL_DELAY=0 FAKE_OSA_NAME=${1-Safari} FAKE_TMUX_CAPTURE=$2
}

end_turn() {
  turn_hook stop "$aborted_json"
  assert_no_watchers "$1"
  [ -z "$(ls -A "$TMPDIR/tmux-agent-notify" 2>/dev/null)" ] ||
    { echo "file left behind: $(ls -A "$TMPDIR/tmux-agent-notify")" >&2; exit 1; }
}

agent_setup() {
  local me
  me=$(exec sh -c 'echo $PPID')
  fake_set tmux-pane-pid 900
  fake_set ps-list "  $me   500 Tue Oct 13 11:05:00 2026
  500   900 Tue Oct 13 11:00:00 2026
  900     1 Tue Oct 13 10:00:00 2026    "
  fake_set ps-start-500 'Tue Oct 13 11:00:00 2026    '
}

test_approval_no_pane() {
  harness_use_fakes
  KEEP_PANE_UNSET=1
  export NOTIFY_APPROVAL_DELAY=0
  run_hook beforeShellExecution "$shell_json"
  assert_exit 0
  assert_stdout_trimmed '{}'
  wait_quiet
  assert_not_called terminal-notifier
}

test_approval_no_prompt() {
  approval_scene Safari $'agent working\nno card here'
  run_hook beforeShellExecution "$shell_json"
  assert_exit 0
  assert_stdout_trimmed '{}'
  wait_quiet
  assert_not_called terminal-notifier
}

test_approval_shell_notifies() {
  approval_scene Safari "$prompt_shell"
  export TMUX=/tmp/sock,1,0 TMUX_PANE=%12 __CFBundleIdentifier=com.apple.Terminal
  run_hook beforeShellExecution "$shell_json"
  assert_exit 0
  assert_stdout_trimmed '{}'
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
  assert_notifier_arg -message 'npm install deps'
  assert_notifier_arg -group cursor-c1
  assert_notifier_arg -sound Glass
  assert_log_contains terminal-notifier "'$(cd "$ROOT/bin" && pwd -P)/focus-pane'"
  assert_log_contains terminal-notifier "'%12'"
}

test_approval_mcp_notifies() {
  approval_scene Safari "$prompt_mcp"
  run_hook beforeMCPExecution "$mcp_json"
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
  assert_notifier_arg -message search_docs
  assert_notifier_arg -group cursor-c1
}

test_approval_stale_prompt_skipped() {
  local pad i
  pad=$'Run this command?\nAllow once\nother-command-xyz'
  for i in $(seq 1 16); do pad=$pad$'\n'"pad-$i"; done
  approval_scene Safari "$pad"
  run_hook beforeShellExecution "$shell_json"
  wait_quiet
  assert_not_called terminal-notifier
}

test_approval_short_snippet_ok() {
  approval_scene Safari $'Run this command?\nAllow once\nls'
  run_hook beforeShellExecution '{"command":"ls","conversation_id":"c1"}'
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
}

test_approval_visible_pane_silent() {
  approval_scene Terminal "$prompt_shell"
  export FAKE_TMUX_DISPLAY='1 1 1'
  run_hook beforeShellExecution "$shell_json"
  wait_quiet
  assert_not_called terminal-notifier
}

test_approval_returns_before_delay() {
  harness_use_fakes
  export NOTIFY_APPROVAL_DELAY=5 FAKE_TMUX_CAPTURE="$prompt_shell" TMUX_PANE=%w7
  harness_track_pane %w7
  set +e
  "$ROOT/bin/notify" cursor beforeShellExecution <<<"$shell_json" >"$FAKE_LOG/hook.stdout"
  LAST_STATUS=$?
  set -e
  LAST_STDOUT=$(cat "$FAKE_LOG/hook.stdout")
  assert_exit 0
  assert_stdout_trimmed '{}'
  assert_not_called terminal-notifier
  wait_for_watchers %w7 1
  harness_kill_watchers %w7
  assert_no_watchers %w7
}

test_approval_other_command_silent() {
  approval_scene Safari $'Run this command?\nAllow once\nother-command-xyz'
  run_hook beforeShellExecution "$shell_json"
  wait_quiet
  assert_not_called terminal-notifier
}

test_approval_body_is_folder_without_detail() {
  approval_scene Safari "$prompt_shell"
  run_hook beforeShellExecution '{"conversation_id":"c1","workspace_roots":["/tmp/app/"]}'
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
  assert_notifier_arg -message app
}

test_approval_long_body_cut() {
  local cmd
  cmd=$(printf 'x%.0s' $(seq 1 100))
  approval_scene Safari $'Run this command?\n'"$cmd"
  run_hook beforeShellExecution "$(jq -nc --arg c "$cmd" '{command: $c, conversation_id: "c1"}')"
  wait_for_notifier
  assert_notifier_arg -message "${cmd:0:79}…"
}

test_approval_non_object_payload() {
  approval_scene Safari "$prompt_shell"
  run_hook beforeShellExecution '["npm install deps"]'
  assert_exit 0
  assert_stdout_trimmed '{}'
  wait_quiet 1
  assert_not_called terminal-notifier
  assert_not_called tmux
}

test_watch_look_then_away() {
  watch_setup %w1 "$prompt_shell" 0
  watch_hook
  wait_for_polls 2
  assert_not_called terminal-notifier
  look_away
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
  assert_notifier_arg -message 'npm install deps'
  assert_no_watchers %w1
  assert_notifier_calls 1
}

test_watch_answered_then_away() {
  watch_setup %w2 "$prompt_shell" 0
  watch_hook
  wait_for_polls 2
  fake_set tmux-capture 'agent working'
  assert_no_watchers %w2
  look_away
  wait_quiet 0.5
  assert_not_called terminal-notifier
}

test_watch_pane_gone() {
  watch_setup %w3 "$prompt_shell" 0
  watch_hook
  wait_for_polls 2
  fake_set tmux-capture-exit 1
  assert_no_watchers %w3
  look_away
  wait_quiet 0.5
  assert_not_called terminal-notifier
}

test_watch_second_replaces_first() {
  local polls
  watch_setup %w4 "$prompt_shell" 0
  watch_hook
  wait_for_polls 2
  wait_for_watchers %w4 1
  watch_hook
  wait_for_watchers %w4 1
  polls=$(tmux_calls display-message)
  wait_for_polls $((polls + 2))
  assert_not_called terminal-notifier
  look_away
  wait_for_notifier
  wait_quiet 0.5
  assert_notifier_calls 1
  assert_no_watchers %w4
  [ -z "$(ls -A "$TMPDIR/tmux-agent-notify")" ] ||
    { echo "pane file left behind: $(ls -A "$TMPDIR/tmux-agent-notify")" >&2; exit 1; }
}

test_watch_other_command_keeps_first() {
  watch_setup %w13 "$prompt_shell" 0
  export NOTIFY_APPROVAL_APPEAR_POLLS=3
  watch_hook
  wait_for_polls 2
  watch_hook '{"command":"cargo build --release","conversation_id":"c1","workspace_roots":["/tmp/app"]}'
  wait_for_watchers %w13 1
  assert_not_called terminal-notifier
  look_away
  wait_for_notifier
  assert_notifier_arg -message 'npm install deps'
  assert_no_watchers %w13
  assert_notifier_calls 1
}

test_watch_same_pane_other_server() {
  local polls
  watch_setup %w14 "$prompt_shell" 0
  export TMUX=/tmp/sock-a,1,0
  watch_hook
  wait_for_polls 2
  export TMUX=/tmp/sock-b,1,0
  watch_hook
  polls=$(tmux_calls display-message)
  wait_for_polls $((polls + 6))
  wait_for_watchers %w14 2
  [ "$(ls -A "$TMPDIR/tmux-agent-notify" | sort | tr '\n' ' ')" = 'pane-_tmp_sock_a-%w14 pane-_tmp_sock_b-%w14 ' ] ||
    { echo "unexpected pane files: $(ls -A "$TMPDIR/tmux-agent-notify")" >&2; exit 1; }
  look_away
  wait_for_notifier_calls 2
  assert_log_contains terminal-notifier "'/tmp/sock-a' '%w14'"
  assert_log_contains terminal-notifier "'/tmp/sock-b' '%w14'"
  assert_no_watchers %w14
  assert_notifier_calls 2
  [ -z "$(ls -A "$TMPDIR/tmux-agent-notify")" ] ||
    { echo "pane file left behind: $(ls -A "$TMPDIR/tmux-agent-notify")" >&2; exit 1; }
}

test_watch_one_miss_keeps_watching() {
  local polls
  watch_setup %w15 "$prompt_shell" 0
  watch_hook
  wait_for_polls 2
  fake_set tmux-capture-once 'agent working'
  wait_for_capture_once
  polls=$(tmux_calls display-message)
  wait_for_polls $((polls + 2))
  look_away
  wait_for_notifier
  assert_no_watchers %w15
  assert_notifier_calls 1
}

test_watch_bad_interval() {
  watch_setup %w16 "$prompt_shell" 0
  export NOTIFY_APPROVAL_INTERVAL=abc NOTIFY_APPROVAL_SLOW_INTERVAL=fast
  watch_hook
  wait_for_polls 1
  wait_quiet 1.5
  [ "$(tmux_calls display-message)" -le 6 ] ||
    { echo "polled $(tmux_calls display-message) times in 1.5 seconds" >&2; exit 1; }
  look_away
  wait_for_notifier
  assert_no_watchers %w16
  assert_notifier_calls 1
}

test_watch_bad_max_seconds() {
  local max
  for max in 1.5 abc 0; do
    watch_setup %w17 "$prompt_shell" 0
    export NOTIFY_APPROVAL_MAX_SECONDS=$max
    watch_hook
    wait_for_polls 2
    look_away
    wait_for_notifier
    assert_no_watchers %w17
    assert_notifier_calls 1
  done
}

test_watch_card_appears_later() {
  watch_setup %w9 $'agent working\nno card yet' 0
  look_away
  watch_hook
  wait_for_captures 3
  assert_not_called terminal-notifier
  fake_set tmux-capture "$prompt_shell"
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
  assert_notifier_arg -message 'npm install deps'
  assert_no_watchers %w9
  assert_notifier_calls 1
}

test_watch_card_never_appears() {
  watch_setup %w10 $'agent working\nno card here' 0
  export NOTIFY_APPROVAL_APPEAR_POLLS=5
  look_away
  watch_hook
  assert_no_watchers %w10
  [ "$(tmux_calls capture-pane)" = 5 ] ||
    { echo "expected 5 capture-pane calls, saw $(tmux_calls capture-pane)" >&2; exit 1; }
  fake_set tmux-capture "$prompt_shell"
  wait_quiet 0.3
  assert_not_called terminal-notifier
}

test_watch_card_above_window() {
  local pad=$prompt_shell i
  for i in $(seq 1 16); do pad=$pad$'\n'"pad-$i"; done
  watch_setup %w11 "$pad" 0
  export NOTIFY_APPROVAL_APPEAR_POLLS=3
  look_away
  watch_hook
  assert_no_watchers %w11
  assert_not_called terminal-notifier
  [ "$(tmux_calls capture-pane)" = 3 ] ||
    { echo "expected 3 capture-pane calls, saw $(tmux_calls capture-pane)" >&2; exit 1; }
}

test_watch_fast_then_slow() {
  watch_setup %w12 "$prompt_shell" 0
  export NOTIFY_APPROVAL_POLLS=5 NOTIFY_APPROVAL_INTERVAL=0.1 NOTIFY_APPROVAL_SLOW_INTERVAL=10
  watch_hook
  wait_for_polls 5
  wait_quiet 1.5
  [ "$(tmux_calls display-message)" -le 6 ] ||
    { echo "slow phase polled $(tmux_calls display-message) times" >&2; exit 1; }
  wait_for_watchers %w12 1
  harness_kill_watchers %w12
  assert_no_watchers %w12
  assert_not_called terminal-notifier
}

test_watch_budget_reached() {
  watch_setup %w5 "$prompt_shell" 0
  export NOTIFY_APPROVAL_MAX_SECONDS=1
  watch_hook
  wait_for_polls 1
  wait_quiet 2
  assert_no_watchers %w5
  look_away
  wait_quiet 0.5
  assert_not_called terminal-notifier
}

test_watch_slow_phase_still_notifies() {
  watch_setup %w6 "$prompt_shell" 0
  export NOTIFY_APPROVAL_POLLS=1 NOTIFY_APPROVAL_SLOW_INTERVAL=0.1
  watch_hook
  wait_for_polls 3
  look_away
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
  assert_no_watchers %w6
  assert_notifier_calls 1
}

test_watch_hook_returns_while_watching() {
  watch_setup %w8 "$prompt_shell" 0
  SECONDS=0
  watch_hook
  [ "$SECONDS" -le 1 ] || { echo "hook took $SECONDS seconds" >&2; exit 1; }
  wait_for_polls 2
  wait_for_watchers %w8 1
  fake_set tmux-capture 'agent working'
  assert_no_watchers %w8
  assert_not_called terminal-notifier
}

test_watch_odd_pane_id() {
  watch_setup '%s/../%d' "$prompt_shell" 0
  watch_hook
  wait_for_polls 2
  [ "$(ls -A "$TMPDIR/tmux-agent-notify")" = 'pane--%s____%d' ] ||
    { echo "unexpected pane file: $(ls -A "$TMPDIR/tmux-agent-notify")" >&2; exit 1; }
  look_away
  wait_for_notifier
  assert_log_contains terminal-notifier "'%s/../%d'"
  assert_no_watchers '%s/../%d'
}

test_watch_odd_socket() {
  local long name
  long=$(printf 'a%.0s' $(seq 1 300))
  watch_setup %w18 "$prompt_shell" 0
  export TMUX="/tmp/../é $long/../sock,1,0"
  watch_hook
  wait_for_polls 2
  name=$(ls -A "$TMPDIR/tmux-agent-notify")
  [ "$name" = "pane-${long:0:92}____sock-%w18" ] ||
    { echo "unexpected pane file: $name" >&2; exit 1; }
  [ "$(find "$TMPDIR" -type f | grep -c .)" = 1 ] ||
    { echo "files outside the directory: $(find "$TMPDIR" -type f)" >&2; exit 1; }
  look_away
  wait_for_notifier
  assert_no_watchers %w18
}

test_approval_wrapped_snippet_prefix() {
  approval_scene Safari $'Run this command?\nAllow once (y)\nnpm install very-long-\npackage-name-that-wraps'
  run_hook beforeShellExecution '{"command":"npm install very-long-package-name-that-wraps","conversation_id":"c1"}'
  wait_for_notifier
  assert_notifier_arg -title 'Cursor needs approval'
}

test_approval_command_is_not_run() {
  harness_use_fakes
  local cmd="echo 'it' \$(touch $FAKE_LOG/ran)"
  export NOTIFY_APPROVAL_DELAY=0 FAKE_OSA_NAME=Safari
  export FAKE_TMUX_CAPTURE=$'Run this command?\n'"$cmd"
  run_hook beforeShellExecution "$(jq -nc --arg c "$cmd" '{command: $c, conversation_id: "c1"}')"
  assert_stdout_trimmed '{}'
  wait_for_notifier
  assert_notifier_arg -message "${cmd:0:79}…"
  if [ -e "$FAKE_LOG/ran" ]; then echo "command from hook input was executed" >&2; exit 1; fi
}

test_approval_bad_json() {
  harness_use_fakes
  export NOTIFY_APPROVAL_DELAY=0 FAKE_TMUX_CAPTURE=$'agent working'
  run_hook beforeShellExecution 'not json'
  assert_exit 0
  assert_stdout_trimmed '{}'
  wait_quiet 0.5
  assert_not_called terminal-notifier
  assert_log_lacks tmux 'capture-pane'
}

test_turn_question_notifies() {
  watch_setup %w19 $'agent working\nno card yet' 0
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 2
  assert_not_called terminal-notifier
  fake_set tmux-capture "$prompt_question"
  wait_for_notifier
  assert_notifier_arg -title 'Cursor has a question'
  assert_notifier_arg -message app
  assert_notifier_arg -group cursor-c1
  assert_log_contains terminal-notifier "'%w19'"
  end_turn %w19
  assert_notifier_calls 1
}

test_turn_looking_then_away() {
  watch_setup %w20 "$prompt_question" 0
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_polls 2
  assert_not_called terminal-notifier
  look_away
  wait_for_notifier
  end_turn %w20
  assert_notifier_calls 1
}

test_turn_one_notification_per_question() {
  local polls
  watch_setup %w21 "$prompt_question" 0
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_notifier
  polls=$(tmux_calls capture-pane)
  wait_for_captures $((polls + 5))
  end_turn %w21
  assert_notifier_calls 1
}

test_turn_second_question_notifies_again() {
  local polls
  watch_setup %w22 "$prompt_question" 0
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_notifier
  fake_set tmux-capture 'agent working'
  polls=$(tmux_calls capture-pane)
  wait_for_captures $((polls + 3))
  assert_notifier_calls 1
  fake_set tmux-capture "$prompt_question"
  wait_for_notifier_calls 2
  end_turn %w22
  assert_notifier_calls 2
}

test_turn_wrapped_footer() {
  watch_setup %w23 $'Clarifying Questions (1)\n› [ ] red\n↑/↓ option · ←/→ question · Space select · Enter\nnext/submit ·  \nEsc to skip' 0
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_notifier
  assert_notifier_arg -title 'Cursor has a question'
  end_turn %w23
}

test_turn_card_above_window() {
  local pad=$prompt_question i
  for i in $(seq 1 16); do pad=$pad$'\n'"pad-$i"; done
  watch_setup %w24 "$pad" 0
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 5
  end_turn %w24
  assert_not_called terminal-notifier
}

test_turn_ignores_approval_card() {
  watch_setup %w25 "$prompt_shell" 0
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 5
  end_turn %w25
  assert_not_called terminal-notifier
}

test_approval_ignores_question_card() {
  approval_scene Safari "$prompt_question"
  export NOTIFY_APPROVAL_APPEAR_POLLS=3
  run_hook beforeShellExecution "$shell_json"
  wait_quiet 1
  assert_not_called terminal-notifier
}

test_turn_keeps_approval_watcher() {
  watch_setup %w26 "$prompt_shell" 0
  turn_hook beforeSubmitPrompt "$submit_json"
  watch_hook
  wait_for_polls 2
  wait_for_watchers %w26 2
  look_away
  wait_for_notifier
  wait_for_watchers %w26 1
  end_turn %w26
  assert_notifier_calls 1
  assert_notifier_arg -title 'Cursor needs approval'
}

test_turn_ends_on_stop() {
  watch_setup %w27 $'agent working\nno card yet' 0
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 2
  end_turn %w27
  fake_set tmux-capture "$prompt_question"
  wait_quiet 0.5
  assert_not_called terminal-notifier
}

test_turn_ended_before_watcher_polls() {
  watch_setup %w28 $'agent working\nno card yet' 0
  turn_hook beforeSubmitPrompt "$submit_json"
  turn_hook stop "$aborted_json"
  assert_no_watchers %w28
}

test_turn_newer_replaces_older() {
  watch_setup %w29 $'agent working\nno card yet' 0
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 2
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_watchers %w29 1
  look_away
  fake_set tmux-capture "$prompt_question"
  wait_for_notifier
  wait_quiet 0.5
  end_turn %w29
  assert_notifier_calls 1
}

test_turn_ends_when_agent_exits() {
  watch_setup %w31 $'agent working\nno card yet' 0
  agent_setup
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 2
  wait_for_watchers %w31 1
  assert_log_contains ps "-o lstart= -p 500"
  rm -f "$FAKE_STATE/ps-start-500"
  assert_no_watchers %w31
  fake_set tmux-capture "$prompt_question"
  wait_quiet 0.5
  assert_not_called terminal-notifier
}

test_turn_agent_id_reused() {
  watch_setup %w32 $'agent working\nno card yet' 0
  agent_setup
  fake_set ps-start-500 'Tue Oct 13 12:00:00 2026'
  turn_hook beforeSubmitPrompt "$submit_json"
  assert_no_watchers %w32
}

test_turn_agent_alive_outlasts_budget() {
  watch_setup %w33 $'agent working\nno card yet' 0
  agent_setup
  export NOTIFY_TURN_MAX_SECONDS=1
  look_away
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_quiet 2
  wait_for_watchers %w33 1
  fake_set tmux-capture "$prompt_question"
  wait_for_notifier
  end_turn %w33
}

test_turn_without_agent_uses_budget() {
  watch_setup %w34 $'agent working\nno card yet' 0
  export NOTIFY_TURN_MAX_SECONDS=1
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 1
  assert_no_watchers %w34
  assert_log_contains tmux-pane-pid pane_pid
}

test_turn_stop_completed_still_notifies() {
  watch_setup %w30 $'agent working\nno card yet' 0
  turn_hook beforeSubmitPrompt "$submit_json"
  wait_for_captures 2
  look_away
  turn_hook stop '{"status":"completed","conversation_id":"c1","workspace_roots":["/tmp/app"]}'
  assert_no_watchers %w30
  wait_for_notifier
  assert_notifier_arg -title 'Cursor finished'
  assert_notifier_calls 1
}

run_tests \
  test_turn_question_notifies test_turn_looking_then_away \
  test_turn_one_notification_per_question test_turn_second_question_notifies_again \
  test_turn_wrapped_footer test_turn_card_above_window test_turn_ignores_approval_card \
  test_approval_ignores_question_card test_turn_keeps_approval_watcher \
  test_turn_ends_on_stop test_turn_ended_before_watcher_polls test_turn_newer_replaces_older \
  test_turn_stop_completed_still_notifies test_turn_ends_when_agent_exits \
  test_turn_agent_id_reused test_turn_agent_alive_outlasts_budget \
  test_turn_without_agent_uses_budget test_approval_command_is_not_run \
  test_approval_bad_json test_approval_no_pane test_approval_no_prompt \
  test_approval_shell_notifies test_approval_mcp_notifies test_approval_stale_prompt_skipped \
  test_approval_short_snippet_ok test_approval_visible_pane_silent \
  test_approval_wrapped_snippet_prefix test_approval_returns_before_delay \
  test_approval_other_command_silent test_approval_body_is_folder_without_detail \
  test_approval_long_body_cut test_approval_non_object_payload \
  test_watch_look_then_away test_watch_answered_then_away test_watch_pane_gone \
  test_watch_second_replaces_first test_watch_other_command_keeps_first \
  test_watch_same_pane_other_server test_watch_one_miss_keeps_watching \
  test_watch_bad_interval test_watch_bad_max_seconds test_watch_card_appears_later \
  test_watch_card_never_appears test_watch_card_above_window test_watch_fast_then_slow \
  test_watch_budget_reached test_watch_slow_phase_still_notifies \
  test_watch_hook_returns_while_watching test_watch_odd_pane_id test_watch_odd_socket
