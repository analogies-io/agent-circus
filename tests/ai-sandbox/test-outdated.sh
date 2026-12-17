#!/usr/bin/env bash
# C-RECREATE, `create-ai-sandbox.sh --outdated` (O-OUT, O-A16): every stale or outdated sandbox is
# re-created with its remembered options and left stopped; a running or locked one, an orphan and an
# unstamped one are named and left alone; one failure does not stop the rest; one ssh-agent for the
# whole run, the integrator's sandbox last.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
export DOCKER_STUB_IMAGES="ai-sandbox:base-u$(id -u) ai-sandbox:base-gui-u$(id -u)"
CREATE="$REPO_ROOT/bin/ai/create-ai-sandbox.sh"
PTY="$REPO_ROOT/tests/ai-sandbox/pty-run.py"
touch "$HOME/.bashrc"
want=$(ai_sandbox_generation_hash "$AI_SANDBOX_ROOT/installed/current")
mk() { mkdir -p "$tmp/work/$1"; echo "$tmp/work/$1"; }   # a project directory
gen() { ai_sandbox_env_value "$(ai_sandbox_dir_for "$1")" SANDBOX_GENERATION; }

# --- the options: no project and no other option --------------------------------------------------
out=$(bash "$CREATE" --outdated "$tmp" 2>&1); rc=$?
assert_eq "--outdated with a project is refused with 2" "$rc" 2
assert_contains "and says why" "$out" "--outdated takes no project and no other option"
out=$(bash "$CREATE" --outdated --memory=3 2>&1); rc=$?
assert_eq "--outdated with another option is refused with 2" "$rc" 2
assert_contains "the usage names --outdated" "$(bash "$CREATE" --help)" "--outdated"

# --- the sandboxes ---------------------------------------------------------------------------------
Z=$(mk z); A=$(mk a); B=$(mk b); D=$(mk d); O=$(mk o); U=$(mk u); F=$(mk f)
bash "$CREATE" --display=none "$Z" >"$tmp/out" 2>&1 || { echo "create Z failed"; tail "$tmp/out"; }
for p in "$A" "$B" "$D" "$O" "$U"; do
    if [ "$p" = "$A" ]; then extra="--memory=3"; else extra=""; fi
    bash "$CREATE" --display=none --no-start $extra "$p" >"$tmp/out" 2>&1 || { echo "create $p failed"; tail "$tmp/out"; }
done
bash "$CREATE" --display=none --no-start --with-docker "$F" >"$tmp/out" 2>&1 || { echo "create F failed"; tail "$tmp/out"; }
assert_eq "setup: Z is current" "$(gen "$Z")" "$want"
# Z's image is current, so a --no-start create records the generation; what an older revision's create made
# has none: drop the key of the ones meant to be outdated (F's image does not exist, so it is outdated anyway).
for p in "$A" "$B" "$D" "$O" "$U"; do ai_sandbox_env_unset "$(ai_sandbox_dir_for "$p")" SANDBOX_GENERATION; done
assert_eq "setup: A is outdated" "$(gen "$A")" ""
assert_eq "setup: F is outdated (no image of its kind)" "$(gen "$F")" ""
rm -rf "${O:?}"
dU=$(ai_sandbox_dir_for "$U"); rm -f "$dU/project-path"; sed -i '/^SANDBOX_PROJECT_DIR=/d' "$dU/.env"; sed -i '/working_dir:/d' "$dU/docker-compose.yml"   # ai-sandbox-migrate would restore the stamp from it
dA=$(ai_sandbox_dir_for "$A"); mem_before=$(ai_sandbox_env_value "$dA" SANDBOX_MEMORY_GB)
assert_eq "setup: A remembers 3 GB" "$mem_before" 3
# every container but D's is stopped
: > "$DOCKER_STUB_LOG.stopped"
for p in "$Z" "$A" "$B" "$O" "$U" "$F"; do basename "$(ai_sandbox_dir_for "$p")" >> "$DOCKER_STUB_LOG.stopped"; done
export DOCKER_STUB_RUNNING=true
cp -a "$(ai_sandbox_dir_for "$D")/.env" "$tmp/D.env"; cp -a "$dU/.env" "$tmp/U.env"; cp -a "$(ai_sandbox_dir_for "$Z")/.env" "$tmp/Z.env"

# --- docker unreachable: refused before any sandbox is taken --------------------------------------------
: > "$DOCKER_STUB_LOG"
out=$(DOCKER_STUB_NO_DAEMON=1 bash "$CREATE" --outdated 2>&1); rc=$?
assert_eq "docker unreachable: exit 1" "$rc" 1
assert_eq "and no sandbox was touched" "$(gen "$A")" ""

