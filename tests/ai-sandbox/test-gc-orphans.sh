#!/usr/bin/env bash
# ai-sandbox-gc and the sandboxes whose project is gone: the conditions, the three answers, the two
# container parameters, the knowledge clone, the dry run and a docker that does not answer.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
GC="$REPO_ROOT/bin/ai/ai-sandbox-gc"
PTY="$REPO_ROOT/tests/ai-sandbox/pty-run.py"
export DOCKER_STUB_STATE="$tmp/state"; mkdir -p "$DOCKER_STUB_STATE"
work="$tmp/work"; mkdir -p "$work/neighbour"
IMG="sha256:aaaa$(printf '%060d' 0)"
OK="$AI_SANDBOX_ROOT/orphaned-knowledge"

reset() {
    chmod -R u+rwx "${AI_SANDBOX_ROOT:?}" "${work:?}" 2>/dev/null
    rm -rf "${AI_SANDBOX_ROOT:?}"/*-agent "${OK:?}" "${work:?}"; mkdir -p "$work/neighbour"
    : > "$DOCKER_STUB_STATE/images"; : > "$DOCKER_STUB_STATE/containers"; : > "$DOCKER_STUB_LOG"
}
# <project path> <container state, or none>: sets d (the sandbox directory) and n (its name)
mk() {
    d="$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$1")-agent"; n=$(basename "$d")
    mkdir -p "$d/.claude"
    printf '%s\n' "$1" > "$d/project-path"
    printf 'SANDBOX_PROJECT_DIR=%s\n' "$1" > "$d/.env"
    printf 'services:\n  s:\n    container_name: "%s"\n' "$n" > "$d/docker-compose.yml"
    echo secret > "$d/.claude/credentials"
    [ "$2" = none ] || printf '%s\t%s\t%s\t%s\t%s\n' "c-$n" "$IMG" "$n" "$2" '12MB (virtual 3.1GB)' >> "$DOCKER_STUB_STATE/containers"
}
orphan() { reset; mk "$work/gone" "${1:-exited}"; }
run() { rc=0; out=$(bash "$GC" "$@" </dev/null 2>&1) || rc=$?; }
tty() { rc=0; out=$(python3 "$PTY" --prompt "] " --answer "$1" -- bash "$GC" "${@:2}" 2>&1) || rc=$?; }
downs() { grep -c '^compose .* down' "$DOCKER_STUB_LOG"; }
asked() { printf '%s\n' "$out" | grep -c '\[n/'; }
last() { printf '%s\n' "$out" | tail -n 1; }
state() {   # what is left of the orphan d/n
    printf 'dir=%s ctr=%s' "$([ -f "$d/.claude/credentials" ] && echo kept || echo gone)" \
        "$(awk -F'\t' -v n="$n" '$3 == n { f = 1 } END { print f ? "kept" : "gone" }' "$DOCKER_STUB_STATE/containers")"
}

clone() { mkdir -p "$d/knowledge/.git"; echo proposal > "$d/knowledge/.git/note"; }

# --- the three answers
orphan; tty n
assert_eq "no: nothing removed" "$(state) downs=$(downs) rc=$rc" "dir=kept ctr=kept downs=0 rc=0"
assert_contains "the question offers three answers" "$out" "[n/c/d]"
assert_contains "the missing path is named" "$out" "$work/gone"
assert_contains "and why it can be missing" "$out" "not mounted"
assert_contains "the container's size" "$out" "12MB (virtual 3.1GB)"
assert_contains "the directory" "$out" "$d"
assert_contains "what the container answer loses" "$out" "saved only in the container"
assert_contains "what the data answer loses" "$out" "logins"
orphan; tty ''
assert_eq "an empty answer is no" "$(state)" "dir=kept ctr=kept"
orphan; tty x
assert_eq "an unknown answer is no" "$(state)" "dir=kept ctr=kept"
orphan; tty c
assert_eq "container only: the container goes, the directory stays" "$(state) rc=$rc" "dir=kept ctr=gone rc=0"
assert_eq "with 'compose down' and no -v" "$(grep -c '^compose .* down$' "$DOCKER_STUB_LOG") $(grep -c 'down -v' "$DOCKER_STUB_LOG")" "1 0"
orphan; tty d
assert_eq "container and data: both go" "$(state) rc=$rc" "dir=gone ctr=gone rc=0"
assert_no_file "the directory itself" "$d"
assert_eq "with 'compose down -v'" "$(grep -c '^compose .* down -v$' "$DOCKER_STUB_LOG")" 1

# --- no container: no / data
orphan none; tty n
assert_contains "no container: two answers" "$out" "[n/d]"
assert_file "no container, no: kept" "$d/.claude/credentials"
orphan none; tty c
assert_file "no container: 'c' is not an answer" "$d/.claude/credentials"
orphan none; tty d
assert_eq "no container, data: the directory goes" "$(state) rc=$rc" "dir=gone ctr=gone rc=0"

# --- several orphans, one question each, after the old list's question
reset; mk "$work/gone" exited; d1=$d; mk "$work/gone2" exited; d2=$d
mkdir -p "$d1/build-caches/.trash/x"; echo t > "$d1/build-caches/.trash/x/f"
tty $'y\nd\nd'
assert_eq "old question then one per sandbox; a listed trash entry inside an orphan is tolerated" \
    "$([ -e "$d1" ] && echo kept || echo gone) $([ -e "$d2" ] && echo kept || echo gone) $rc" "gone gone 0"

# --- parameters ask nothing
orphan; run --container-only
assert_eq "--container-only without a terminal" "$(state) rc=$rc" "dir=kept ctr=gone rc=0"
orphan; tty y --container-only
assert_eq "--container-only at a terminal asks nothing" "$(asked) $(state)" "0 dir=kept ctr=gone"
orphan; run --container-and-data
assert_eq "--container-and-data" "$(state) rc=$rc" "dir=gone ctr=gone rc=0"
orphan none; run --container-only
assert_eq "--container-only with no container: nothing" "$(state) downs=$(downs) rc=$rc" "dir=kept ctr=gone downs=0 rc=0"
assert_contains "and it says so" "$out" "no container"
orphan none; run --container-and-data
assert_eq "--container-and-data with no container" "$(state)" "dir=gone ctr=gone"
orphan; run --container-and-data --yes
assert_eq "with --yes too" "$(state)" "dir=gone ctr=gone"

# --- --yes and pipes do not answer for a sandbox
orphan; run
assert_eq "</dev/null removes nothing" "$(state) downs=$(downs) rc=$rc" "dir=kept ctr=kept downs=0 rc=0"
assert_contains "</dev/null: listed, with what removes it" "$out" "--container-and-data"
orphan; run --yes
assert_eq "--yes without a terminal removes no sandbox" "$(state) downs=$(downs)" "dir=kept ctr=kept downs=0"
assert_contains "and says why" "$out" "--yes does not answer"
orphan; rc=0; out=$(printf 'd\nd\n' | bash "$GC" 2>&1) || rc=$?
assert_eq "a pipe answers nothing about a sandbox" "$(state) downs=$(downs)" "dir=kept ctr=kept downs=0"
orphan; tty n --yes
assert_contains "--yes at a terminal still asks about the sandbox" "$out" "[n/c/d]"
assert_eq "and takes the answer" "$(state)" "dir=kept ctr=kept"

# --- the conditions: what is not orphaned, and what is only listed
keeps() {   # <name>: with the most eager parameter nothing of d/n goes and no 'down' is sent
    local before; before=$(state)
    : > "$DOCKER_STUB_LOG"; run --container-and-data
    assert_eq "$1: kept" "$(state) downs=$(downs)" "$before downs=0"
}
orphan; mkdir "$work/gone"; keeps "the project exists"
assert_eq "an existing project is not listed" "$(printf '%s\n' "$out" | grep -c "$n")" 0
orphan; : > "$work/gone"; keeps "a file stands at the path"
orphan; ln -s "$tmp/nowhere" "$work/gone"; keeps "a dangling link stands at the path"
assert_eq "something is at the path: not listed" "$(printf '%s\n' "$out" | grep -c "$n")" 0
orphan; echo / > "$d/project-path"; echo SANDBOX_PROJECT_DIR=/ > "$d/.env"; keeps "the project is the root directory"
orphan; mkdir "$work/real"; printf '%s\n' "$work/real" > "$d/project-path"; keeps "project-path names an existing directory"
reset; mk "$work/disk/p" exited; keeps "the parent is missing"
assert_contains "parent missing: unavailable" "$out" "unavailable"
assert_contains "parent missing: the command" "$out" "mkdir -p $work/disk/p && cd $work/disk/p && ai-sandbox-rm"
assert_contains "parent missing: only when surely gone" "$out" "only if the project is surely gone"
assert_contains "parent missing: and it deletes the clone" "$out" "knowledge clone"
reset; mk "$work/disk/p" exited; mkdir "$work/disk"; keeps "the parent is empty (an unmounted disk)"
assert_contains "parent empty: unavailable" "$out" "unavailable"
if [ "$(id -u)" != 0 ]; then
    reset; mk "$work/disk/p" exited; mkdir -p "$work/disk/other"; chmod 100 "$work/disk"; keeps "the parent cannot be listed"
    assert_contains "parent unreadable: unavailable" "$out" "unavailable"
    chmod 700 "$work/disk"
fi
reset; mk "$work/disk/p" exited; printf '%s\n' "$work/disk/other" > "$d/project-path"; keeps "unavailable, project-path disagrees"
assert_eq "and no command is offered" "$(printf '%s\n' "$out" | grep -c 'ai-sandbox-rm')" 0
# the command printed for an unavailable one removes that sandbox
reset; mk "$work/disk/p" exited; run
cmd=$(printf '%s\n' "$out" | sed -n 's/.*\(mkdir -p .* ai-sandbox-rm\).*/\1/p' | head -n 1)
printf 'y\n' | PATH="$AI_SANDBOX_ROOT/bin:$PATH" bash -c "$cmd" >/dev/null 2>&1
assert_no_file "the printed command removes that sandbox" "$d"
# a mount point whose disk is gone: the parent still lists the name, but nothing can stat it
orphan; mkdir "$tmp/ls"; printf '#!/bin/sh\n%s "$@" || exit\necho gone\n' "$(command -v ls)" > "$tmp/ls/ls"; chmod +x "$tmp/ls/ls"
PATH="$tmp/ls:$PATH" keeps "the parent lists a name that cannot be stat'ed"
assert_contains "listed but not there: unavailable" "$out" "unavailable"
assert_contains "and the reason is true" "$out" "is listed in the directory above it but cannot be reached"
orphan running; keeps "a running container"
assert_contains "running: listed with docker stop" "$out" "docker stop $n"
orphan paused; keeps "a paused container"
orphan; DOCKER_STUB_FAIL=ps keeps "the container state is unknown"
assert_contains "unknown: said" "$out" "unknown"
reset; mk "$work/gone" exited; rm -f "${d:?}/project-path" "${d:?}/.env"; keeps "no recorded project"
assert_contains "no recorded project: listed" "$out" "no recorded project"
assert_eq "and without a command" "$(printf '%s\n' "$out" | grep -c 'ai-sandbox-rm')" 0

# --- recorded paths that disagree, and the reason said for each path
reset; mk "$work/gone" exited; mkdir "$work/real"; printf '%s\n' "$work/real" > "$d/project-path"; keeps "disagree, one is there"
assert_contains "disagree: said" "$out" "recorded paths disagree"
assert_contains "disagree: the .env path and its state" "$out" "$work/gone is not there"
assert_contains "disagree: the project-path one and its state" "$out" "$work/real is there"
assert_eq "disagree: not 'Nothing to reclaim.'" "$(printf '%s\n' "$out" | grep -c 'Nothing to reclaim')" 0
reset; mk "$work/gone" exited; printf '%s\n' "$work/disk/p" > "$d/project-path"; keeps "disagree, one unavailable"
assert_contains "the unavailable path is named with its reason" "$out" "$work/disk/p is not there and the directory above it is missing"
assert_contains "and the other is only not there" "$out" "$work/gone is not there and"
assert_eq "no false reason for it" "$(printf '%s\n' "$out" | grep -c "$work/gone is not there and the directory")" 0
reset; mk "$work/gone" exited; printf '%s\n' "$work/gone2" > "$d/project-path"; run
assert_contains "disagree, both gone: the question's listing names both" "$out" "$work/gone2 is not there"
reset; mk "$work/disk/p" exited; mkdir "$work/disk"; run
assert_contains "empty parent: said" "$out" "the directory above it is empty"

# --- checked again just before the removal
for how in c d; do
    orphan; export DOCKER_STUB_ON_SIZES="mkdir -p '$work/gone'"; tty $how; unset DOCKER_STUB_ON_SIZES
    assert_eq "$how: the project came back after the listing: nothing removed" "$(state) downs=$(downs)" "dir=kept ctr=kept downs=0"
    assert_contains "$how: and it is said" "$out" "skipped"
    orphan; export DOCKER_STUB_ON_SIZES="sed -i 's/exited/running/' '$DOCKER_STUB_STATE/containers'"; tty $how; unset DOCKER_STUB_ON_SIZES
    assert_eq "$how: started after the listing: nothing removed" "$(state) downs=$(downs)" "dir=kept ctr=kept downs=0"
done
orphan; export DOCKER_STUB_ON_DOWN="mkdir -p '$work/gone'"; run --container-and-data; unset DOCKER_STUB_ON_DOWN
assert_file "the project came back while the container was removed: the directory is kept" "$d/.claude/credentials"
assert_eq "and the run exits 1" "$rc" 1
orphan; clone
export DOCKER_STUB_ON_DOWN="printf 'c2\\t%s\\t%s\\trunning\\n' x '$n' > '$DOCKER_STUB_STATE/containers'"
DOCKER_STUB_DOWN_KEEPS=1 run --container-and-data; unset DOCKER_STUB_ON_DOWN
assert_file "a container that is there after 'down': nothing is moved or deleted" "$d/knowledge/.git/note"
orphan; mkdir -p "$d/build-caches"
exec {held}>"$d/build-caches/.lock"; flock "$held"
run --container-and-data
assert_eq "locked by another command: skipped" "$(state) downs=$(downs) rc=$rc" "dir=kept ctr=kept downs=0 rc=0"
assert_contains "and named" "$out" "$n: skipped"
exec {held}>&-

# --- removals that fail
for p in --container-only --container-and-data; do
    orphan; DOCKER_STUB_FAIL=down run $p
    assert_eq "$p, 'down' fails: kept, exit 1" "$(state) rc=$rc" "dir=kept ctr=kept rc=1"
    orphan; DOCKER_STUB_DOWN_KEEPS=1 run $p
    assert_eq "$p, 'down' leaves the container: kept, exit 1" "$(state) rc=$rc" "dir=kept ctr=kept rc=1"
    assert_eq "$p, 'down' leaves the container: no layers are counted as freed" "$(printf '%s\n' "$out" | grep -c 'own layers')" 0
done
if [ "$(id -u)" != 0 ]; then
    orphan; mkdir -p "$d/stuck/in"; echo x > "$d/stuck/in/f"; chmod 000 "$d/stuck"
    run --container-and-data
    assert_contains "a leftover: the command that finishes it" "$out" "sudo rm -rf $d"
    assert_eq "a leftover: exit 1" "$rc" 1
    chmod 700 "$d/stuck"
fi

# --- a sandbox without a compose file (a create that did not finish)
orphan none; rm -f "${d:?}/docker-compose.yml"; run --container-and-data
assert_eq "no compose file, no container: the directory goes" "$(state) rc=$rc" "dir=gone ctr=gone rc=0"
orphan; rm -f "${d:?}/docker-compose.yml"; run --container-and-data
assert_eq "no compose file but a container: kept" "$(state) rc=$rc" "dir=kept ctr=kept rc=1"

# --- the knowledge clone
orphan; clone; tty n
assert_contains "before: the question says where the clone goes" "$out" "$OK/$n"
assert_file "no: the clone stays" "$d/knowledge/.git/note"
orphan; clone; tty c
assert_file "container only: the clone stays" "$d/knowledge/.git/note"
assert_no_file "and nothing is moved" "$OK"
orphan; clone; run --container-and-data
assert_file "data: the clone is moved, not deleted" "$OK/$n/.git/note"
assert_no_file "the sandbox directory is gone" "$d"
assert_contains "after: said where" "$out" "moved the knowledge clone to $OK/$n"
mk "$work/gone" none; clone; echo second > "$d/knowledge/second"; run --container-and-data
assert_file "a second one does not overwrite the first" "$OK/$n/.git/note"
assert_eq "and gets a suffix" "$(cat "$OK/$n"-*/second 2>/dev/null)" second
assert_no_file "nor nest inside it" "$OK/$n/knowledge"
orphan; mkdir "$d/knowledge"; run --container-and-data
assert_no_file "an empty clone is not kept" "$OK"
orphan; clone; : > "$OK"; run --container-and-data
assert_file "a failed move keeps the directory" "$d/knowledge/.git/note"
assert_file "with its data" "$d/.claude/credentials"
assert_eq "exit 1" "$rc" 1
assert_contains "and says so" "$out" "could not move the knowledge clone"
rm -f "${OK:?}"

# --- sizes and the freed space, the images of the removed containers
printf '%s\t%s\t%s\t%s\t%s\n' "$IMG" 3.1GB 1.2GB yes - > "$tmp/image"
image() { cp "$tmp/image" "$DOCKER_STUB_STATE/images"; }
orphan; image; run --container-and-data --dry-run
assert_contains "dry run: the containers' own layers are counted" "$out" "would free 12 MB of their own layers"
assert_contains "dry run: the data" "$out" "The directories above take about"
assert_contains "dry run: the image after the removals" "$out" "After the updates or removals above"
orphan; image; tty y --dry-run
assert_contains "dry run at a terminal: what it would free if answered" "$out" "would free 12 MB of their own layers"
assert_contains "and the image" "$out" "After the updates or removals above"
orphan; image; run --dry-run
assert_eq "dry run without a terminal or parameter: nothing is freed for sandboxes" \
    "$(printf '%s\n' "$out" | grep -c -e 'own layers' -e 'After the updates')" 0
orphan; image; run --container-only
assert_contains "run: the removed containers' layers" "$out" "freed 12 MB of their own layers"
assert_eq "run: and then their image" "$(grep -c "^rmi $IMG" "$DOCKER_STUB_LOG")" 1
assert_contains "the sweep comes last" "${out##*own layers}" "Removing unused untagged"
orphan; sed -i 's/\t12MB.*$/\t?/' "$DOCKER_STUB_STATE/containers"; run --container-only
assert_contains "a size docker did not give is said" "$out" "size unknown"

# --- a "Kept:" line is not followed by "No old files or revisions are left"
for kept in revisions stores; do
    orphan; image
    if [ $kept = revisions ]; then
        mkdir -p "$AI_SANDBOX_ROOT/installed/rev/old"; DOCKER_STUB_PS=x-agent run
    else
        mkdir -p "$AI_SANDBOX_ROOT/shared/cache"; printf '      - "%s/shared/cache:/c"\n' "$AI_SANDBOX_ROOT" >> "$d/docker-compose.yml"; run
    fi
    assert_contains "kept $kept: said" "$out" "Kept: "
    assert_eq "kept $kept: nothing says no old files or revisions are left" "$(printf '%s\n' "$out" | grep -c 'No old files or revisions')" 0
    rm -rf "${AI_SANDBOX_ROOT:?}/installed/rev/old" "${AI_SANDBOX_ROOT:?}/shared/cache"
done

# --- the dry run with every parameter
for opts in "" "--yes" "--container-only" "--container-and-data" "--yes --container-and-data"; do
    for how in tty pipe; do
        orphan; clone; before=$(snap "$HOME")
        if [ $how = tty ]; then tty d --dry-run $opts; else run $opts --dry-run; fi
        assert_eq "dry run '$opts' ($how): nothing changed, nothing asked" "$(state) downs=$(downs) rc=$rc asked=$(asked)" "dir=kept ctr=kept downs=0 rc=0 asked=0"
        assert_eq "dry run '$opts' ($how): HOME untouched" "$(snap "$HOME")" "$before"
        assert_contains "dry run '$opts' ($how): the sandbox with its directory" "$out" "$d"
        assert_contains "dry run '$opts' ($how): the last line" "$(last)" "nothing is changed"
        case "$opts $how" in
            *--container-only*) assert_contains "'$opts' ($how): preview" "$(last)" "removes their containers" ;;
            *--container-and-data*) assert_contains "'$opts' ($how): preview" "$(last)" "removes their containers and data" ;;
            *tty) assert_contains "'$opts' ($how): preview" "$(last)" "asks about each" ;;
            *) assert_contains "'$opts' ($how): preview" "$(last)" "only lists" ;;
        esac
    done
