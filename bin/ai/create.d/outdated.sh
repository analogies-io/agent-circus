# create.d/outdated.sh -- `create-ai-sandbox.sh --outdated` (C-RECREATE): re-creates, in one run, every
# stopped sandbox that is stale or outdated. Sourced by create-ai-sandbox.sh, never run: definitions only.
# Each sandbox is re-created by a child `create-ai-sandbox.sh <its project>` (so with its remembered
# options) that runs every stage but the capacity check, the display start and the start (the variable
# AI_SANDBOX_BULK_CHILD, read in start.sh), under the per-sandbox lock this run holds for it.

# Prints "<sandbox dir>" lines of the sandboxes this run goes through, the integrator's last (its
# `ai-knowledge sync` asks the push question U12, which must be the last thing on the terminal).
outdated_order() {
    local d project integrator="" last=""
    ai_knowledge_configured && integrator=$(ai_knowledge_read_config INTEGRATOR)
    while IFS=$'\t' read -r d _; do
        project=$(ai_sandbox_project_dir "$d")
        if [ -n "$integrator" ] && [ "$project" = "$integrator" ]; then last=$d; continue; fi
        printf '%s\n' "$d"
    done < <(ai_sandbox_list)
    [ -z "$last" ] || printf '%s\n' "$last"
}

# The child's boundary assertion: AI_SANDBOX_BULK_CHILD means "the run that started me holds this sandbox's
# lock" (so the child takes none and skips the capacity check, the display start and 'up'). When the lock is
# free the variable is stray and the child dies before it writes, instead of repairing caches unlocked.
outdated_assert_parent_lock() {   # <sandbox dir>
    local lock="$1/build-caches/.lock"
    if [ ! -e "$lock" ] || ( exec 7<"$lock"; flock -n 7 ); then
        die "AI_SANDBOX_BULK_CHILD is set but no bulk run holds the lock of $(basename "$1"); it is for create's own children only."
    fi
}

# One ssh-agent for the whole run, so that the passphrase is asked at most once: when knowledge is
# configured, no agent answers and there is a terminal, this run starts one (its first child's
# `ensure_ssh_access` then loads the key into it, without a lifetime, and the later children find working
# access). The agent dies with this run. An agent that already answers is used as it is: the key's
# lifetime in it (ai-knowledge's one hour) bounds "at most one prompt", and the user's agent stays theirs.
OUTDATED_AGENT_PID=""
outdated_agent() {
    ai_knowledge_configured || return 0
    [ -t 0 ] && [ -t 1 ] || return 0
    local rc=0 agent_env
    ssh-add -l >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 2 ] || return 0
    command -v ssh-agent >/dev/null 2>&1 || return 0
    agent_env=$(ssh-agent -s) || return 0
    eval "$agent_env" >/dev/null
    [ -n "${SSH_AGENT_PID:-}" ] || return 0
    OUTDATED_AGENT_PID=$SSH_AGENT_PID
    # the agent dies with this run, so the key goes in without a lifetime: no prompt in the second hour
    export AI_KNOWLEDGE_SSH_NO_LIFETIME=1
    trap 'outdated_agent_stop' EXIT
}
outdated_agent_stop() {
    [ -z "$OUTDATED_AGENT_PID" ] || SSH_AGENT_PID=$OUTDATED_AGENT_PID ssh-agent -k >/dev/null 2>&1 || true
    OUTDATED_AGENT_PID=""
}

outdated_run() {
step "Re-creating the stale and outdated sandboxes"
local d name project why taken=0 failed=0 skipped=0 lock_ok rc
local -a failed_names=() busy_names=()
local -a order=()
while IFS= read -r d; do order+=("$d"); done < <(outdated_order)
resources_budget_gate                           # once, here: not once per child with the same refusal
outdated_agent
for d in ${order[@]+"${order[@]}"}; do
    name=$(basename "$d")
    why=$(ai_sandbox_recreate_reason "$d")
    [ -n "$why" ] || continue                       # current: nothing to say
    project=$(ai_sandbox_project_dir "$d")
    if [ -z "$project" ]; then
        log "$name: skipped: it records no project: run create-ai-sandbox.sh <project dir>"
        skipped=$((skipped + 1)); continue
    fi
    if [ ! -d "$project" ]; then
        log "$name: skipped: its project $project is gone (ai-sandbox-gc removes the sandbox of a deleted project)"
        skipped=$((skipped + 1)); continue
    fi
    # The lock first, without waiting; the container's state is read under it (a start in another
    # terminal holds the lock from before it checks the sandbox).
    lock_ok=yes
    ai_sandbox_lock_sandbox "$d" nowait || lock_ok=no
    if [ "$lock_ok" = no ] || ai_sandbox_container_running "$name"; then
        [ "$lock_ok" = no ] || ai_sandbox_unlock_sandbox
        log "$name: in use: stop it, then run this again"
        busy_names+=("$name"); skipped=$((skipped + 1)); continue
    fi
    log "$name: $why"
    rc=0
    # The child must not hold the lock's descriptor: it would outlive this run through any process it leaves.
    AI_SANDBOX_BULK_CHILD=1 "$SCRIPT_DIR/create-ai-sandbox.sh" "$project" {CACHES_LOCK_FD}>&- || rc=$?
    ai_sandbox_unlock_sandbox
    if [ "$rc" -eq 0 ]; then
        log "$name: re-created, left stopped"
        taken=$((taken + 1))
    else
        warn "$name: FAILED (exit $rc); it stays outdated: re-run $AI_SANDBOX_BULK_COMMAND"
        failed_names+=("$name"); failed=$((failed + 1))
    fi
done
outdated_agent_stop
# The closing lines name what needs the user again: every child's output scrolled by.
if [ "$taken" -eq 0 ] && [ "$failed" -eq 0 ]; then
    log "Nothing to re-create$([ "$skipped" -eq 0 ] || printf ' (%s skipped, named above)' "$skipped")."
else
    log "$taken re-created, $failed failed, $skipped skipped."
fi
[ "${#failed_names[@]}" -eq 0 ] || log "Failed (re-run $AI_SANDBOX_BULK_COMMAND): ${failed_names[*]}"
[ "${#busy_names[@]}" -eq 0 ] || log "In use (stop them, then run again): ${busy_names[*]}"
[ "$failed" -eq 0 ]
}