# M-4: a stray AI_SANDBOX_BULK_CHILD (no run holds the lock) fails before any write
out=$(AI_SANDBOX_BULK_CHILD=1 bash "$CREATE" "$A" 2>&1 </dev/null); rc=$?
assert_ne "a stray AI_SANDBOX_BULK_CHILD dies" "$rc" 0
assert_contains "and says why" "$out" "no bulk run holds the lock"
assert_eq "and A was not touched" "$(ai_sandbox_env_value "$dA" SANDBOX_GENERATION)" ""

# --- the run: one failure (F's image build) does not stop the rest ----------------------------------------
: > "$DOCKER_STUB_LOG"
out=$(DOCKER_STUB_BUILD_FAIL=1 DOCKER_STUB_LOCK_PROBE=1 bash "$CREATE" --outdated 2>&1 </dev/null); rc=$?
assert_eq "one failed re-creation: exit 1" "$rc" 1
assert_eq "A is re-created: its generation is the installed one" "$(gen "$A")" "$want"
assert_eq "B is re-created" "$(gen "$B")" "$want"
assert_eq "O-A16: A keeps its remembered memory size" "$(ai_sandbox_env_value "$dA" SANDBOX_MEMORY_GB)" 3
# M-3: while F's child runs (its image build), the run holds F's lock and the child's process holds no descriptor on it.
fn=$(basename "$(ai_sandbox_dir_for "$F")")
assert_contains "the run holds the sandbox's lock through its child" "$(cat "$DOCKER_STUB_LOG.lockprobe")" "$fn held inherited-fds=0"
assert_eq "the closing lines name the failed sandbox" "$(printf '%s\n' "$out" | grep -c "^  Failed (re-run create-ai-sandbox.sh --outdated): $fn")" 1
assert_eq "and the one in use" "$(printf '%s\n' "$out" | grep -c "^  In use (stop them, then run again): $(basename "$(ai_sandbox_dir_for "$D")")")" 1
assert_eq "F failed and stays outdated, so the next run takes it" "$(gen "$F")" ""
assert_contains "F is reported as failed" "$out" "$(basename "$(ai_sandbox_dir_for "$F")"): FAILED"
assert_contains "A is reported as re-created and left stopped" "$out" "$(basename "$dA"): re-created, left stopped"
assert_contains "D (running) is named in use" "$out" "$(basename "$(ai_sandbox_dir_for "$D")"): in use: stop it, then run this again"
assert_eq "D's .env is untouched" "$(cat "$(ai_sandbox_dir_for "$D")/.env")" "$(cat "$tmp/D.env")"
assert_contains "the orphan is skipped and named" "$out" "its project $O is gone"
assert_contains "the unstamped one is skipped and named with the create command" "$out" "records no project: run create-ai-sandbox.sh <project dir>"
echo "$out" > "$tmp/run1.out"
assert_eq "U is untouched" "$(cat "$dU/.env")" "$(cat "$tmp/U.env")"
assert_eq "the current Z is untouched" "$(cat "$(ai_sandbox_dir_for "$Z")/.env")" "$(cat "$tmp/Z.env")"
log=$(stub_docker_log)
case "$log" in
    *" up -d"*) TESTS_RUN=$((TESTS_RUN+1)); _fail "nothing is started" "$log" ;;
    *) TESTS_RUN=$((TESTS_RUN+1)); _pass "nothing is started: no compose up in the run" ;;
esac
assert_eq "the sandboxes are left stopped" "$(grep -c "^$(basename "$dA")$" "$DOCKER_STUB_LOG.stopped")" 1
# M-6 (O-A16): the next start of A runs compose up on an env_file that holds the new key, which is what makes
# compose replace the container (the bulk child itself runs no up).
rm -f "$DOCKER_STUB_LOG.up-env"
(cd "$A" && bash "$REPO_ROOT/bin/ai/ai-sandbox" true >/dev/null 2>&1)
assert_eq "O-A16: the next start of A brings up with the new generation in the env_file" \
    "$(sed -n 's/^SANDBOX_GENERATION=//p' "$DOCKER_STUB_LOG.up-env" 2>/dev/null)" "$want"

# --- a lock held elsewhere: in use ----------------------------------------------------------------------------
dB=$(ai_sandbox_dir_for "$B")
ai_sandbox_env_unset "$dB" SANDBOX_GENERATION
export DOCKER_STUB_IMAGES="$DOCKER_STUB_IMAGES ai-sandbox:docker-u$(id -u)"   # what a successful build leaves
setsid bash -c 'exec 8>"$1"; flock 8; sleep 60' _ "$dB/build-caches/.lock" & holder=$!
for _ in $(seq 100); do ( exec 9<"$dB/build-caches/.lock"; flock -n 9 ) || break; sleep 0.1; done   # until the holder has it
out=$(bash "$CREATE" --outdated 2>&1 </dev/null); rc=$?
assert_contains "a sandbox whose lock is held is named in use" "$out" "$(basename "$dB"): in use: stop it, then run this again"
assert_eq "and left outdated" "$(ai_sandbox_env_value "$dB" SANDBOX_GENERATION)" ""
assert_eq "F was built this time and re-created (the knob is off)" "$(gen "$F")" "$want"
kill -- "-$holder" 2>/dev/null; wait "$holder" 2>/dev/null

