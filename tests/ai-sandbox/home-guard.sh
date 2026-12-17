#!/usr/bin/env bash
# One definition of what the test suite must never touch in the real HOME: the files a host's
# user owns and the install, the doctor and the create write (~/.ai-sandbox, the bashrc block,
# the Claude settings, the agent stores). Sourced by harness.sh and run-tests.sh.
# ~/.claude is watched only at the two files the lib writes: a live agent writes the rest of it.
HOME_GUARD_PATHS=(.ai-sandbox .bashrc .gemini .agents .claude/settings.json .claude/CLAUDE.md)

# Prints a stable digest of the guarded paths under $1 (type, mode, size, mtime, link target).
home_guard_digest() {
    local root=$1 p
    for p in "${HOME_GUARD_PATHS[@]}"; do
        [ -e "$root/$p" ] || [ -L "$root/$p" ] || { printf '%s absent\n' "$p"; continue; }
        find "$root/$p" -printf '%p %y %m %s %T@ %l\n' 2>/dev/null | LC_ALL=C sort
    done
}