done

# --- docker does not answer
orphan; DOCKER_STUB_NO_DAEMON=1 run --container-and-data
assert_eq "no daemon: no sandbox is removed, exit 1" "$(state) downs=$(downs) rc=$rc" "dir=kept ctr=kept downs=0 rc=1"
assert_contains "no daemon: the state is unknown" "$out" "unknown"
assert_eq "no daemon: one line about docker" "$(printf '%s\n' "$out" | grep -ci docker)" 1
orphan; DOCKER_STUB_NO_DAEMON=1 tty d
assert_eq "no daemon at a terminal: nothing asked, nothing removed" "$(asked) $(state)" "0 dir=kept ctr=kept"

# --- the printed push command (a guard of existing behaviour: it collects a proposal)
reset
git config --global user.email t@example.com; git config --global user.name t; git config --global init.defaultBranch main
export AI_KNOWLEDGE_GIT_TIMEOUT=20
DOCKER_STUB_IMAGES="$(ai_sandbox_image_name base) $(ai_sandbox_image_name docker) $(ai_sandbox_image_name base gui) $(ai_sandbox_image_name docker gui)"; export DOCKER_STUB_IMAGES
remote="$tmp/remote.git"; git init -q --bare "$remote"
bash "$REPO_ROOT/bin/ai/ai-knowledge" init "file://$remote" >"$tmp/init.out" 2>&1 || cat "$tmp/init.out"
proj="$work/kproj"; mkdir "$proj"; mk "$proj" none
echo SANDBOX_KNOWLEDGE=2 >> "$d/.env"; mkdir -p "$d/knowledge"
bash "$REPO_ROOT/bin/ai/ai-knowledge" sync "$proj" >"$tmp/sync.out" 2>&1 || cat "$tmp/sync.out"
SANDBOX_STATUS_DIR="$d/status" SANDBOX_KNOWLEDGE_ORIGIN="$d/knowledge-origin.git" SANDBOX_KNOWLEDGE_CLONE="$d/knowledge" \
    bash "$REPO_ROOT/bin/ai/image/sandbox-knowledge-sync" >/dev/null 2>&1
