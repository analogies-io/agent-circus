#!/usr/bin/env bash
# Minimal assert library. No framework is available in this environment.
# C-INSTALL: a test file is a host entry point and refuses, before fake_home replaces HOME,
# to run from a tree a sandbox can write. In a subshell: the lib's variables stay out of
# the test's shell.
( . "$(dirname "${BASH_SOURCE[0]}")/../../bin/ai/ai-sandbox-lib.sh" \
    && ai_sandbox_refuse_writable_self "${BASH_SOURCE[0]}" ) || exit 3
# The real HOME is never a test's HOME: the lib computes AI_SANDBOX_ROOT and the paths below it
# from HOME when it is sourced, so a test that sources it (or runs a command) before fake_home
# would otherwise write the user's real ~/.ai-sandbox. From here HOME is a throwaway guard
# directory; finish() fails the test when the real one changed anyway (a path hard-coded
# elsewhere). REAL_HOME is kept for that check only.
. "$(dirname "${BASH_SOURCE[0]}")/home-guard.sh"
REAL_HOME=${REAL_HOME:-$HOME}
HOME_GUARD_BEFORE=$(home_guard_digest "$REAL_HOME")
HOME_GUARD_TMP=$(mktemp -d); HOME="$HOME_GUARD_TMP/guard-home"; mkdir -p "$HOME"; export HOME
# The check runs when the suite ends, whichever way: a suite that exits before finish() is checked too.
_home_guard_check() {
    local after; after=$(home_guard_digest "$REAL_HOME")
    rm -rf "${HOME_GUARD_TMP:?}"
    [ "$after" = "$HOME_GUARD_BEFORE" ] && return 0
    printf 'not ok - the real HOME is untouched\n        changed under %s: %s\n' "$REAL_HOME" \
        "$(diff <(printf '%s\n' "$HOME_GUARD_BEFORE") <(printf '%s\n' "$after") | head -5 | tr '\n' ';')" >&2
    return 1
}
trap '_rc=$?; _home_guard_check || _rc=1; exit $_rc' EXIT
unset AI_SANDBOX_ROOT AI_SANDBOX_CONFIG AI_KNOWLEDGE_ROOT AI_KNOWLEDGE_RENDER
TESTS_RUN=0
TESTS_FAILED=0

_fail() {
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf 'not ok %d - %s\n' "$TESTS_RUN" "$1" >&2
    printf '        %s\n' "$2" >&2
}
_pass() { printf 'ok %d - %s\n' "$TESTS_RUN" "$1"; }

assert_eq() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [ "$2" = "$3" ]; then _pass "$1"
    else _fail "$1" "expected '$3', got '$2'"; fi
}
assert_ne() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [ "$2" != "$3" ]; then _pass "$1"
    else _fail "$1" "expected something other than '$3'"; fi
}
assert_contains() {
    TESTS_RUN=$((TESTS_RUN + 1))
    case "$2" in
        *"$3"*) _pass "$1" ;;
        *)      _fail "$1" "expected to contain '$3', got '$2'" ;;
    esac
}
assert_file() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [ -e "$2" ]; then _pass "$1"; else _fail "$1" "missing path: $2"; fi
}
# The sandbox's SDKMAN farm is symlinks whose targets are container paths, so
# they dangle when read from the host: -e follows the link and reports nothing
# there, which makes it silently blind to both presence and absence.
assert_link() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [ ! -L "$2" ]; then _fail "$1" "not a symlink: $2"
    elif [ "$(readlink "$2")" != "$3" ]; then
        _fail "$1" "expected link to '$3', got '$(readlink "$2")'"
    else _pass "$1"; fi
}
assert_no_link() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [ -L "$2" ] || [ -d "$2" ]; then _fail "$1" "still present: $2"
    else _pass "$1"; fi
}
assert_no_file() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [ ! -e "$2" ]; then _pass "$1"; else _fail "$1" "path should not exist: $2"; fi
}

# A snapshot of a tree for the tests that plant a link into a trap: every entry's type, link target, content hash
# and mode, so a write, a chmod or a replacement through a link changes it. One definition for the link tests (L11).
snap() { ( cd "$1" && find . | LC_ALL=C sort | while IFS= read -r f; do   # modes too: a chmod through a link is a write
    if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"; elif [ -f "$f" ]; then printf '%s %s %s\n' "$f" "$(stat -c %a "$f")" "$(sha256sum < "$f")"; else printf '%s %s\n' "$f" "$(stat -c %a "$f")"; fi; done ); }

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# A throwaway HOME with the stub docker first on PATH.
#
# Command substitution forks a subshell, so `tmp=$(fake_home)` cannot make the
# exports below visible to the calling shell -- only the printed path survives
# that. That is harmless for a suite that only compares $AI_SANDBOX_ROOT
# against itself, but a suite that shells out to create-ai-sandbox.sh needs
# the real isolation, so call this directly (`fake_home`, no `$()`) and read
# $FAKE_HOME_DIR for the temp dir; the printed value keeps working for
# existing `tmp=$(fake_home)` callers that don't need the exports.
fake_home() {
    local tmp
    tmp=$(mktemp -d)
    export HOME="$tmp/home"
    export AI_SANDBOX_ROOT="$HOME/.ai-sandbox"
    export DOCKER_STUB_LOG="$tmp/docker.log"
    export PATH="$REPO_ROOT/tests/ai-sandbox/stub:$PATH"
    mkdir -p "$HOME" "$AI_SANDBOX_ROOT"
    : > "$DOCKER_STUB_LOG"
    # The host's memory budget, which ai-sandbox-install writes on a real host;
    # without it create-ai-sandbox.sh and every start are refused.
    printf 'AI_SANDBOX_MEMORY_BUDGET_GB=18\n' > "$AI_SANDBOX_ROOT/config"
    # The installed revision create needs (C-INSTALL): revision "test" is a copy of this
    # repository's bin/ai and tools, writable for the test (a test may overwrite what it
    # runs), and ~/.ai-sandbox/bin is the link ai-sandbox-install makes, so the commands a
    # test runs from $AI_SANDBOX_ROOT/bin are the repository's own text.
    mkdir -p "$AI_SANDBOX_ROOT/installed/rev/test/bin"
    cp -a "$REPO_ROOT/bin/ai" "$AI_SANDBOX_ROOT/installed/rev/test/bin/ai"
    cp -a "$REPO_ROOT/tools" "$AI_SANDBOX_ROOT/installed/rev/test/tools"
    chmod -R u+w "$AI_SANDBOX_ROOT/installed/rev/test"
    ln -s rev/test "$AI_SANDBOX_ROOT/installed/current"
    ln -s installed/current/bin/ai "$AI_SANDBOX_ROOT/bin"
    FAKE_HOME_DIR="$tmp"
    printf '%s' "$tmp"
}

stub_docker_log() { cat "$DOCKER_STUB_LOG"; }

finish() {
    printf '\n%d run, %d failed\n' "$TESTS_RUN" "$TESTS_FAILED"
    [ "$TESTS_FAILED" -eq 0 ]
}
