#!/usr/bin/env bash
set -u
source "$(dirname "$0")/harness.sh"

BIN=$(cd "$ROOT/bin" && pwd -P)
STOP_EXPECTED="$BIN/notify cursor stop"
SHELL_EXPECTED="$BIN/notify cursor beforeShellExecution"
MCP_EXPECTED="$BIN/notify cursor beforeMCPExecution"
SUBMIT_EXPECTED="$BIN/notify cursor beforeSubmitPrompt"
CLAUDE_STOP="'$BIN/notify' claude Stop"
CLAUDE_FAILURE="'$BIN/notify' claude StopFailure"
CLAUDE_NOTIFICATION="'$BIN/notify' claude Notification"
CODEX_STOP="'$BIN/notify' codex Stop"
CODEX_PERMISSION="'$BIN/notify' codex PermissionRequest"
CODEX_NOTE=$(. "$ROOT/bin/agents/codex.sh" && printf '  %s' "$AGENT_INSTALL_NOTE")

with_question_hooks() {
  jq --arg submit "$SUBMIT_EXPECTED" '.hooks.beforeSubmitPrompt = [{command: $submit}]'
}

fresh_home() {
  harness_use_fakes
  export HOME
  HOME=$(mktemp -d)
}

run_install() {
  [ $# -eq 0 ] && set -- cursor
  run_capture "$ROOT/bin/install" "$@"
}

assert_json() {
  python3 - "$1" "$2" <<'PY' || exit 1
import json, sys
with open(sys.argv[1]) as handle:
    data = json.load(handle)
expected = json.loads(sys.argv[2])
if data != expected:
    print(f"assert_json: expected {expected!r} got {data!r}", file=sys.stderr)
    sys.exit(1)
PY
}

cursor_created() {
  jq -n --arg stop "$STOP_EXPECTED" --arg shell "$SHELL_EXPECTED" --arg mcp "$MCP_EXPECTED" '{
    version: 1,
    hooks: {
      stop: [{command: $stop}],
      beforeShellExecution: [{command: $shell}],
      beforeMCPExecution: [{command: $mcp}]
    }
  }' | with_question_hooks
}

claude_groups() {
  jq -n --arg stop "$CLAUDE_STOP" --arg failure "$CLAUDE_FAILURE" --arg notification "$CLAUDE_NOTIFICATION" '{
    Stop: {hooks: [{type: "command", command: $stop}]},
    StopFailure: {hooks: [{type: "command", command: $failure}]},
    Notification: {matcher: "permission_prompt", hooks: [{type: "command", command: $notification}]}
  }'
}

claude_created() { claude_groups | jq '{hooks: map_values([.])}'; }

with_claude_groups() {
  local groups
  groups=$(claude_groups)
  printf '%s' "$1" | jq --argjson ours "$groups" '
    reduce ($ours | to_entries[]) as $e (.; .hooks[$e.key] += [$e.value])
  '
}

codex_groups() {
  jq -n --arg stop "$CODEX_STOP" --arg permission "$CODEX_PERMISSION" '{
    Stop: {hooks: [{type: "command", command: $stop}]},
    PermissionRequest: {hooks: [{type: "command", command: $permission}]}
  }'
}

codex_created() { codex_groups | jq '{hooks: map_values([.])}'; }

with_codex_groups() {
  local groups
  groups=$(codex_groups)
  printf '%s' "$1" | jq --argjson ours "$groups" '
    reduce ($ours | to_entries[]) as $e (.; .hooks[$e.key] += [$e.value])
  '
}

hooks_path() { printf '%s/.cursor/hooks.json' "$HOME"; }
settings_path() { printf '%s/.claude/settings.json' "$HOME"; }
codex_path() { printf '%s/.codex/hooks.json' "$HOME"; }
assert_created() { assert_json "$(hooks_path)" "$(cursor_created)"; }
assert_missing() {
  if [ -e "$1" ]; then echo "$1 should not exist" >&2; exit 1; fi
}
file_mode() { stat -f %Lp "$1"; }

assert_bytes_unchanged() {
  local after
  after=$(cat "$1")
  if [ "$after" != "$2" ]; then
    echo "assert_bytes_unchanged: file changed" >&2
    echo "before: [$2]" >&2
    echo "after: [$after]" >&2
    exit 1
  fi
}

