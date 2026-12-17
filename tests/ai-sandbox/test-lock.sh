#!/usr/bin/env bash
# C-RECREATE: every host path that starts a container takes the per-sandbox lock
# (<sandbox dir>/build-caches/.lock) always, also for a sandbox without build caches, and checks the
# sandbox's files under it. A held lock holds the start back; a running sandbox is entered without it.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
export DOCKER_STUB_IMAGES="ai-sandbox:base-u$(id -u) ai-sandbox:base-gui-u$(id -u) ai-sandbox:docker-u$(id -u) ai-sandbox:docker-gui-u$(id -u)"
proj="$tmp/work/p"; mkdir -p "$proj"; touch "$HOME/.bashrc"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$proj" >"$tmp/c.out" 2>&1 || cat "$tmp/c.out"
dir=$(ai_sandbox_dir_for "$proj"); name=$(basename "$dir")
# a sandbox without build caches: the case the lock did not cover before
ai_sandbox_env_unset "$dir" SANDBOX_BUILD_CACHES
assert_eq "the sandbox has no build caches" "$(ai_sandbox_caches_enabled "$dir" && echo yes || echo no)" no
lock="$dir/build-caches/.lock"; mkdir -p "$dir/build-caches"

# hold the lock for a while, as the bulk run does for a sandbox it re-creates
# The holder writes a marker once it holds the lock; the test polls for it (no fixed wait).
hold() {
    rm -f "$tmp/held"
    flock "$lock" bash -c ': > "$1"; sleep "$2"' _ "$tmp/held" "$1" & HOLDER=$!
    local i; for i in $(seq 1 100); do [ -e "$tmp/held" ] && return 0; sleep 0.1; done
    echo "hold: the lock was not taken" >&2; return 1
}

# --- ai-sandbox -------------------------------------------------------------------------------
: > "$DOCKER_STUB_LOG"; hold 4
( cd "$proj" && DOCKER_STUB_RUNNING=false bash "$AI_SANDBOX_ROOT/bin/ai-sandbox" true >"$tmp/s.out" 2>&1 ) & SP=$!
sleep 1.5
assert_eq "ai-sandbox waits for a held lock: no compose up yet" "$(grep -c ' up' "$DOCKER_STUB_LOG")" 0
wait $HOLDER; wait $SP
assert_eq "and starts once it is free" "$(grep -c ' up' "$DOCKER_STUB_LOG")" 1

# its checks run under the lock: a missing image is refused only after the lock is free
: > "$DOCKER_STUB_LOG"; hold 4
( cd "$proj" && DOCKER_STUB_IMAGES="" DOCKER_STUB_RUNNING=false bash "$AI_SANDBOX_ROOT/bin/ai-sandbox" true >"$tmp/s2.out" 2>&1 ) & SP=$!
sleep 1.5
assert_eq "a refusal (missing image) is not decided before the lock is taken" "$(cat "$tmp/s2.out")" ""
wait $HOLDER; wait $SP
assert_contains "it comes once the lock is free" "$(cat "$tmp/s2.out")" "needs the image"

# a running sandbox is entered without the lock
: > "$DOCKER_STUB_LOG"; hold 4
( cd "$proj" && DOCKER_STUB_RUNNING=true bash "$AI_SANDBOX_ROOT/bin/ai-sandbox" true >"$tmp/s3.out" 2>&1 ) & SP=$!
sleep 1.5
assert_contains "a running sandbox is entered while the lock is held" "$(cat "$DOCKER_STUB_LOG")" "exec"
wait $HOLDER; wait $SP

# --- ai-sandbox-restart --------------------------------------------------------------------------
: > "$DOCKER_STUB_LOG"; hold 4
( cd "$proj" && DOCKER_STUB_RUNNING=false bash "$AI_SANDBOX_ROOT/bin/ai-sandbox-restart" >"$tmp/r.out" 2>&1 ) & RP=$!
sleep 1.5
assert_eq "restart waits for a held lock: no compose down yet" "$(grep -c ' down' "$DOCKER_STUB_LOG")" 0
wait $HOLDER; wait $RP
assert_eq "and restarts once it is free" "$(grep -c ' down' "$DOCKER_STUB_LOG")" 1
assert_eq "with its compose up" "$(grep -c ' up' "$DOCKER_STUB_LOG")" 1

# --- create's start ---------------------------------------------------------------------------
: > "$DOCKER_STUB_LOG"; hold 4
( DOCKER_STUB_RUNNING=false bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$proj" >"$tmp/c2.out" 2>&1 ) & CP=$!
sleep 1.5
assert_eq "create waits for a held lock: no compose up yet" "$(grep -c ' up' "$DOCKER_STUB_LOG")" 0
wait $HOLDER; wait $CP
assert_eq "and starts once it is free" "$(grep -c ' up' "$DOCKER_STUB_LOG")" 1

# --- the lock does not outlive a start (no descriptor left to a child) ----------------------------
assert_eq "after the starts the lock is free" "$(flock -n "$lock" true && echo free || echo held)" free

rm -rf "$tmp"
finish
