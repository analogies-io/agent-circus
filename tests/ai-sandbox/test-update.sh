#!/usr/bin/env bash
# ai-sandbox-doctor updating sandboxes: which are offered, the question, the re-creation and the removal of
# the old container, the refusals, the dry run, a docker that does not answer and the image sweep at the end.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
DOCTOR="$REPO_ROOT/bin/ai/ai-sandbox-doctor"
CREATE="$REPO_ROOT/bin/ai/create-ai-sandbox.sh"
PTY="$REPO_ROOT/tests/ai-sandbox/pty-run.py"
export PATH="$AI_SANDBOX_ROOT/bin:$PATH" DOCKER_STUB_STATE="$tmp/state" TZ=UTC
mkdir -p "$DOCKER_STUB_STATE"
touch "$HOME/.bashrc"; ai_sandbox_write_bashrc_block "$HOME/.bashrc"
ai_sandbox_write_claude_settings "$HOME/.claude/settings.json" >/dev/null
chmod -R a-w "$AI_SANDBOX_ROOT/installed/rev/test/tools"
BASE_IMAGES="ai-sandbox:base-u$(id -u) ai-sandbox:base-gui-u$(id -u)"
export DOCKER_STUB_IMAGES="$BASE_IMAGES"
NEW="sha256:bbbb$(printf '%060d' 0)"; OLD="sha256:cccc$(printf '%060d' 0)"
TAG="ai-sandbox:base-u$(id -u)"
want=$(ai_sandbox_generation_hash "$AI_SANDBOX_ROOT/installed/current")
work="$tmp/work"; mkdir -p "$work/neighbour"
cp "$AI_SANDBOX_ROOT/config" "$tmp/config.ok"

images() {   # the current image and, with "old", an untagged one of ours
    printf '%s\t3GB\t1GB\tyes\t%s\n' "$NEW" "$TAG" > "$DOCKER_STUB_STATE/images"
    [ "${1:-}" != old ] || printf '%s\t2GB\t500MB\tyes\t-\n' "$OLD" >> "$DOCKER_STUB_STATE/images"
}
# The sandboxes of this suite are made once and restored from a copy, so that each case starts alike.
for p in a b; do
    mkdir -p "$work/$p"
    bash "$CREATE" --display=none --no-start "$work/$p" >"$tmp/out" 2>&1 || { echo "create $p failed"; tail "$tmp/out"; }