reject_file() {
  local path content=$2 agent=${3-cursor} before
  fresh_home
  path=$HOME/$1
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$content" > "$path"
  before=$(cat "$path")
  run_install "$agent"
  assert_exit 1
  assert_bytes_unchanged "$path" "$before"
}

test_install_creates() {
  fresh_home
  run_install
  assert_exit 0
  assert_created
}

test_install_empty_object() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  printf '%s\n' '{}' > "$(hooks_path)"
  run_install
  assert_exit 0
  assert_created
}

test_install_appends() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  printf '%s\n' '{"version":1,"hooks":{"stop":[{"command":"/bin/other"}]}}' > "$(hooks_path)"
  run_install
  assert_exit 0
  assert_json "$(hooks_path)" "$(jq -n --arg stop "$STOP_EXPECTED" --arg shell "$SHELL_EXPECTED" --arg mcp "$MCP_EXPECTED" '{
    version: 1,
    hooks: {
      stop: [{command: "/bin/other"}, {command: $stop}],
      beforeShellExecution: [{command: $shell}],
      beforeMCPExecution: [{command: $mcp}]
    }
  }' | with_question_hooks)"
}

test_install_keeps_non_object() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  printf '%s\n' '{"hooks":{"stop":[null,"x"]}}' > "$(hooks_path)"
  run_install
  assert_exit 0
  assert_json "$(hooks_path)" "$(cursor_created | jq --arg stop "$STOP_EXPECTED" '.hooks.stop = [null, "x", {command: $stop}]')"
}

test_install_idempotent() {
  fresh_home
  run_install
  assert_exit 0
  run_install
  assert_exit 0
  assert_created
}

test_install_registers_approval_idempotent() {
  fresh_home
  run_install
  run_install
  assert_exit 0
  assert_created
}

test_install_invalid_json() { reject_file .cursor/hooks.json 'not-json'; }

test_install_hooks_json_is_directory() {
  fresh_home
  mkdir -p "$HOME/.cursor/hooks.json"
  run_install
  assert_exit 1
  [ -d "$HOME/.cursor/hooks.json" ] || { echo "hooks.json directory missing" >&2; exit 1; }
}

test_install_cursor_is_file() {
  fresh_home
  printf '%s' 'keep' > "$HOME/.cursor"
  run_install
  assert_exit 1
  if [ -f "$(hooks_path)" ]; then echo "hooks.json should not exist" >&2; exit 1; fi
  [ "$(cat "$HOME/.cursor")" = keep ] || { echo ".cursor file changed" >&2; exit 1; }
}

test_install_mv_fails() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  printf '%s\n' '{"version":1,"hooks":{"stop":[{"command":"/bin/other"}]}}' > "$(hooks_path)"
  export FAKE_MV_EXIT=1
  run_install
  assert_exit 1
  assert_json "$(hooks_path)" '{"version":1,"hooks":{"stop":[{"command":"/bin/other"}]}}'
}

test_install_via_symlink() {
  fresh_home
  ln -s "$ROOT/bin/install" "$HOME/install-link"
  set +e
  LAST_STDOUT=$(cd / && HOME="$HOME" PATH="$PATH" "$HOME/install-link" cursor 2>>"$FAKE_LOG/stderr")
  LAST_STATUS=$?
  set -e
  assert_exit 0
  assert_created
  python3 - "$(hooks_path)" "$HOME" <<'PY' || exit 1
import json, sys
path, home = sys.argv[1], sys.argv[2]
with open(path) as handle:
    data = json.load(handle)
cmd = data["hooks"]["stop"][0]["command"]
if cmd.startswith(home):
    print(f"command must not start with HOME: {cmd!r}", file=sys.stderr)
    sys.exit(1)
PY
}

test_install_rejects_bad_cursor_files() {
  local content
  for content in '{"version":2,"hooks":{"stop":[]}}' '[]' '{"hooks":[]}' '{"hooks":{"stop":{}}}' '{"version":true,"hooks":{"stop":[]}}'; do
    reject_file .cursor/hooks.json "$content"
  done
}

