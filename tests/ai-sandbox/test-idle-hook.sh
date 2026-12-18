#!/usr/bin/env bash
# The idle-handover hook program bin/ai/idle-handover (tools/idle_handover): a hook must never
# block the lead, so with no tools directory or unreadable input it exits 0 with no output;
# the timer's wake is exit 2 with the text on stderr; `prompt` prints nothing.
# Also: the installed Claude Code still has the hook option asyncRewake the design rests on.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

prog="$REPO_ROOT/bin/ai/idle-handover"
fake_home >/dev/null; t="$FAKE_HOME_DIR"
export CLAUDE_CONFIG_DIR="$t/cfg" IDLE_HANDOVER_TEST_SECONDS=0.2 CLAUDE_CODE_ENTRYPOINT=cli
# run <program> <args...>, stdin from $in: stdout in $out, stderr in $err, status in $rc
run() { out=$(bash "$@" <<<"$in" 2>"$t/err"; echo "rc=$?"); rc=${out##*rc=}; out=${out%rc=*}; err=$(cat "$t/err"); }

mkdir -p "$t/proj/s1"
sid=s1
printf '%s\n' '{"type":"assistant","message":{"usage":{"input_tokens":300000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0},"content":[{"type":"text","text":"x"}]}}' > "$t/proj/$sid.jsonl"
stop_in='{"session_id":"s1","transcript_path":"'"$t"'/proj/s1.jsonl","hook_event_name":"Stop"}'

in="$stop_in"; run "$prog" stop
assert_eq "stop at 300k tokens: waits, then exits 2 (the wake)" "$rc" 2
assert_eq "stop prints nothing on stdout" "$out" ""
assert_contains "stop's wake text is on stderr" "$err" "process note"

in='{"session_id":"s1","prompt":"hello"}'; run "$prog" prompt
assert_eq "prompt: exit 0" "$rc" 0
assert_eq "prompt: no output at all" "$out$err" ""
assert_eq "prompt cleared the state" "$(ls "$t/cfg/idle-handover")" ""

for bad in "" "not json" "[]"; do
    in="$bad"; run "$prog" stop;   assert_eq "stop with stdin '$bad': exit 0, no output" "$rc|$out|$err" "0||"
    in="$bad"; run "$prog" prompt; assert_eq "prompt with stdin '$bad': exit 0, no output" "$rc|$out|$err" "0||"
done
in="$stop_in"; run "$prog" nonsense; assert_eq "an unknown subcommand: exit 0" "$rc|$out|$err" "0||"

# print mode (claude -p, the Agent SDK) must not hold the run for the idle time
in="$stop_in"; CLAUDE_CODE_ENTRYPOINT=sdk-cli run "$prog" stop
assert_eq "print mode (sdk-cli): exit 0, no wait, no output" "$rc|$out|$err" "0||"

# no tools directory beside the program and none in ~/tools: exit 0, silent (never blocks the lead)
mkdir -p "$t/ctx"; cp "$prog" "$t/ctx/"
in="$stop_in"; run "$t/ctx/idle-handover" stop
assert_eq "no tools directory: exit 0 and silent" "$rc|$out|$err" "0||"
# the image's copy: ~/tools holds the module
cp -a "$REPO_ROOT/tools" "$HOME/tools"
in="$stop_in"; run "$t/ctx/idle-handover" stop
assert_eq "the image's copy with ~/tools runs the timer" "$rc" 2
rm -rf "$HOME/tools"

# Release check: the design needs the hook option asyncRewake; a Claude Code release that drops it
# makes the Stop entry a plain hook that never wakes the lead. The binary is large, so this runs here only.
bin=$(readlink -f "$(command -v claude 2>/dev/null)" 2>/dev/null || true)
if [ -n "$bin" ] && [ -f "$bin" ] && [ ! -x "$bin" -o "$(head -c2 "$bin")" != "#!" ]; then
    assert_eq "the installed Claude Code binary knows asyncRewake" "$(LC_ALL=C /usr/bin/grep -a -F -q asyncRewake "$bin"; echo $?)" 0
else
    pkg=/usr/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe
    if [ -f "$pkg" ]; then
        assert_eq "the installed Claude Code binary knows asyncRewake" "$(LC_ALL=C /usr/bin/grep -a -F -q asyncRewake "$pkg"; echo $?)" 0
    else
        echo "skip - no Claude Code binary found here; asyncRewake not checked"
    fi
fi

finish
