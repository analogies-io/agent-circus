#!/usr/bin/env bash
# The guard against a test that writes the real HOME (the 2026-12-17 incident: a test wrote a
# real ~/.ai-sandbox before its fake home was in place). Every case runs under a stand-in "real"
# HOME, so nothing here can touch the true one. A planted leak must fail the guard.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

t=$(mktemp -d); real="$t/real"; mkdir -p "$real"
export REAL_HOME_STANDIN="$real"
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

# run-tests.sh: a suite that does not use the harness and writes the HOME it was given.
mkdir -p "$t/rt/tests/ai-sandbox" "$t/rt/bin/ai"
cp "$H/run-tests.sh" "$H/home-guard.sh" "$t/rt/tests/ai-sandbox/"; cp "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh" "$t/rt/bin/ai/"
printf '#!/usr/bin/env bash\nmkdir -p "$HOME/.ai-sandbox"; echo leak > "$HOME/.ai-sandbox/config"\n' > "$t/rt/tests/ai-sandbox/test-leaky.sh"
out=$(cd "$t/rt" && env -u AI_SANDBOX_ROOT HOME="$real" bash tests/ai-sandbox/run-tests.sh 2>&1); rc=$?
assert_ne "run-tests.sh fails when a suite writes the real HOME" "$rc" 0
assert_contains "and names the suite" "$out" "test-leaky.sh changed the real HOME"
rm -rf "$t"
finish
