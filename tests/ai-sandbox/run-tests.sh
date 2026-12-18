#!/usr/bin/env bash
# Runs every test-*.sh and reports a combined result.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# C-INSTALL: a host entry point; not from a tree a sandbox can write.
. "$here/../../bin/ai/ai-sandbox-lib.sh"
ai_sandbox_refuse_writable_self "${BASH_SOURCE[0]}" || exit 3
. "$here/home-guard.sh"
rc=0
for t in "$here"/test-*.sh; do
    printf '\n# %s\n' "$(basename "$t")"
    before=$(home_guard_digest "$HOME")
    bash "$t" || rc=1
    # Covers the tests that do not source harness.sh as well.
    [ "$before" = "$(home_guard_digest "$HOME")" ] || { printf 'not ok - %s changed the real HOME\n' "$(basename "$t")" >&2; rc=1; }
done
[ "$rc" -eq 0 ] && printf '\nALL SUITES PASSED\n' || printf '\nSOME SUITES FAILED\n' >&2
exit "$rc"
