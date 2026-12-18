#!/usr/bin/env bash
# One definition of what the test suite must never touch in the real HOME: the files the install,
# the doctor, create and ai-knowledge write on a host. Sourced by harness.sh and run-tests.sh.
# Only the toolchain's own entries, at fixed depth: live tools (a running sandbox's status and
# build-cache uppers, agy's state under ~/.gemini, a live agent's ~/.claude) write below these
# paths all the time and must not trip the guard.

# Entries watched by existence, type, link target and, for a file, content.
HOME_GUARD_ENTRIES=(
    .bashrc .gitignore .claude/settings.json .claude/CLAUDE.md .gemini/GEMINI.md
    .ai-sandbox/config .ai-sandbox/knowledge/config .ai-sandbox/agy-config-skills.placed
    .ai-sandbox/bin .ai-sandbox/installed/current
    .config/Antigravity ".config/Antigravity IDE" .config/Claude
)
# Directories watched by their names at depth 1 (what is in them, not what those hold).
HOME_GUARD_LISTS=(
    .ai-sandbox .ai-sandbox/shared/knowledge .gemini/config .agents/skills .claude/agents
)
# Names at depth 1 of HOME that start with these.
HOME_GUARD_PREFIXES=(.antigravity)

# Prints a stable digest of the guarded entries under $1.
home_guard_digest() {
    local root=$1 p f
    for p in "${HOME_GUARD_ENTRIES[@]}"; do
        if [ -L "$root/$p" ]; then printf '%s link %s\n' "$p" "$(readlink "$root/$p")"
        elif [ -f "$root/$p" ]; then printf '%s file %s\n' "$p" "$(sha256sum < "$root/$p" | cut -d' ' -f1)"
        elif [ -e "$root/$p" ]; then printf '%s dir\n' "$p"
        else printf '%s absent\n' "$p"; fi
    done
    for p in "${HOME_GUARD_LISTS[@]}"; do
        printf '%s list:' "$p"
        [ -d "$root/$p" ] && find "$root/$p" -mindepth 1 -maxdepth 1 -printf ' %f/%y' 2>/dev/null | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' '
        printf '\n'
    done
    for p in "${HOME_GUARD_PREFIXES[@]}"; do
        printf '%s* list:' "$p"
        for f in "$root/$p"*; do [ -e "$f" ] || [ -L "$f" ] && printf ' %s' "${f##*/}"; done
        printf '\n'
    done
}