test_install_no_jq() {
  fresh_home
  harness_hide jq
  run_install
  assert_exit 1
  assert_log_contains stderr 'install: jq not found'
  assert_missing "$(hooks_path)"
}

test_install_cleans_tmp_on_mv_failure() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  printf '%s\n' '{"version":1,"hooks":{"stop":[{"command":"/bin/other"}]}}' > "$(hooks_path)"
  export FAKE_MV_EXIT=1
  run_install
  assert_exit 1
  local leftover
  leftover=$(find "$HOME/.cursor" -maxdepth 1 -name 'hooks.json.*' 2>/dev/null || true)
  [ -z "$leftover" ] || { echo "temp hooks.json.* left behind: $leftover" >&2; exit 1; }
}

test_install_removes_old_entries() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  local fixture expected
  fixture=$(jq -n --arg bin "$BIN" '{
    version: 1,
    hooks: {
      stop: [{command: ($bin + "/notify-on-stop")}, {command: "/bin/other"}],
      beforeShellExecution: [{command: "/elsewhere/tmux-cursor-notify/bin/notify-on-approval"}],
      beforeMCPExecution: [{command: ($bin + "/notify-on-approval")}],
      afterFileEdit: [
        {command: "/elsewhere/tmux-cursor-notify/bin/notify cursor stop"},
        {command: "/bin/keep"},
        {command: "/elsewhere/tmux-agent-notify/bin/notify cursor beforeShellExecution"},
        {command: "/elsewhere/tmux-cursor-notify/bin/notify-on-stop"}
      ]
    }
  }')
  printf '%s\n' "$fixture" > "$(hooks_path)"
  run_install
  assert_exit 0
  expected=$(jq -n --arg stop "$STOP_EXPECTED" --arg shell "$SHELL_EXPECTED" --arg mcp "$MCP_EXPECTED" '{
    version: 1,
    hooks: {
      stop: [{command: "/bin/other"}, {command: $stop}],
      beforeShellExecution: [{command: $shell}],
      beforeMCPExecution: [{command: $mcp}],
      afterFileEdit: [{command: "/bin/keep"}]
    }
  }' | with_question_hooks)
  assert_json "$(hooks_path)" "$expected"
}

test_install_removes_old_idempotent() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  local fixture before
  fixture=$(jq -n --arg bin "$BIN" '{
    version: 1,
    hooks: {
      stop: [{command: ($bin + "/notify-on-stop")}, {command: "/bin/other"}],
      beforeShellExecution: [{command: "/elsewhere/tmux-cursor-notify/bin/notify cursor beforeShellExecution"}]
    }
  }')
  printf '%s\n' "$fixture" > "$(hooks_path)"
  run_install
  assert_exit 0
  before=$(cat "$(hooks_path)")
  if grep -q 'notify-on-' "$(hooks_path)"; then echo "old entry still there: $before" >&2; exit 1; fi
  run_install
  assert_exit 0
  assert_bytes_unchanged "$(hooks_path)" "$before"
}

test_install_keeps_unrelated() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  local fixture expected
  fixture=$(jq -n '{
    version: 1,
    hooks: {
      stop: [
        {command: "/usr/local/bin/notify cursor stop"},
        {command: "/x/other-tool/bin/notify-on-stop"},
        {command: "/x/tmux-cursor-notify-fork/bin/notify-on-stop"},
        {command: "/x/tmux-cursor-notify/other/bin/notify cursor stop"},
        {command: "/x/tmux-cursor-notify/other/bin/notify-on-stop"},
        {command: "/x/my-tmux-agent-notify/bin/notify cursor stop"},
        {command: "/x/tmux-cursor-notify/bin/notify"},
        {command: "/x/tmux-agent-notify/bin/notify cursor"},
        {command: "/x/tmux-agent-notify/bin/notify cursor stop --flag"},
        {command: "/x/tmux-cursor-notify/bin/notify-on-stop --flag"},
        {command: "echo /x/tmux-cursor-notify/bin/notify-on-stop"},
        {command: "/x/tmux-cursor-notify/bin/notify-on-stopped"},
        {command: "/x/tmux-agent-notify/bin/notify-on-stop"},
        {command: "/x/tmux-cursor-notify/bin/focus-pane"}
      ],
      afterFileEdit: [{command: "/x/other-tool/bin/notify-on-approval"}],
      odd: "not an array"
    },
    other: {keep: true}
  }')
  printf '%s\n' "$fixture" > "$(hooks_path)"
  run_install
  assert_exit 0
  expected=$(printf '%s' "$fixture" | jq --arg stop "$STOP_EXPECTED" --arg shell "$SHELL_EXPECTED" --arg mcp "$MCP_EXPECTED" '
    .hooks.stop += [{command: $stop}]
    | .hooks.beforeShellExecution = [{command: $shell}]
    | .hooks.beforeMCPExecution = [{command: $mcp}]
  ' | with_question_hooks)
  assert_json "$(hooks_path)" "$expected"
}