# --- nothing to do ---------------------------------------------------------------------------------------------------
out=$(bash "$CREATE" --outdated 2>&1 </dev/null); rc=$?
assert_eq "B is taken once the lock is free: exit 0" "$rc" 0
assert_eq "B is current" "$(gen "$B")" "$want"
out=$(bash "$CREATE" --outdated 2>&1 </dev/null); rc=$?
assert_eq "nothing left to take (D is in use): exit 0" "$rc" 0
assert_contains "the run says there was nothing to do" "$out" "Nothing to re-create"

[ -z "${KEEP:-}" ] && rm -rf "${tmp:?}"

# --- knowledge: one ssh-agent for the whole run, the key added once, the integrator last --------------------------
unset DOCKER_STUB_RUNNING DOCKER_STUB_BUILD_FAIL
fake_home >/dev/null; tmp="$FAKE_HOME_DIR"; . "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
export DOCKER_STUB_IMAGES="ai-sandbox:base-u$(id -u)"
touch "$HOME/.bashrc"
P1=$(mk p1); P2=$(mk p2); P3=$(mk p3)
for p in "$P1" "$P2" "$P3"; do bash "$CREATE" --display=none --no-start "$p" >/dev/null 2>&1; done
git init -q --bare "$tmp/k.git"
export SSH_STUB_LOADED="$tmp/ssh-loaded" SSH_STUB_AGENT="$tmp/ssh-agent.sock" SSH_STUB_LOG="$tmp/ssh.log" SSH_STUB_KEY="$tmp/id_test"
: > "$SSH_STUB_KEY"; : > "$SSH_STUB_LOG"; rm -f "$SSH_STUB_LOADED" "$SSH_STUB_AGENT"
mkdir -p "$AI_KNOWLEDGE_ROOT"
printf 'REMOTE=ssh://stub%s\nINTEGRATOR=%s\n' "$tmp/k.git" "$P1" > "$AI_KNOWLEDGE_CONFIG"   # the first sandbox is the integrator's
unset SSH_AUTH_SOCK
python3 "$PTY" --timeout 180 -- bash "$CREATE" --outdated > "$tmp/pty.out" 2>&1; rc=$?
assert_eq "knowledge, at a terminal: exit 0" "$rc" 0
n1=$(basename "$(ai_sandbox_dir_for "$P1")"); n2=$(basename "$(ai_sandbox_dir_for "$P2")"); n3=$(basename "$(ai_sandbox_dir_for "$P3")")
order=$(grep -o -E "^  (${n1}|${n2}|${n3}): re-created" "$tmp/pty.out" | sed 's/^  \([^:]*\):.*/\1/' | tr '\n' ' ')
assert_eq "the integrator's sandbox is re-created last" "$(printf '%s\n' $order | tail -1)" "$n1"
assert_eq "all three were re-created" "$(printf '%s' "$order" | wc -w)" 3
assert_eq "one ssh-agent was started for the whole run" "$(grep -c '^ssh-agent -s' "$SSH_STUB_LOG")" 1
assert_eq "the key was added once, not once per sandbox" "$(grep -c '^ssh-add [^-]' "$SSH_STUB_LOG")" 1
assert_eq "T08-R1-1: into the run's own agent without a lifetime (no -t)" "$(grep -c '^ssh-add -t' "$SSH_STUB_LOG")" 0
assert_eq "the agent was killed once, at the end" "$(grep -c '^ssh-agent -k' "$SSH_STUB_LOG")" 1
assert_no_file "and is gone" "$SSH_STUB_AGENT"
# the run's own agent is stopped at its end, and a run with nothing to do says it plainly
out=$(bash "$CREATE" --outdated 2>&1 </dev/null)
assert_contains "M-1: a clean run has no '(0 skipped' suffix" "$out" "Nothing to re-create."
# without a terminal this run starts no agent of its own
rm -f "$SSH_STUB_LOADED"; : > "$SSH_STUB_LOG"
for p in "$P1" "$P2" "$P3"; do ai_sandbox_env_unset "$(ai_sandbox_dir_for "$p")" SANDBOX_GENERATION; done
bash "$CREATE" --outdated >/dev/null 2>&1 </dev/null
assert_eq "without a terminal no agent is started by the run" "$(grep -c '^ssh-agent -s' "$SSH_STUB_LOG")" 0

[ -z "${KEEP:-}" ] && rm -rf "${tmp:?}"
finish
