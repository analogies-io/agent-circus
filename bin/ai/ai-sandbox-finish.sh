# The install's finish (C-BOOT "Finish"), sourced by ai-sandbox-install: run as `ai-sandbox-install --finish`
# by the installer of the revision that was just switched to (or found installed), and in process, as the
# legacy path, for an installed revision that has no doctor. Host-only, outside the MANIFEST kind
# 'generation' like ai-sandbox-host-checks.sh: nothing here is read by create. Needs ai-sandbox-lib.sh and
# ai-sandbox-host-checks.sh sourced first. Installs nothing: no fetch, no export, no switch of `current`.
# Every step that fails says why; exit 4 follows from the findings of the doctor's checks 1 to 5, which run last.

AI_SANDBOX_FINISH_BIN_DIR=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")   # this revision's ai-knowledge is beside it

# The three entries both paths write: the bin link, the ~/.bashrc block, the Claude Code settings.
ai_sandbox_finish_entries() {
    ai_sandbox_assert_bin_link || echo "ai-sandbox-install: could not link $AI_SANDBOX_ROOT/bin to $AI_SANDBOX_BIN_TARGET" >&2
    if ai_sandbox_bashrc_usable "$HOME/.bashrc"; then
        ai_sandbox_write_bashrc_block "$HOME/.bashrc" || echo "ai-sandbox-install: could not write the block in $HOME/.bashrc" >&2
    else
        echo "ai-sandbox-install: cannot read and write $HOME/.bashrc; the PATH block was not written" >&2
    fi
    ai_sandbox_write_claude_settings "$HOME/.claude/settings.json" || true   # it warns; check 4 names the fix
}

# The memory budget, when unset or invalid: asked at a terminal with a suggestion, else the line to write.
ai_sandbox_finish_budget() {
    local current suggestion kb answer tries=0
    ai_sandbox_memory_budget_gb >/dev/null 2>&1 && return 0
    current=$(sed -n 's/^AI_SANDBOX_MEMORY_BUDGET_GB=//p' "$AI_SANDBOX_CONFIG" 2>/dev/null | tail -1)
    suggestion=$(ai_sandbox_budget_suggestion_gb)
    kb=$(ai_sandbox_meminfo_kb)
    if [ -n "$current" ]; then
        echo "The memory budget in $AI_SANDBOX_CONFIG is '$current', not a whole number of GB."
    else
        echo "No memory budget is set in $AI_SANDBOX_CONFIG."
    fi
    echo "It is the RAM, in GB, that all running sandboxes together may use."
    if [ "$kb" -lt 4194304 ]; then
        echo "WARNING: this host has less than 4 GiB of RAM, and one sandbox takes 2 GB by default."
    fi
    if [ -t 0 ] && [ -t 1 ]; then
        while [ "$tries" -lt 3 ]; do
            tries=$((tries + 1))
            printf 'Memory budget in GB [%s]: ' "$suggestion"
            answer=""
            read -r answer || break
            answer=${answer:-$suggestion}
            if ai_sandbox_whole_gb "$answer"; then
                if ai_sandbox_config_set_budget "$answer"; then
                    echo "Wrote AI_SANDBOX_MEMORY_BUDGET_GB=$answer to $AI_SANDBOX_CONFIG."
                    return 0
                fi
                echo "ai-sandbox-install: could not write $AI_SANDBOX_CONFIG" >&2
                break
            fi
            echo "'$answer' is not a whole number of GB (at least 1)."
        done
    fi
    echo "The budget is still missing: run ai-sandbox-install at a terminal to set it."
}

# The knowledge render with this revision's renderer (no network), when knowledge is configured.
ai_sandbox_finish_knowledge() {
    ai_knowledge_configured || return 0
    "$AI_SANDBOX_FINISH_BIN_DIR/ai-knowledge" render || echo "ai-sandbox-install: the knowledge render failed; run: ai-knowledge render" >&2
}

# Prints the verdict of the checks just run (a clean one too) and returns 4 when any finding is left.
ai_sandbox_finish_verdict() {
    [ "$AI_SANDBOX_HOST_FINDINGS" -gt 0 ] || { echo "No findings: the install is complete."; return 0; }
    echo "$AI_SANDBOX_HOST_FINDINGS finding(s) the install could not repair; each names its command above."
    return 4
}

# C-RECREATE "Offered": the stopped sandboxes that are stale or outdated are re-created on one yes at a
# terminal; running ones are named with their command; no terminal or a no names the bulk command. What
# comes of it never changes the install's exit (an outdated sandbox is no finding of checks 1 to 5).
ai_sandbox_finish_offer() {
    local d name project why n=0 answer="" rc=0
    local -a running=()
    # docker unreachable is check 2's finding, already shown; nothing is known about the containers
    command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || return 0
    while IFS=$'\t' read -r -u3 d _; do
        name=$(basename "$d")
        why=$(ai_sandbox_recreate_reason "$d")
        [ -n "$why" ] || continue
        project=$(ai_sandbox_project_dir "$d")
        [ -n "$project" ] && [ -d "$project" ] || continue      # the bulk run skips these; the doctor names them
        if ai_sandbox_container_running "$name"; then
            running+=("$name: $(ai_sandbox_recreate_command "$d")")
        else
            n=$((n + 1))
            [ "$n" -gt 1 ] || echo "Sandboxes that are not current (stopped):"
            echo "  $name: $why"
        fi
    done 3< <(ai_sandbox_list)
    if [ "${#running[@]}" -gt 0 ]; then
        echo "Running sandboxes that are not current; stop each, then re-create it with:"
        printf '  %s\n' "${running[@]}"
    fi
    [ "$n" -gt 0 ] || return 0
    echo "Re-creating replaces each container: files kept only inside a container are lost."
    if [ -t 0 ] && [ -t 1 ]; then
        printf 'Re-create these %s sandboxes now (left stopped)? [y/N] ' "$n"
        read -r answer || answer=""
        case $answer in
            y|Y|yes|YES)
                "$AI_SANDBOX_FINISH_BIN_DIR/create-ai-sandbox.sh" --outdated || rc=$?
                [ "$rc" -eq 0 ] || echo "The re-creation reported a failure (exit $rc): see above, then run again: $AI_SANDBOX_BULK_COMMAND"
                return 0 ;;
        esac
    fi
    echo "To re-create them (each is left stopped), run: $AI_SANDBOX_BULK_COMMAND"
}

# `ai-sandbox-install --finish`: the installed revision's own finish.
ai_sandbox_finish() {
    ai_sandbox_finish_entries
    ai_sandbox_finish_budget
    ai_sandbox_finish_knowledge
    echo "Checks 1 to 5 of ai-sandbox-doctor:"
    ai_sandbox_host_checks_report 1 2 3 4 5
    ai_sandbox_finish_offer
    ai_sandbox_finish_verdict
}

# The legacy path: the installed revision has no doctor, so the running installer writes the three entries
# itself, checks them with its own table, and says the revision has no finish.
ai_sandbox_finish_legacy() {   # [why the finish of the installed revision was not used]
    ai_sandbox_finish_entries
    echo "Checks of what was written:"
    ai_sandbox_host_checks_print "${AI_SANDBOX_HOST_CHECKS_LEGACY[@]}"
    echo "${1:-The installed revision has no finish and no doctor (no bin/ai/ai-sandbox-doctor)}; install a newer revision for them."
    ai_sandbox_finish_verdict
}