test_install_removes_dropped_hooks() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  local fixture expected
  fixture=$(jq -n --arg bin "$BIN" '{
    version: 1,
    hooks: {
      afterAgentThought: [{command: ($bin + "/notify cursor afterAgentThought")}],
      postToolUse: [{command: "/bin/keep"}, {command: ($bin + "/notify cursor postToolUse")}],
      afterFileEdit: [{command: ($bin + "/notify cursor afterFileEdit --flag")}]
    }
  }')
  printf '%s\n' "$fixture" > "$(hooks_path)"
  run_install
  assert_exit 0
  expected=$(cursor_created | jq --arg bin "$BIN" '
    .hooks.afterAgentThought = []
    | .hooks.postToolUse = [{command: "/bin/keep"}]
    | .hooks.afterFileEdit = [{command: ($bin + "/notify cursor afterFileEdit --flag")}]
  ')
  assert_json "$(hooks_path)" "$expected"
}

test_install_keeps_current_entry() {
  fresh_home
  mkdir -p "$HOME/.cursor"
  local fixture expected
  fixture=$(jq -n --arg stop "$STOP_EXPECTED" '{
    version: 1,
    hooks: {stop: [{command: "/bin/first"}, {command: $stop, timeout: 5}, {command: "/bin/last"}]}
  }')
  printf '%s\n' "$fixture" > "$(hooks_path)"
  run_install
  assert_exit 0
  expected=$(printf '%s' "$fixture" | jq --arg shell "$SHELL_EXPECTED" --arg mcp "$MCP_EXPECTED" '
    .hooks.beforeShellExecution = [{command: $shell}]
    | .hooks.beforeMCPExecution = [{command: $mcp}]
  ' | with_question_hooks)
  assert_json "$(hooks_path)" "$expected"
}

test_install_claude_creates() {
  fresh_home
  run_install claude
  assert_exit 0
  assert_json "$(settings_path)" "$(claude_created)"
  assert_missing "$HOME/.cursor"
}

test_install_claude_empty_file() {
  fresh_home
  mkdir -p "$HOME/.claude"
  : > "$(settings_path)"
  run_install claude
  assert_exit 0
  assert_json "$(settings_path)" "$(claude_created)"
}

test_install_blank_file() {
  fresh_home
  mkdir -p "$HOME/.claude" "$HOME/.cursor"
  printf ' \n\t\n\n' > "$(settings_path)"
  printf '\n  \n' > "$(hooks_path)"
  run_install claude cursor
  assert_exit 0
  assert_json "$(settings_path)" "$(claude_created)"
  assert_created
}

test_install_keeps_mode() {
  local mode
  for mode in 644 600 640; do
    fresh_home
    mkdir -p "$HOME/.claude" "$HOME/.cursor"
    printf '%s\n' '{"env":{"A":"1"}}' > "$(settings_path)"
    printf '%s\n' '{}' > "$(hooks_path)"
    chmod "$mode" "$(settings_path)" "$(hooks_path)"
    run_install claude cursor
    assert_exit 0
    assert_created
    [ "$(file_mode "$(settings_path)")" = "$mode" ] ||
      { echo "settings.json: mode $mode became $(file_mode "$(settings_path)")" >&2; exit 1; }
    [ "$(file_mode "$(hooks_path)")" = "$mode" ] ||
      { echo "hooks.json: mode $mode became $(file_mode "$(hooks_path)")" >&2; exit 1; }
  done
  fresh_home
  run_install claude
  assert_exit 0
  [ "$(file_mode "$(settings_path)")" = 600 ] ||
    { echo "new settings.json has mode $(file_mode "$(settings_path)")" >&2; exit 1; }
  fresh_home
  mkdir -p "$HOME/.claude"
  printf '%s\n' '{}' > "$HOME/real.json"
  chmod 640 "$HOME/real.json"
  ln -s "$HOME/real.json" "$(settings_path)"
  run_install claude
  assert_exit 0
  [ "$(file_mode "$(settings_path)")" = 640 ] ||
    { echo "symlinked settings.json got mode $(file_mode "$(settings_path)")" >&2; exit 1; }
}

test_install_repeated_agent() {
  fresh_home
  run_install claude claude cursor claude
  assert_exit 0
  assert_stdout_trimmed "claude: $(settings_path)
cursor: $(hooks_path)"
  [ "$(grep -c -F -x "$(settings_path)" "$FAKE_LOG/mv")" = 1 ] ||
    { echo "settings.json was written more than once" >&2; cat "$FAKE_LOG/mv" >&2; exit 1; }
  assert_json "$(settings_path)" "$(claude_created)"
  assert_created
}

test_install_claude_merges() {
  fresh_home
  mkdir -p "$HOME/.claude"
  local fixture='{
    "permissions": {"allow": ["Bash(ls:*)"]},
    "env": {"A": "1"},
    "version": 7,
    "hooks": {
      "Stop": [{"hooks": [{"type": "command", "command": "/bin/theirs"}]}],
      "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "/bin/guard"}]}]
    }
  }'
  printf '%s\n' "$fixture" > "$(settings_path)"
  run_install claude
  assert_exit 0
  assert_json "$(settings_path)" "$(with_claude_groups "$fixture")"
}