branch="proposal/$(date +%F)-orphan-abcd"
git -C "$d/knowledge" checkout -q -b "$branch" main
mkdir -p "$d/knowledge/proposals"; echo idea > "$d/knowledge/proposals/orphan.md"
git -C "$d/knowledge" add -A; git -C "$d/knowledge" commit -qm idea; git -C "$d/knowledge" checkout -q main
rmdir "$proj"
run
push=$(printf '%s\n' "$out" | sed -n 's/.*\(mkdir -p .*sync --all.*}\).*/\1/p' | head -n 1)
assert_contains "current knowledge: the push command is offered" "$push" "rmdir $proj"
PATH="$AI_SANDBOX_ROOT/bin:$PATH" bash -c "$push" >"$tmp/push.out" 2>&1
assert_eq "and it collects the proposal" "$(git -C "$remote" show-ref -q "refs/heads/$branch" && echo pushed || cat "$tmp/push.out")" pushed
assert_no_file "and takes the project directory away again" "$proj"
sed -i 's/^SANDBOX_KNOWLEDGE=2$/SANDBOX_KNOWLEDGE=1/' "$d/.env"; run
assert_eq "stale: no push command" "$(printf '%s\n' "$out" | grep -c 'sync --all;')" 0
assert_contains "stale: said that sync does not reach it" "$out" "does not reach"
assert_contains "stale: with the clone's path" "$out" "$d/knowledge"
sed -i '/^SANDBOX_KNOWLEDGE=/d' "$d/.env"; run
assert_contains "unstamped: the same" "$out" "does not reach"
unset DOCKER_STUB_STATE DOCKER_STUB_IMAGES
chmod -R u+w "${tmp:?}"; rm -rf "${tmp:?}"
finish
