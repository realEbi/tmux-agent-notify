#!/usr/bin/env bash
set -u
source "$(dirname "$0")/harness.sh"

run_hook() {
  short_watch
  run_notify_hook claude "$1" "$2"
}

stop_json='{"session_id":"s1","transcript_path":"/tmp/t.jsonl","cwd":"/tmp/app","hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"Done."}'
failure_json='{"session_id":"s1","transcript_path":"/tmp/t.jsonl","cwd":"/tmp/app","hook_event_name":"StopFailure","error":"rate_limit"}'
prompt_json='{"session_id":"s1","transcript_path":"/tmp/t.jsonl","cwd":"/tmp/app","hook_event_name":"Notification","message":"Claude needs your permission","notification_type":"permission_prompt"}'
idle_json='{"session_id":"s1","transcript_path":"/tmp/t.jsonl","cwd":"/tmp/app","hook_event_name":"Notification","message":"Claude is waiting for your input","notification_type":"idle_prompt"}'

pane_approval=$'⏺ Bash(touch /tmp/app/x)\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. Yes, and always allow access to /tmp/app from this project\n   4. No\n\n Esc to cancel · Tab to amend'
pane_subagent=$' Do you want to proceed?\n ❯ 1. Yes\n   4. No\n\n Esc to cancel · Tab to amend · ctrl+x ctrl+k twice to stop background agents'
pane_question=$' Which color?\n ❯ 1. Red\n   2. Blue\n\nEnter to select · ↑/↓ to navigate · Esc to cancel'
pane_working=$'⏺ Bash(sleep 30)\n  ⎿  Running…\n\n✻ Working… (12s)\n\n❯ \n  ⏸ manual mode on · esc to interrupt · ← for agents'

watch_hook() { hook_watch claude Notification "${1:-$prompt_json}"; }

expect_not_a_prompt() {
  wait_for_captures 2
  assert_no_watchers "$1"
  fake_set tmux-capture "$pane_approval"
  wait_quiet 0.3
  assert_not_called terminal-notifier
  [ "$(tmux_calls capture-pane)" = 2 ] ||
    { echo "expected two capture-pane calls, saw $(tmux_calls capture-pane)" >&2; exit 1; }
}

notify_away() {
  watch_setup "$1" "$2"
  look_away
  watch_hook "${3-}"
  wait_for_notifier
  assert_notifier_arg -title 'Claude is waiting for you'
  assert_no_watchers "$1"
  assert_notifier_calls 1
}

test_claude_adapter_values() {
  harness_use_fakes
  local got want
  got=$(
    . "$ROOT/bin/agents/claude.sh"
    printf '%s|%s|%s|%s\n' "$AGENT_LABEL" "$AGENT_PROMPT_APPEARS_LATER" "$AGENT_CONFIG" "$AGENT_CONFIG_SHAPE"
    agent_hooks
  )
  want=$'Claude|0|.claude/settings.json|nested\nStop\t\nStopFailure\t\nNotification\tpermission_prompt'
  [ "$got" = "$want" ] || { echo "adapter values: got [$got]" >&2; exit 1; }
}

test_claude_stop() {
  harness_use_fakes
  export TMUX=/tmp/sock,1,0
  run_hook Stop "$stop_json"
  assert_exit 0
  assert_stdout_trimmed '{}'
  assert_notifier_calls 1
  assert_notifier_arg -title 'Claude finished'
  assert_notifier_arg -message app
  assert_notifier_arg -group claude-s1
  assert_log_contains terminal-notifier "'%12'"
  assert_log_lacks tmux 'capture-pane'
}

test_claude_stop_failure() {
  harness_use_fakes
  run_hook StopFailure "$failure_json"
  assert_exit 0
  assert_stdout_trimmed '{}'
  assert_notifier_calls 1
  assert_notifier_arg -title 'Claude hit an error'
  assert_notifier_arg -message app
  assert_notifier_arg -group claude-s1
}

test_claude_stop_while_looking() {
  harness_use_fakes
  export __CFBundleIdentifier=com.apple.Terminal
  fake_set osa-bundle com.apple.Terminal
  fake_set tmux-display '1 1 1'
  run_hook Stop "$stop_json"
  run_hook StopFailure "$failure_json"
  assert_exit 0
  assert_stdout_trimmed '{}'
  assert_not_called terminal-notifier
  [ "$(tmux_calls display-message)" = 2 ] ||
    { echo "expected two pane checks, saw $(tmux_calls display-message)" >&2; exit 1; }
}

test_claude_prompt_away() {
  watch_setup %c1 "$pane_approval"
  export TMUX=/tmp/sock,1,0
  look_away
  watch_hook
  wait_for_notifier
  assert_notifier_arg -title 'Claude is waiting for you'
  assert_notifier_arg -message app
  assert_notifier_arg -group claude-s1
  assert_log_contains terminal-notifier "'%c1'"
  assert_log_contains terminal-notifier "'/tmp/sock'"
  assert_no_watchers %c1
  assert_notifier_calls 1
}