test_install_claude_idempotent() {
  fresh_home
  mkdir -p "$HOME/.claude"
  local fixture='{"env":{"A":"1"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/bin/theirs"}]}]}}' before
  printf '%s\n' "$fixture" > "$(settings_path)"
  run_install claude
  assert_exit 0
  assert_json "$(settings_path)" "$(with_claude_groups "$fixture")"
  before=$(cat "$(settings_path)")
  run_install claude
  assert_exit 0
  assert_bytes_unchanged "$(settings_path)" "$before"
}

test_install_claude_finds_command_in_any_group() {
  fresh_home
  mkdir -p "$HOME/.claude"
  local fixture groups
  fixture=$(jq -n --arg stop "$CLAUDE_STOP" '{
    hooks: {Stop: [
      {hooks: [{type: "command", command: "/bin/first"}]},
      {matcher: "", hooks: [{type: "command", command: "/bin/theirs"}, {type: "command", command: $stop, timeout: 5}]}
    ]}
  }')
  printf '%s\n' "$fixture" > "$(settings_path)"
  run_install claude
  assert_exit 0
  groups=$(claude_groups)
  assert_json "$(settings_path)" "$(printf '%s' "$fixture" | jq --argjson ours "$groups" '
    .hooks.StopFailure = [$ours.StopFailure]
    | .hooks.Notification = [$ours.Notification]
  ')"
}

test_install_claude_removes_stale() {
  fresh_home
  mkdir -p "$HOME/.claude"
  local q="'" fixture groups before
  fixture=$(jq -n --arg q "$q" '{
    hooks: {
      Stop: [
        {hooks: [{type: "command", command: ($q + "/elsewhere/tmux-agent-notify/bin/notify" + $q + " claude Stop")}]},
        {matcher: "x", hooks: [
          {type: "command", command: ($q + "/old/tmux-cursor-notify/bin/notify" + $q + " claude Stop")},
          {type: "command", command: "/bin/theirs"}
        ]},
        {hooks: []}
      ],
      PreToolUse: [
        {hooks: [{type: "command", command: "/elsewhere/tmux-cursor-notify/bin/notify-on-stop"}]},
        {matcher: "Bash", hooks: [{type: "command", command: "/bin/guard"}]}
      ]
    }
  }')
  printf '%s\n' "$fixture" > "$(settings_path)"
  run_install claude
  assert_exit 0
  groups=$(claude_groups)
  assert_json "$(settings_path)" "$(jq -n --argjson ours "$groups" '{
    hooks: {
      Stop: [
        {matcher: "x", hooks: [{type: "command", command: "/bin/theirs"}]},
        {hooks: []},
        $ours.Stop
      ],
      PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "/bin/guard"}]}],
      StopFailure: [$ours.StopFailure],
      Notification: [$ours.Notification]
    }
  }')"
  before=$(cat "$(settings_path)")
  run_install claude
  assert_exit 0
  assert_bytes_unchanged "$(settings_path)" "$before"
}