done
dir_of() { ai_sandbox_dir_for "$work/$1"; }
# 'first' and 'second' are a and b in the order the doctor takes them (by directory name).
if [[ $(dir_of a) < $(dir_of b) ]]; then P1=a P2=b; else P1=b P2=a; fi
D1=$(dir_of $P1); D2=$(dir_of $P2); N1=$(basename "$D1"); N2=$(basename "$D2")
mkdir -p "$tmp/pristine"; cp -a "$D1" "$D2" "$tmp/pristine/"
reset() {   # [old]: both sandboxes outdated, stopped, with a container on the current image
    rm -rf "${AI_SANDBOX_ROOT:?}"/*-agent; cp -a "$tmp/pristine/$N1" "$tmp/pristine/$N2" "$AI_SANDBOX_ROOT/"
    cp "$tmp/config.ok" "$AI_SANDBOX_ROOT/config"
    images "${1:-}"; : > "$DOCKER_STUB_STATE/containers"
    ctr "$N1" "$NEW" exited; ctr "$N2" "$NEW" exited
    ai_sandbox_env_unset "$D1" SANDBOX_GENERATION; ai_sandbox_env_unset "$D2" SANDBOX_GENERATION
    : > "$DOCKER_STUB_LOG"; rm -f "${DOCKER_STUB_LOG:?}.stopped"
}
ctr() { printf 'c-%s\t%s\t%s\t%s\t12MB (virtual 3.1GB)\n' "$1" "$2" "$1" "$3" >> "$DOCKER_STUB_STATE/containers"; }
set_ctr() {   # <name> <image> <state>
    awk -F'\t' -v n="$1" '$3 != n' "$DOCKER_STUB_STATE/containers" > "$tmp/c"; cp "$tmp/c" "$DOCKER_STUB_STATE/containers"
    ctr "$1" "$2" "$3"
}
run() { rc=0; out=$(bash "$DOCTOR" "$@" </dev/null 2>&1) || rc=$?; }
tty() { rc=0; out=$(python3 "$PTY" --answer "$1" -- bash "$DOCTOR" "${@:2}" 2>&1) || rc=$?; }
gen() { ai_sandbox_env_value "$1" SANDBOX_GENERATION; }
has_ctr() { awk -F'\t' -v n="$1" '$3 == n { f = 1 } END { exit !f }' "$DOCKER_STUB_STATE/containers" && echo yes || echo no; }
updated() { printf '%s %s' "$([ "$(gen "$1")" = "$want" ] && echo current || echo outdated)" "$(has_ctr "$(basename "$1")")"; }
changes() { grep -cE '^(compose .*(down|up|stop|start)|build|rmi|stop|start)( |$)' "$DOCKER_STUB_LOG"; }
asked() { printf '%s\n' "$out" | grep -o '\[y/N\]' | grep -c .; }
snapshot() { (cd "$HOME" && find . -printf '%p %m %s %T@\n' | LC_ALL=C sort) | sha256sum; }

# --- with no terminal and no --yes the doctor only reports
reset old
before=$(snapshot); run
assert_eq "no terminal, no --yes: exit 0 (outdated is an info line)" "$rc" 0
assert_eq "nothing is asked or changed in docker" "$(asked) $(changes)" "0 0"
assert_eq "HOME is unchanged" "$(snapshot)" "$before"
assert_eq "the verdict is still the last line" "$(printf '%s\n' "$out" | tail -n 1)" "Verdict: nothing needs fixing."
rc=0; out=$(python3 "$PTY" --stdin pipe --answer y -- bash "$DOCTOR" 2>&1) || rc=$?
assert_eq "a piped answer with a terminal on the output: nothing done" "$(changes)" 0
assert_eq "an unknown argument: exit 2" "$(run --all; echo "$rc")" 2
assert_contains "the usage names the parameters" "$(bash "$DOCTOR" --help)" "[--yes] [--force|-f] [--dry-run]"

# --- the question, one per sandbox
reset; tty $'n\nn'
assert_eq "no to both: nothing changed" "$(updated "$D1"), $(updated "$D2")" "outdated yes, outdated yes"
assert_eq "exit 0: a declined outdated sandbox is no finding" "$rc" 0
assert_contains "the question names the sandbox and why" "$out" "Update $N1 (outdated"
assert_contains "what is lost" "$out" "packages and files saved only in it are lost"
assert_contains "and the container's size" "$out" "12MB (virtual 3.1GB)"
reset; tty $'n\ny'
assert_eq "no, then yes: only the second" "$(updated "$D1"), $(updated "$D2")" "outdated yes, current no"
assert_eq "one question each" "$(asked)" 2
assert_eq "the old container goes with 'compose down', volumes kept" \
    "$(grep -c '^compose .* down$' "$DOCKER_STUB_LOG") $(grep -c 'down -v' "$DOCKER_STUB_LOG")" "1 0"
assert_eq "nothing is started" "$(grep -cE '^compose .* up' "$DOCKER_STUB_LOG")" 0
assert_contains "what happens next is said" "$out" "'ai-sandbox' in $work/$P2 creates its new container"
assert_contains "the freed layers are counted" "$out" "The containers removed freed 12 MB of their own layers."
reset; tty $'y\ny'
assert_eq "every question comes before the first change" \
    "$(printf '%s\n' "$out" | grep -oE '\[y/N\]|: updating' | tr '\n' ' ')" "[y/N] [y/N] : updating : updating "
reset; tty $'x\nq'
assert_eq "an unknown answer is no" "$(changes)" 0

# --- --yes
reset; run --yes
assert_eq "--yes: both updated, nothing asked, exit 0" "$(updated "$D1"), $(updated "$D2") $(asked) $rc" "current no, current no 0 0"
assert_contains "the summary" "$out" "2 updated, 0 failed, 0 refused."
assert_contains "both removed containers counted" "$out" "freed 24 MB"
reset; set_ctr "$N1" "$NEW" running; run --yes
assert_eq "--yes leaves a running sandbox" "$(updated "$D1"), $(updated "$D2") $rc" "outdated yes, current no 0"
assert_contains "and names it" "$out" "$N1: running: not updated"
assert_eq "no stop and no down reach it" "$(grep -E '^compose .*(stop|down)' "$DOCKER_STUB_LOG" | grep -c "$N1")" 0

# --- an older image with a current configuration; a sandbox with no container
reset old; run --yes; : > "$DOCKER_STUB_LOG"
ctr "$N1" "$OLD" exited; images old; run --yes
assert_eq "an older image: the container is removed" "$(has_ctr "$N1") $rc" "no 0"
assert_contains "and said as the reason" "$out" "$N1: updating (its container runs an older image)"
assert_eq "the current one with no container is not offered" "$(grep -c "$N2: updating" <<<"$out")" 0
reset; : > "$DOCKER_STUB_STATE/containers"; tty $'y\ny'
assert_eq "no container: re-created, nothing to remove" \
    "$([ "$(gen "$D1")" = "$want" ] && echo current) $(grep -c '^compose .* down' "$DOCKER_STUB_LOG")" "current 0"
assert_contains "the question says so" "$out" "It has no container"

# --- a stale sandbox: the finding goes with the update
reset; ai_sandbox_env_set "$D1" SANDBOX_KNOWLEDGE 1; run
assert_eq "setup: stale is a finding" "$rc" 1
run --yes
assert_eq "updated: no finding left, exit 0" "$rc $(ai_sandbox_knowledge_state "$D1")" "0 current"
assert_contains "the count after the updates" "$out" "After the updates: nothing needs fixing."
reset; ai_sandbox_env_set "$D1" SANDBOX_KNOWLEDGE 1; tty $'n\nn'
assert_eq "a declined stale one: its finding remains, exit 1" "$rc" 1

# --- failures
reset; DOCKER_STUB_IMAGES= DOCKER_STUB_BUILD_FAIL=1 run --yes   # no image of the tag: create has to build it
assert_eq "a failed re-creation: both stay outdated with their containers, exit 1" \
    "$(updated "$D1"), $(updated "$D2") $rc" "outdated yes, outdated yes 1"
assert_contains "each is reported, so one failure does not stop the rest" "$out" "$N2: update FAILED"
assert_contains "the container is said to be kept" "$out" "its old container is kept"
assert_contains "the summary" "$out" "0 updated, 2 failed, 0 refused."
reset; : > "$DOCKER_STUB_STATE/containers"; DOCKER_STUB_IMAGES= DOCKER_STUB_BUILD_FAIL=1 run --yes
assert_contains "a failure with no container says nothing of one" "$out" "$N1: update FAILED (exit 1); it stays outdated."
reset
DOCKER_STUB_ON_BUILD=": > '$DOCKER_STUB_STATE/containers'" DOCKER_STUB_IMAGES= DOCKER_STUB_BUILD_FAIL=1 run --yes
assert_contains "a container create removed before it failed is not called kept" "$out" \
    "$N1: update FAILED (exit 1); it stays outdated; create had already removed its old container."
# docker stops listing containers during the build: a failed question is no "kept"
mkdir -p "$tmp/ps-fails"
printf '#!/bin/sh\n[ "$1" = ps ] && [ -e "%s" ] && exit 1\nexec "%s" "$@"\n' "$tmp/no-ps" "$(command -v docker)" > "$tmp/ps-fails/docker"
chmod +x "$tmp/ps-fails/docker"
reset; DOCKER_STUB_ON_BUILD=": > '$tmp/no-ps'" DOCKER_STUB_IMAGES= DOCKER_STUB_BUILD_FAIL=1 PATH="$tmp/ps-fails:$PATH" run --yes
assert_contains "a container that can no longer be asked about is not called kept" "$out" \
    "$N1: update FAILED (exit 1); it stays outdated; docker could not say whether its old container is still there."
reset; DOCKER_STUB_DOWN_KEEPS=1 run --yes
assert_eq "a failed removal: exit 1, container stays" "$rc $(has_ctr "$N1")" "1 yes"
assert_contains "it is reported" "$out" "$N1: re-created, but its old container could not be removed; the next run tries again"
: > "$DOCKER_STUB_LOG"; run --yes
assert_eq "and the next run does" "$(updated "$D1") $rc" "current no 0"

# --- what changed after the questions
reset
DOCKER_STUB_ON_DOWN="awk -F'\t' -v OFS='\t' -v n=$N2 '\$3 == n { \$4 = \"running\" } 1' '$DOCKER_STUB_STATE/containers' > '$tmp/c'; cp '$tmp/c' '$DOCKER_STUB_STATE/containers'" run --yes
assert_eq "one started meanwhile is left alone, exit 1" "$(updated "$D1"), $(updated "$D2") $rc" "current no, outdated yes 1"
assert_contains "and named" "$out" "$N2: not updated: it was started after the question"

# the yes was given for the container the question spoke of; each change is made while the first sandbox updates
edit_n2() {   # <awk statement on N2's line>: the command for a stub hook
    printf "awk -F'\\t' -v OFS='\\t' '\$3 == \"%s\" { %s } 1' '%s' > '%s'; cp '%s' '%s'" \
        "$N2" "$1" "$DOCKER_STUB_STATE/containers" "$tmp/c" "$tmp/c" "$DOCKER_STUB_STATE/containers"
}
appears="printf 'c-new\t$NEW\t$N2\texited\t1GB (virtual 4GB)\n' >> '$DOCKER_STUB_STATE/containers'"
reset; set_ctr "$N2" "$NEW" exited; awk -F'\t' -v n="$N2" '$3 != n' "$DOCKER_STUB_STATE/containers" > "$tmp/c"
cp "$tmp/c" "$DOCKER_STUB_STATE/containers"; DOCKER_STUB_ON_DOWN=$appears tty $'y\ny'
assert_contains "setup: its question said there is nothing to lose" "$out" "It has no container"
assert_eq "a container that appeared after the question is left, exit 1" \
    "$(gen "$D2")|$(has_ctr "$N2") $(grep -c "^compose .*$N2.* down" "$DOCKER_STUB_LOG") $rc" "|yes 0 1"
assert_contains "and named" "$out" "$N2: not updated: it got a container after the question."
assert_contains "counted as refused" "$out" "1 updated, 0 failed, 1 refused."
for change in '$6 = "2026-12-24T12:00:00Z"' '$1 = "c-other"'; do
    reset; DOCKER_STUB_ON_DOWN=$(edit_n2 "$change") run --yes
    assert_eq "started or replaced since ($change): left, exit 1" "$(updated "$D2") $rc" "outdated yes 1"
    assert_contains "and named ($change)" "$out" \
        "$N2: not updated: it was started, or got a new container, after the question."
done
reset; DOCKER_STUB_ON_DOWN="awk -F'\t' '\$3 != \"$N2\"' '$DOCKER_STUB_STATE/containers' > '$tmp/c'; cp '$tmp/c' '$DOCKER_STUB_STATE/containers'" run --yes
assert_eq "a container removed since takes nothing more with it: updated" \
    "$(updated "$D2") $(grep -c '^compose .* down' "$DOCKER_STUB_LOG") $rc" "current no 1 0"
# offered only for its older image, then docker cannot say: that is no "nothing to update"
reset old; ai_sandbox_env_set "$D2" SANDBOX_GENERATION "$want"; set_ctr "$N2" "$OLD" exited
rm -f "${tmp:?}/no-ps"; DOCKER_STUB_ON_DOWN=": > '$tmp/no-ps'" PATH="$tmp/ps-fails:$PATH" run --yes
assert_contains "a failed query under the lock leaves it and says so" "$out" \
    "$N2: not updated: docker could not say whether its container runs an older image."
assert_eq "it is not called current" "$(grep -c "$N2: nothing to update" <<<"$out") $(has_ctr "$N2")" "0 yes"
assert_contains "and counts as refused" "$out" "1 refused."
reset; mkdir -p "$D1/build-caches"
exec 8>"$D1/build-caches/.lock"; flock 8
rc=0; out=$(bash "$DOCTOR" --yes </dev/null 2>&1 8>&-) || rc=$?
exec 8>&-
assert_eq "a held lock: that one is skipped, exit 1" "$(updated "$D1"), $(updated "$D2") $rc" "outdated yes, current no 1"
assert_contains "and named" "$out" "$N1: not updated: in use by another run"

# --- skipped by name
reset; DOCKER_STUB_FAIL=ps run --yes
assert_eq "docker cannot list the containers: nothing updated, exit 1" "$(changes) $rc" "0 1"
assert_contains "the state is unknown, said per sandbox" "$out" "$N1: not updated: its container's state is unknown"
reset; DOCKER_STUB_FAIL=inspect run --yes
assert_eq "a failed inspect: a container that may have been started since is left, exit 1" \
    "$(updated "$D1"), $(updated "$D2") $(changes) $rc" "outdated yes, outdated yes 0 1"
assert_contains "and said so" "$out" "$N1: not updated: docker could not inspect its container."
reset; DOCKER_STUB_FAIL=inspect tty $'y\ny'
assert_eq "no question whose yes would be refused" "$(asked) $(changes) $rc" "0 0 1"
reset; DOCKER_STUB_FAIL=inspect run --dry-run --yes
assert_eq "and the dry run does not say it would be updated" "$(grep -c 'would be updated' <<<"$out")" 0
assert_contains "but names it" "$out" "$N1: not updated: docker could not inspect its container."
# the inspect fails only under the lock: the question was asked, the yes does not apply
mkdir -p "$tmp/inspect-fails"
printf '#!/bin/sh\n[ "$1" = inspect ] && [ -e "%s" ] && exit 1\nexec "%s" "$@"\n' "$tmp/no-inspect" "$(command -v docker)" > "$tmp/inspect-fails/docker"
chmod +x "$tmp/inspect-fails/docker"
reset; rm -f "${tmp:?}/no-inspect"; DOCKER_STUB_ON_DOWN=": > '$tmp/no-inspect'" PATH="$tmp/inspect-fails:$PATH" run --yes
assert_contains "a failed inspect under the lock leaves it" "$out" \
    "$N2: not updated: docker could not say whether its container was started after the question."
reset; : > "$DOCKER_STUB_STATE/containers"; DOCKER_STUB_FAIL=inspect run --yes
assert_eq "with no container there is nothing to inspect" "$(gen "$D1")|$(gen "$D2") $rc" "$want|$want 0"
reset; cp -a "$D2" "$AI_SANDBOX_ROOT/zz-copy-0000-agent"; ai_sandbox_env_set "$D2" SANDBOX_GENERATION "$want"
run --yes
assert_contains "a project that resolves to another sandbox directory is not touched" "$out" \
    "zz-copy-0000-agent: not updated: $work/$P2 resolves to $N2"
assert_eq "and the copy stays outdated, exit 1" "$(gen "$AI_SANDBOX_ROOT/zz-copy-0000-agent")|$rc" "|1"
reset; printf '%s\n' "$work/gone" > "$D1/project-path"; ai_sandbox_env_set "$D1" SANDBOX_PROJECT_DIR "$work/gone"
printf '' > "$D2/project-path"; ai_sandbox_env_unset "$D2" SANDBOX_PROJECT_DIR
run --yes
assert_contains "no project: skipped and named" "$out" "$N1: skipped: its project is gone"
assert_contains "no recorded project: skipped and named" "$out" "$N2: skipped: it records no project"
assert_eq "neither is touched, and that is no failure" "$(changes) $rc" "0 0"

# --- the refusals: nothing is asked and nothing is re-created
refused() {   # <label> <text of the reason>
    assert_eq "$1: nothing asked, nothing changed, exit 1" "$(asked) $(changes) $rc" "0 0 1"
    assert_contains "$1: the reason" "$out" "$2"
    assert_eq "$1: both stay" "$(updated "$D1"), $(updated "$D2")" "outdated yes, outdated yes"
}
# a directory is moved only when it is writable itself
reset; tools="$AI_SANDBOX_ROOT/installed/rev/test/tools"; chmod u+w "$tools"; mv "$tools" "$tmp/tools.kept"; tty y
refused "no installed revision" "No sandbox can be updated: No revision is installed"
mv "$tmp/tools.kept" "$tools"; chmod u-w "$tools"
reset; DOCKER_STUB_NO_BUILDX=1 tty y
refused "a missing prerequisite" "No sandbox can be updated: host prerequisites are missing"
reset; rm -f "${AI_SANDBOX_ROOT:?}/config"; tty y
refused "no memory budget" "No sandbox can be updated: No memory budget"
reset; ai_sandbox_env_set "$D1" SANDBOX_DISPLAY_MODE wayland
rc=0; out=$(env -u WAYLAND_DISPLAY python3 "$PTY" --answer y -- bash "$DOCTOR" 2>&1) || rc=$?
assert_contains "a display mode this shell cannot serve: refused by name with create's reason" "$out" \
    "$N1: not updated: --display=wayland but WAYLAND_DISPLAY is not set."
assert_eq "it is not asked about, the other is; exit 1" "$(asked) $(updated "$D1"), $(updated "$D2") $rc" "1 outdated yes, current no 1"

# --- docker does not answer
reset; before=$(snapshot); DOCKER_STUB_NO_DAEMON=1 run --yes
assert_eq "no daemon: one line, nothing done" "$(grep -c '^Docker does not answer: nothing is updated or removed.$' <<<"$out") $rc" "1 1"
assert_eq "HOME unchanged" "$(snapshot)" "$before"

# --- docker cannot say the image state at the listing: no "nothing to update" then
reset; : > "$DOCKER_STUB_STATE/containers"; ctr "$N1" "$NEW" exited
for d in "$D1" "$D2"; do ai_sandbox_env_set "$d" SANDBOX_GENERATION "$want"; done
DOCKER_STUB_FAIL=imageinspect run --yes
assert_contains "an unknown image at the listing is named" "$out" \
    "$N1: not updated: docker could not say whether its container runs an older image."
assert_eq "one with no container is not; nothing is called current; exit 1" \
    "$(grep -c "$N2: not updated" <<<"$out") $(grep -c 'sandbox to update' <<<"$out") $(changes) $rc" "0 0 0 1"
DOCKER_STUB_FAIL=imageinspect run
assert_eq "the report alone is as before" "$rc $(grep -c 'not updated' <<<"$out")" "0 0"

reset old; set_ctr "$N2" "$OLD" exited
before=$(snapshot); images_before=$(cat "$DOCKER_STUB_STATE/images")
for args in "" "--yes" "--force" "--yes --force"; do
    : > "$DOCKER_STUB_LOG"
    # shellcheck disable=SC2086
    run --dry-run $args
    assert_eq "dry run $args: nothing changed, nothing asked, exit 0" \
        "$(changes) $(asked) $rc $([ "$(snapshot)" = "$before" ] && echo same)" "0 0 0 same"
done
assert_contains "it says what would be updated" "$out" "$N1: would be updated (outdated"
assert_contains "what is lost" "$out" "packages and files saved only in it are lost"
assert_contains "that the released image cannot be shown" "$out" "The image an update would release cannot be shown"
assert_contains "the layers of the containers" "$out" "The containers removed would free 24 MB of their own layers."
assert_contains "the image that would then be unused" "$out" "After the updates or removals above, also unused (would remove):"
assert_eq "and it ends saying so" "$(printf '%s\n' "$out" | tail -n 1)" "Dry run: nothing is changed."
assert_eq "with --yes it says nothing about a terminal" "$(grep -c 'only reports' <<<"$out")" 0
run --dry-run
assert_contains "and that without a terminal or --yes it only reports" "$out" \
    "Without a terminal or --yes this command only reports."
assert_contains "without --yes it would ask" "$out" "$N1: would ask to update (outdated"
assert_eq "the images are as they were" "$(cat "$DOCKER_STUB_STATE/images")" "$images_before"

reset; ai_sandbox_env_set "$D1" SANDBOX_DISPLAY_MODE wayland; ai_sandbox_env_set "$D2" SANDBOX_DISPLAY_MODE wayland
rc=0; out=$(env -u WAYLAND_DISPLAY bash "$DOCTOR" --dry-run --yes </dev/null 2>&1) || rc=$?
assert_contains "the dry run previews the refusals" "$out" "$N2: not updated: --display=wayland"
assert_eq "with no update to preview it says nothing of a released image" "$(grep -c 'cannot be shown' <<<"$out")" 0

# --- the sweep, last
reset old; set_ctr "$N1" "$OLD" exited; run --yes
assert_eq "the image the update released is removed in the same run" "$(grep -c "^rmi $OLD$" "$DOCKER_STUB_LOG")" 1
assert_eq "after the last container" \
    "$(grep -nE '^(rmi|compose .* down)' "$DOCKER_STUB_LOG" | tail -n 1 | grep -c rmi)" 1
reset old; tty $'n\nn'
assert_eq "at a terminal the sweep removes without a question of its own" "$(grep -c "^rmi $OLD$" "$DOCKER_STUB_LOG")" 1
reset old; run
assert_eq "without a terminal or --yes it does not" "$(grep -c '^rmi ' "$DOCKER_STUB_LOG")" 0
reset old; DOCKER_STUB_FAIL="rmi:$OLD" run --yes
assert_eq "a failed removal of an image: exit 1" "$rc" 1

# --- the integrator's sandbox last
reset; printf 'REMOTE=x\nINTEGRATOR=%s\n' "$work/$P1" > "$tmp/knowledge.config"
mkdir -p "$(dirname "$AI_KNOWLEDGE_CONFIG")"; cp "$tmp/knowledge.config" "$AI_KNOWLEDGE_CONFIG"
run --dry-run --yes
assert_eq "the integrator's is taken last" "$(grep -o "^[^ ]*: would be updated" <<<"$out" | tail -n 1)" "$N1: would be updated"
rm -f "${AI_KNOWLEDGE_CONFIG:?}"

# --- one ssh-agent for the run, stopped at its end
reset; printf 'REMOTE=x\nINTEGRATOR=\n' > "$AI_KNOWLEDGE_CONFIG"
mkdir -p "$tmp/ssh"
printf '#!/bin/sh\necho "ssh-add $*" >> "%s"\n[ -z "$SSH_AGENT_PID" ] && exit 2\nexit 0\n' "$tmp/ssh.log" > "$tmp/ssh/ssh-add"
printf '#!/bin/sh\necho "ssh-agent $*" >> "%s"\n[ "$1" = -s ] && echo "SSH_AGENT_PID=4242; export SSH_AGENT_PID;"\nexit 0\n' "$tmp/ssh.log" > "$tmp/ssh/ssh-agent"
chmod +x "$tmp/ssh"/*; : > "$tmp/ssh.log"
for d in "$D1" "$D2"; do ai_sandbox_env_set "$d" SANDBOX_KNOWLEDGE 2; done
rc=0; out=$(SSH_AGENT_PID= PATH="$tmp/ssh:$PATH" python3 "$PTY" --answer $'y\ny' -- bash "$DOCTOR" 2>&1) || rc=$?
assert_eq "one agent for two updates" "$(grep -c '^ssh-agent -s' "$tmp/ssh.log")" 1
assert_eq "and it is stopped" "$(grep -c '^ssh-agent -k' "$tmp/ssh.log")" 1
rm -f "${AI_KNOWLEDGE_CONFIG:?}"

# --- Ctrl-C ends the whole run
ctrl_c() {   # <args...>: ^C when the hook writes INTERRUPT-NOW to the terminal
    rc=0; out=$(python3 "$PTY" --prompt INTERRUPT-NOW --interrupt --timeout 60 -- bash "$DOCTOR" "$@" 2>&1) || rc=$?
}
at_point='echo INTERRUPT-NOW >/dev/tty; sleep 30'
reset old; printf 'REMOTE=x\nINTEGRATOR=\n' > "$AI_KNOWLEDGE_CONFIG"; : > "$tmp/ssh.log"
for d in "$D1" "$D2"; do ai_sandbox_env_set "$d" SANDBOX_KNOWLEDGE 2; done
SSH_AGENT_PID= PATH="$tmp/ssh:$PATH" DOCKER_STUB_IMAGES= DOCKER_STUB_ON_BUILD=$at_point ctrl_c --yes
assert_eq "Ctrl-C during a build: exit 1, neither container removed" "$rc $(has_ctr "$N1") $(has_ctr "$N2")" "1 yes yes"
assert_eq "the second sandbox is not started on, nothing is removed" \
    "$(grep -c "$N2: updating" <<<"$out") $(grep -cE '^(compose .* down|rmi) ' "$DOCKER_STUB_LOG")" "0 0"
assert_contains "it says it was interrupted" "$out" "Interrupted: nothing more is updated or removed."
assert_contains "and how the sandbox it was on stands" "$out" "$N1: its update did not finish; ai-sandbox-doctor offers it again."
assert_eq "no failure is claimed" "$(grep -c 'FAILED' <<<"$out")" 0
assert_eq "the run's ssh-agent is stopped" "$(grep -c '^ssh-agent -k' "$tmp/ssh.log")" 1
rm -f "${AI_KNOWLEDGE_CONFIG:?}"
reset; DOCKER_STUB_ON_DOWN=$at_point ctrl_c --yes
assert_contains "Ctrl-C while the old container goes: the sandbox is updated" "$out" \
    "$N1: it is updated; 'ai-sandbox' in $work/$P1 uses it."
assert_eq "and the next one is left" "$(updated "$D2") $rc" "outdated yes 1"
reset; rc=0; out=$(python3 "$PTY" --interrupt --timeout 60 -- bash "$DOCTOR" 2>&1) || rc=$?
assert_eq "Ctrl-C at a question: exit 1, nothing changed" "$rc $(changes)" "1 0"
assert_contains "and said" "$out" "Interrupted: nothing more is updated or removed."

chmod -R u+w "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"
finish