test_claude_question_away() {
  notify_away %c2 "$pane_question"
  assert_notifier_arg -message app
  assert_notifier_arg -group claude-s1
}

test_claude_subagent_prompt_away() { notify_away %c3 "$pane_subagent"; }

test_claude_look_then_away() {
  watch_setup %c4 "$pane_approval"
  watch_hook
  wait_for_polls 2
  assert_not_called terminal-notifier
  look_away
  wait_for_notifier
  assert_notifier_arg -title 'Claude is waiting for you'
  assert_notifier_arg -message app
  assert_no_watchers %c4
  assert_notifier_calls 1
}

test_claude_answered_then_away() {
  watch_setup %c5 "$pane_approval"
  watch_hook
  wait_for_polls 2
  fake_set tmux-capture "$pane_working"
  assert_no_watchers %c5
  look_away
  wait_quiet 0.5
  assert_not_called terminal-notifier
}

test_claude_prompt_already_gone() {
  watch_setup %c6 "$pane_working"
  look_away
  watch_hook
  expect_not_a_prompt %c6
}

test_claude_marker_above_footer() {
  watch_setup %c7 $'⏺ Press Esc to cancel · Tab to amend\n Esc to cancel · Tab to amend\n\n──────\n❯ \n\n──────\n  ? for shortcuts\n'
  look_away
  watch_hook
  expect_not_a_prompt %c7
}

test_claude_marker_third_from_bottom() {
  notify_away %c15 $' Do you want to proceed?\n\n Esc to cancel · Tab to amend · ctrl+x\n\n ctrl+k twice to stop\n background agents\n\n'
}

# The real approval screen of Claude Code 2.1.358, whose footer is lowercase.
test_claude_lowercase_footer() {
  notify_away %c17 "$(cat "$HARNESS_DIR/fixtures/claude-approval-prompt.txt")"
}

test_claude_wrapped_footer() {
  notify_away %c16 $' Do you want to proceed?\n ❯ 1. Yes\n   4. No\n\n Esc to cancel · Tab to amend · ctrl+x ctrl+k twice to stop\nbackground agents'
}

test_claude_one_miss_keeps_watching() {
  watch_setup %c17 "$pane_approval"
  fake_set tmux-capture-once "$pane_working"
  look_away
  watch_hook
  wait_for_notifier
  assert_no_watchers %c17
  assert_notifier_calls 1
  [ "$(tmux_calls capture-pane)" = 2 ] ||
    { echo "expected two capture-pane calls, saw $(tmux_calls capture-pane)" >&2; exit 1; }
}

test_claude_second_hook_same_prompt() {
  local polls
  watch_setup %c18 "$pane_approval"
  watch_hook
  wait_for_polls 2
  watch_hook
  wait_for_watchers %c18 1
  polls=$(tmux_calls display-message)
  wait_for_polls $((polls + 2))
  assert_not_called terminal-notifier
  look_away
  wait_for_notifier
  wait_quiet 0.5
  assert_notifier_calls 1
  assert_no_watchers %c18
  [ -z "$(ls -A "$TMPDIR/tmux-agent-notify")" ] ||
    { echo "pane file left behind: $(ls -A "$TMPDIR/tmux-agent-notify")" >&2; exit 1; }
}

test_claude_working_footer() {
  watch_setup %c8 $'⏺ Bash(sleep 30)\n  ⎿  Running…\n\n  ⏸ manual mode on · esc to interrupt · ← for agents'
  look_away
  watch_hook
  expect_not_a_prompt %c8
}

test_claude_trailing_blank_lines() {
  notify_away %c9 "$pane_approval"$'\n\n   \n \t \n\n'
}

test_claude_other_notification_type() {
  watch_setup %c10 "$pane_approval"
  look_away
  watch_hook "$idle_json"
  wait_quiet 0.5
  [ -z "$(harness_watchers %c10)" ] || { echo "a watcher was started" >&2; exit 1; }
  assert_not_called terminal-notifier
  assert_log_lacks tmux 'capture-pane'
  watch_hook '{"session_id":"s1","cwd":"/tmp/app","hook_event_name":"Notification"}'
  watch_hook '{"session_id":"s1","cwd":"/tmp/app","notification_type":["permission_prompt"]}'
  watch_hook '{"session_id":"s1","cwd":"/tmp/app","notification_type":"permission_prompt_x"}'
  wait_quiet 0.5
  assert_not_called terminal-notifier
  assert_log_lacks tmux 'capture-pane'
  assert_no_watchers %c10
}