test_install_claude_keeps_unrelated() {
  fresh_home
  mkdir -p "$HOME/.claude"
  local q="'" fixture
  fixture=$(jq -n --arg q "$q" --arg bin "$BIN" '{
    hooks: {
      SessionEnd: [{hooks: [{type: "command", command: ($bin + "/notify claude SessionEnd")}]}],
      Stop: [
        {hooks: [{type: "command", command: ($q + "/usr/local/bin/notify" + $q + " claude Stop")}]},
        {hooks: [{type: "command", command: ($q + "/x/tmux-agent-notify-fork/bin/notify" + $q + " claude Stop")}]},
        {hooks: [{type: "command", command: "/x/tmux-agent-notify/other/bin/notify claude Stop"}]},
        {hooks: [{type: "command", command: "/x/other-tool/bin/notify-on-stop"}]}
      ]
    }
  }')
  printf '%s\n' "$fixture" > "$(settings_path)"
  run_install claude
  assert_exit 0
  assert_json "$(settings_path)" "$(with_claude_groups "$fixture")"
}

test_install_claude_keeps_non_object() {
  fresh_home
  mkdir -p "$HOME/.claude"
  local fixture='{"hooks":{"Stop":[null,"x",5,[],{"hooks":"s"},{"hooks":[null,"y",{"command":7}]},{"matcher":"m"}],"Other":"text"}}'
  printf '%s\n' "$fixture" > "$(settings_path)"
  run_install claude
  assert_exit 0
  assert_json "$(settings_path)" "$(with_claude_groups "$fixture")"
}

test_install_claude_invalid() {
  local content
  for content in 'not-json' '[]' 'null' '{"hooks":[]}' '{"hooks":{"Stop":{}}}' '{} {}'; do
    fresh_home
    mkdir -p "$HOME/.claude"
    printf '%s\n' "$content" > "$(settings_path)"
    local before
    before=$(cat "$(settings_path)")
    run_install claude
    if [ "$LAST_STATUS" = 0 ]; then echo "install succeeded for [$content]" >&2; exit 1; fi
    assert_log_contains stderr 'install: '
    assert_bytes_unchanged "$(settings_path)" "$before"
  done
}

