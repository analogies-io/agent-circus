#!/usr/bin/env bash
# The guard against a test that writes the real HOME (the 2026-12-17 incident: a test wrote a
# real ~/.ai-sandbox before its fake home was in place). Every case runs under a stand-in "real"
# HOME, so nothing here can touch the true one. A planted leak must fail the guard.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

t=$(mktemp -d); real="$t/real"; mkdir -p "$real"
H="$REPO_ROOT/tests/ai-sandbox"

# A test that sources the lib and writes under $AI_SANDBOX_ROOT before fake_home: lands in the guard HOME.
cat > "$t/early.sh" <<PLANT
. "$H/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
mkdir -p "\$AI_SANDBOX_ROOT/knowledge"; printf 'REMOTE=x\n' > "\$AI_SANDBOX_CONFIG"
finish
PLANT
out=$(cd "$t" && HOME="$real" bash early.sh 2>&1); rc=$?
assert_eq "an early write through the lib's paths reaches the guard HOME only: the test passes" "$rc" 0
assert_no_file "and the real HOME has no .ai-sandbox" "$real/.ai-sandbox"

# A test that names the real HOME itself: the check in finish fails it.
cat > "$t/leak.sh" <<PLANT
. "$H/harness.sh"
mkdir -p "\$REAL_HOME/.ai-sandbox"; printf 'x\n' > "\$REAL_HOME/.ai-sandbox/config"
finish
PLANT
out=$(cd "$t" && HOME="$real" bash leak.sh 2>&1); rc=$?
assert_ne "a planted write into the real ~/.ai-sandbox fails the test" "$rc" 0
assert_contains "and the report names the real HOME" "$out" "the real HOME is untouched"
rm -rf "${real:?}/.ai-sandbox"

# Probe A: live tools write under the guarded directories (a running sandbox's status, agy's state, a
# build-cache upper, a new project entry) and no test writes anything: the guard stays quiet.
cat > "$t/quiet.sh" <<PLANT
. "$H/harness.sh"
d="\$REAL_HOME"
mkdir -p "\$d/.ai-sandbox/x-agent/status" "\$d/.gemini/antigravity-cli" "\$d/.ai-sandbox/x-agent/build-caches/gradle/upper"
printf 'a\n' > "\$d/.ai-sandbox/x-agent/status/s"; printf 'a\n' > "\$d/.gemini/antigravity-cli/state"
printf 'a\n' > "\$d/.ai-sandbox/x-agent/build-caches/gradle/upper/f"
finish
PLANT
mkdir -p "$real/.ai-sandbox/x-agent" "$real/.gemini/antigravity-cli"
sed -i 's|^d=.*|d="$REAL_HOME"|' "$t/quiet.sh"
# the writes happen after the harness took its digest, as a live tool's would
out=$(cd "$t" && HOME="$real" bash quiet.sh 2>&1); rc=$?
assert_eq "probe A: live writes inside sandbox and agy directories do not trip the guard" "$rc" 0
rm -rf "${real:?}/.ai-sandbox" "${real:?}/.gemini"

# G-2: a suite that leaks and exits before finish is still caught (the check runs from an EXIT trap).
cat > "$t/early-exit.sh" <<PLANT
. "$H/harness.sh"
mkdir -p "\$REAL_HOME/.ai-sandbox"; printf 'x\n' > "\$REAL_HOME/.ai-sandbox/config"
exit 0
PLANT
out=$(cd "$t" && HOME="$real" bash early-exit.sh 2>&1); rc=$?
assert_ne "a leak followed by an exit before finish still fails the suite" "$rc" 0
assert_contains "and says so" "$out" "the real HOME is untouched"
rm -rf "${real:?}/.ai-sandbox"

# G-3: the other host paths the toolchain writes are watched too.
for leak in ".claude/agents/x.md" ".gitignore" ".config/Antigravity/x" ".antigravity-x/y" ".agents/skills/foo/SKILL.md" ".ai-sandbox/knowledge/config"; do
    cat > "$t/leak2.sh" <<PLANT
. "$H/harness.sh"
mkdir -p "\$(dirname "\$REAL_HOME/$leak")"; printf 'x\n' > "\$REAL_HOME/$leak"
finish
PLANT
    out=$(cd "$t" && HOME="$real" bash leak2.sh 2>&1); rc=$?
    assert_ne "a planted write to ~/$leak fails the test" "$rc" 0
    rm -rf "${real:?}/.claude" "${real:?}/.gitignore" "${real:?}/.config" "${real:?}"/.antigravity-x "${real:?}/.agents" "${real:?}/.ai-sandbox"
done

# R2-1: a suite that sets its own EXIT trap replaces the harness's check; it must call _home_guard_check in it.
bad=""
for f in "$H"/test-*.sh; do
    grep -E "^[^#]*\btrap .*EXIT" "$f" | grep -v '_home_guard_check' >/dev/null && bad="$bad $(basename "$f")"
done
assert_eq "every suite that sets an EXIT trap calls _home_guard_check in it" "${bad# }" ""

# run-tests.sh: a suite that does not use the harness and writes the HOME it was given.
mkdir -p "$t/rt/tests/ai-sandbox" "$t/rt/bin/ai"
cp "$H/run-tests.sh" "$H/home-guard.sh" "$t/rt/tests/ai-sandbox/"; cp "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh" "$t/rt/bin/ai/"
printf '#!/usr/bin/env bash\nmkdir -p "$HOME/.ai-sandbox"; echo leak > "$HOME/.ai-sandbox/config"\n' > "$t/rt/tests/ai-sandbox/test-leaky.sh"
out=$(cd "$t/rt" && env -u AI_SANDBOX_ROOT HOME="$real" bash tests/ai-sandbox/run-tests.sh 2>&1); rc=$?
assert_ne "run-tests.sh fails when a suite writes the real HOME" "$rc" 0
assert_contains "and names the suite" "$out" "test-leaky.sh changed the real HOME"
rm -rf "$t"
finish