test_claude_no_session() {
  watch_setup %c11 "$pane_approval"
  look_away
  watch_hook '{"cwd":"/tmp/app","hook_event_name":"Notification","notification_type":"permission_prompt"}'
  wait_for_notifier
  assert_notifier_arg -title 'Claude is waiting for you'
  assert_notifier_arg -group claude-unknown
  assert_no_watchers %c11
}

test_claude_no_cwd() {
  watch_setup %c12 "$pane_approval"
  look_away
  watch_hook '{"session_id":"s1","hook_event_name":"Notification","notification_type":"permission_prompt"}'
  wait_for_notifier
  assert_notifier_arg -message agent
  assert_no_watchers %c12
  harness_use_fakes
  run_hook Stop '{"session_id":"s1","cwd":"","hook_event_name":"Stop"}'
  assert_notifier_arg -title 'Claude finished'
  assert_notifier_arg -message agent
  harness_use_fakes
  run_hook Stop '{"session_id":7,"cwd":7,"hook_event_name":"Stop"}'
  assert_notifier_arg -message agent
  assert_notifier_arg -group claude-unknown
}

test_claude_unknown_event() {
  harness_use_fakes
  run_hook PostToolUse "$stop_json"
  expect_silent
  assert_not_called tmux
  harness_use_fakes
  run_hook stop "$stop_json"
  expect_silent
  run_hook '' "$prompt_json"
  expect_silent
  assert_not_called tmux
}

test_claude_bad_json() {
  local event json
  for event in Stop StopFailure Notification; do
    for json in 'not json' '' '[]' 'null' '"permission_prompt"' '{"notification_type":'; do
      harness_use_fakes
      run_hook "$event" "$json"
      expect_silent
      assert_not_called tmux
      if [ "$event" = Notification ]; then
        wait_quiet 0.3
        assert_not_called terminal-notifier
        assert_not_called tmux
      fi
    done
  done
}

test_claude_no_pane() {
  local event
  for event in Stop StopFailure Notification; do
    harness_use_fakes
    KEEP_PANE_UNSET=1
    run_hook "$event" "$prompt_json"
    expect_silent
    assert_not_called tmux
  done
  harness_use_fakes
  export TMUX_PANE=
  run_hook Notification "$prompt_json"
  expect_silent
  assert_not_called tmux
}

test_claude_cwd_is_not_run() {
  watch_setup %c13 "$pane_approval"
  look_away
  local cwd="/tmp/it's \$(touch ran) \`touch ran\`" json
  cd "$FAKE_LOG" || exit 1
  json=$(jq -nc --arg d "$cwd" '{session_id: "s1", cwd: $d, hook_event_name: "Stop"}')
  run_capture "$ROOT/bin/notify" claude Stop <<<"$json"
  assert_stdout_trimmed '{}'
  assert_notifier_arg -message "it's \$(touch ran) \`touch ran\`"
  json=$(jq -nc --arg d "$cwd" --arg s "s'1 \$(touch ran)" \
    '{session_id: $s, cwd: $d, notification_type: "permission_prompt"}')
  watch_hook "$json"
  assert_no_watchers %c13
  assert_notifier_calls 2
  assert_notifier_arg -message "it's \$(touch ran) \`touch ran\`" 2
  assert_notifier_arg -group "claude-s'1 \$(touch ran)" 2
  if [ -e "$FAKE_LOG/ran" ]; then echo "text from hook input was executed" >&2; exit 1; fi
}

test_claude_pane_is_not_run() {
  watch_setup %c14 "$pane_approval"
  cd "$FAKE_LOG" || exit 1
  fake_set tmux-capture $'$(touch ran)\n`touch ran`\n * \n $(touch ran) Esc to cancel `touch ran`'
  look_away
  watch_hook
  wait_for_notifier
  assert_no_watchers %c14
  if [ -e "$FAKE_LOG/ran" ]; then echo "text from the pane was executed" >&2; exit 1; fi
}

run_tests \
  test_claude_adapter_values test_claude_stop test_claude_stop_failure \
  test_claude_stop_while_looking test_claude_prompt_away test_claude_question_away \
  test_claude_subagent_prompt_away test_claude_look_then_away test_claude_answered_then_away \
  test_claude_prompt_already_gone test_claude_marker_above_footer \
  test_claude_marker_third_from_bottom test_claude_wrapped_footer test_claude_lowercase_footer \
  test_claude_one_miss_keeps_watching test_claude_second_hook_same_prompt \
  test_claude_working_footer test_claude_trailing_blank_lines \
  test_claude_other_notification_type test_claude_no_session test_claude_no_cwd \
  test_claude_unknown_event test_claude_bad_json test_claude_no_pane \
  test_claude_cwd_is_not_run test_claude_pane_is_not_run