test_install_claude_path_with_quote() {
  fresh_home
  local checkout="$HOME/it's here/tmux-agent-notify" copy command before
  mkdir -p "$checkout"
  cp -R "$ROOT/bin" "$checkout/bin"
  copy=$(cd "$checkout/bin" && pwd -P)
  run_capture "$copy/install" claude
  assert_exit 0
  command=$(jq -r '.hooks.Notification[0].hooks[0].command' "$(settings_path)")
  eval "set -- $command"
  if [ $# -ne 3 ] || [ "$1" != "$copy/notify" ] || [ "$2 $3" != 'claude Notification' ]; then
    echo "command does not split back: [$command] gave [$*]" >&2
    exit 1
  fi
  before=$(cat "$(settings_path)")
  run_capture "$copy/install" claude
  assert_exit 0
  assert_bytes_unchanged "$(settings_path)" "$before"
}

test_install_detects_agents() {
  fresh_home
  mkdir -p "$HOME/.claude"
  run_capture "$ROOT/bin/install"
  assert_exit 0
  assert_json "$(settings_path)" "$(claude_created)"
  assert_missing "$HOME/.cursor"
  fresh_home
  mkdir -p "$HOME/.claude" "$HOME/.cursor"
  run_capture "$ROOT/bin/install"
  assert_exit 0
  assert_json "$(settings_path)" "$(claude_created)"
  assert_created
  fresh_home
  run_capture "$ROOT/bin/install"
  assert_exit 1
  assert_log_contains stderr 'install: '
  assert_missing "$HOME/.claude"
  assert_missing "$HOME/.cursor"
}

test_install_unknown_agent() {
  fresh_home
  run_install cursor nosuch
  assert_exit 1
  assert_log_contains stderr 'install: unknown agent: nosuch'
  assert_missing "$HOME/.cursor"
  [ -z "$LAST_STDOUT" ] || { echo "unexpected stdout: [$LAST_STDOUT]" >&2; exit 1; }
}

test_install_invalid_agent_name() {
  local name
  for name in '../x' 'Cursor' '' 'cursor.sh' 'agents/cursor' 'cursor claude'; do
    fresh_home
    run_install claude "$name" cursor
    assert_exit 1
    assert_log_contains stderr 'install: unknown agent: '
    assert_missing "$HOME/.cursor"
    assert_missing "$HOME/.claude"
  done
}

test_install_one_fails_other_continues() {
  fresh_home
  mkdir -p "$HOME/.cursor" "$HOME/.claude"
  printf '%s' 'not-json' > "$(hooks_path)"
  local before
  before=$(cat "$(hooks_path)")
  printf '%s\n' '{"env":{"A":"1"}}' > "$(settings_path)"
  run_install cursor claude
  assert_exit 1
  assert_log_contains stderr 'install: '
  assert_bytes_unchanged "$(hooks_path)" "$before"
  assert_json "$(settings_path)" "$(with_claude_groups '{"env":{"A":"1"}}')"
  assert_stdout_trimmed "claude: $(settings_path)"
}

test_install_prints_agents() {
  fresh_home
  run_install cursor claude
  assert_exit 0
  assert_stdout_trimmed "cursor: $(hooks_path)
claude: $(settings_path)"
}

test_install_claude_mv_fails() {
  fresh_home
  mkdir -p "$HOME/.claude"
  printf '%s\n' '{"env":{"A":"1"}}' > "$(settings_path)"
  local before leftover
  before=$(cat "$(settings_path)")
  export FAKE_MV_EXIT=1
  run_install claude
  assert_exit 1
  assert_bytes_unchanged "$(settings_path)" "$before"
  leftover=$(find "$HOME/.claude" -maxdepth 1 -name 'settings.json.*' 2>/dev/null || true)
  [ -z "$leftover" ] || { echo "temp settings.json.* left behind: $leftover" >&2; exit 1; }
}

test_install_codex_creates() {
  fresh_home
  run_install codex
  assert_exit 0
  assert_json "$(codex_path)" "$(codex_created)"
  [ "$(jq -c '[.. | objects | keys[]] | unique' "$(codex_path)")" = '["PermissionRequest","Stop","command","hooks","type"]' ] ||
    { echo "unexpected keys in $(codex_path)" >&2; cat "$(codex_path)" >&2; exit 1; }
  assert_missing "$HOME/.cursor"
  assert_missing "$HOME/.claude"
  assert_stdout_trimmed "codex: $(codex_path)
$CODEX_NOTE"
  case $CODEX_NOTE in *trust*/hooks*) ;; *) echo "the note does not say how to trust the hooks: [$CODEX_NOTE]" >&2; exit 1 ;; esac
}

test_install_codex_empty_file() {
  fresh_home
  mkdir -p "$HOME/.codex"
  : > "$(codex_path)"
  run_install codex
  assert_exit 0
  assert_json "$(codex_path)" "$(codex_created)"
}

test_install_codex_merges_idempotent() {
  fresh_home
  mkdir -p "$HOME/.codex"
  local fixture before
  fixture='{
    "description": "my hooks",
    "hooks": {
      "Stop": [{"hooks": [{"type": "command", "command": "/bin/theirs"}]}],
      "PermissionRequest": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "/bin/guard"}]}],
      "SessionStart": [{"hooks": [{"type": "command", "command": "/bin/hello"}]}]
    }
  }'
  printf '%s\n' "$fixture" > "$(codex_path)"
  run_install codex
  assert_exit 0
  assert_json "$(codex_path)" "$(with_codex_groups "$fixture")"
  before=$(cat "$(codex_path)")
  run_install codex
  assert_exit 0
  assert_bytes_unchanged "$(codex_path)" "$before"
  assert_stdout_trimmed "codex: $(codex_path)
$CODEX_NOTE"
}

test_install_codex_removes_stale() {
  fresh_home
  mkdir -p "$HOME/.codex"
  local q="'" fixture
  fixture=$(jq -n --arg old "${q}/old/tmux-agent-notify/bin/notify${q} codex Stop" \
    --arg oldp "${q}/old/tmux-agent-notify/bin/notify${q} codex PermissionRequest" '{
    hooks: {
      Stop: [{hooks: [{type: "command", command: $old}, {type: "command", command: "/bin/theirs"}]}],
      PermissionRequest: [{hooks: [{type: "command", command: $oldp}]}]
    }
  }')
  printf '%s\n' "$fixture" > "$(codex_path)"
  run_install codex
  assert_exit 0
  assert_json "$(codex_path)" "$(with_codex_groups '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/bin/theirs"}]}],"PermissionRequest":[]}}')"
}

test_install_codex_invalid() {
  local content before
  for content in 'not-json' '[]' '{"hooks":[]}' '{"hooks":{"Stop":{}}}'; do
    fresh_home
    mkdir -p "$HOME/.codex"
    printf '%s' "$content" > "$(codex_path)"
    before=$(cat "$(codex_path)")
    run_install codex
    assert_exit 1
    assert_log_contains stderr 'install: cannot update'
    assert_bytes_unchanged "$(codex_path)" "$before"
    assert_stdout_trimmed ''
  done
}

test_install_detects_codex() {
  fresh_home
  mkdir -p "$HOME/.codex"
  run_capture "$ROOT/bin/install"
  assert_exit 0
  assert_json "$(codex_path)" "$(codex_created)"
  assert_missing "$HOME/.cursor"
  assert_missing "$HOME/.claude"
  assert_stdout_trimmed "codex: $(codex_path)
$CODEX_NOTE"
  fresh_home
  mkdir -p "$HOME/.claude" "$HOME/.cursor" "$HOME/.codex"
  run_capture "$ROOT/bin/install"
  assert_exit 0
  assert_json "$(codex_path)" "$(codex_created)"
  assert_json "$(settings_path)" "$(claude_created)"
  assert_created
  assert_stdout_trimmed "claude: $(settings_path)
codex: $(codex_path)
$CODEX_NOTE
cursor: $(hooks_path)"
  fresh_home
  mkdir -p "$HOME/.claude" "$HOME/.cursor"
  run_capture "$ROOT/bin/install"
  assert_exit 0
  assert_missing "$HOME/.codex"
  assert_stdout_trimmed "claude: $(settings_path)
cursor: $(hooks_path)"
}

run_tests \
  test_install_creates test_install_empty_object test_install_appends \
  test_install_keeps_non_object test_install_idempotent test_install_registers_approval_idempotent \
  test_install_invalid_json test_install_hooks_json_is_directory test_install_cursor_is_file \
  test_install_mv_fails test_install_via_symlink test_install_rejects_bad_cursor_files \
  test_install_no_jq test_install_cleans_tmp_on_mv_failure test_install_removes_old_entries \
  test_install_removes_old_idempotent test_install_keeps_unrelated test_install_keeps_current_entry \
  test_install_removes_dropped_hooks test_install_claude_creates test_install_claude_empty_file \
  test_install_blank_file test_install_keeps_mode test_install_repeated_agent \
  test_install_claude_merges test_install_claude_idempotent \
  test_install_claude_finds_command_in_any_group test_install_claude_removes_stale \
  test_install_claude_keeps_unrelated test_install_claude_keeps_non_object \
  test_install_claude_invalid test_install_claude_path_with_quote test_install_detects_agents \
  test_install_unknown_agent test_install_invalid_agent_name test_install_one_fails_other_continues \
  test_install_prints_agents test_install_claude_mv_fails test_install_codex_creates \
  test_install_codex_empty_file test_install_codex_merges_idempotent \
  test_install_codex_removes_stale test_install_codex_invalid test_install_detects_codex
