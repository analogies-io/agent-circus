#!/usr/bin/env bash
# ai-sandbox-housekeeping.sh: the state of a container and the sweep of the unused untagged ai-sandbox
# images, which the doctor and gc share. Against the stub docker's DOCKER_STUB_STATE.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

fake_home >/dev/null; T="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-housekeeping.sh"
export DOCKER_STUB_STATE="$T/state"; mkdir -p "$DOCKER_STUB_STATE"

id() { printf 'sha256:%s%060d' "$1" 0; }            # <4 hex>: a full image id whose short form is <4 hex>00000000
MINE=$(id aaaa); HELD=$(id bbbb); FOREIGN=$(id cccc); TAGGED=$(id dddd)
reset_state() {
    printf '%s\t%s\t%s\t%s\t%s\n' "$MINE" 3.1GB 1.2GB yes - "$HELD" 2GB 500MB yes - \
        "$FOREIGN" 700MB 700MB no - "$TAGGED" 4GB 4GB yes ai-sandbox:base-u1000 > "$DOCKER_STUB_STATE/images"
    printf '%s\t%s\t%s\t%s\n' c1 "$HELD" one-agent exited c2 "$TAGGED" two-agent running > "$DOCKER_STUB_STATE/containers"
    : > "$DOCKER_STUB_LOG"
}
sweep() { ai_sandbox_images_sweep "$@" >"$T/out" 2>&1; echo $?; }
removed() { grep -E '^rmi ' "$DOCKER_STUB_LOG" | tr '\n' ';'; }
out() { cat "$T/out"; }
has_image() { grep -c "^$1"$'\t' "$DOCKER_STUB_STATE/images"; }

# --- container state -------------------------------------------------------------------------------------
reset_state
assert_eq "state: running" "$(ai_sandbox_container_state two-agent)" running
assert_eq "state: stopped" "$(ai_sandbox_container_state one-agent)" stopped
assert_eq "state: none" "$(ai_sandbox_container_state other-agent)" none
assert_eq "state: a name is matched whole" "$(ai_sandbox_container_state one)" none
assert_eq "state: a failed query is unknown" "$(DOCKER_STUB_FAIL=ps ai_sandbox_container_state one-agent)" unknown
assert_eq "state: no daemon is unknown" "$(DOCKER_STUB_NO_DAEMON=1 DOCKER_STUB_STATE= ai_sandbox_container_state one-agent)" unknown
printf '%s\t%s\t%s\t%s\n' c3 "$HELD" p-agent paused >> "$DOCKER_STUB_STATE/containers"
assert_eq "state: paused is not stopped" "$(ai_sandbox_container_state p-agent)" running

# --- the sweep ------------------------------------------------------------------------------------------
reset_state
rc=$(sweep remove)
assert_eq "remove: exit 0" "$rc" 0
assert_eq "remove: only the unused marked untagged image, without -f" "$(removed)" "rmi $MINE;"
assert_contains "it says what it removed" "$(out)" "aaaa00000000"
assert_contains "the range: unique to full" "$(out)" "at least 1.2 GB, at most 3.1 GB"
assert_contains "the held one names its holder" "$(out)" "bbbb00000000  2GB  in use by one-agent"
assert_contains "the foreign one has its command" "$(out)" "docker rmi cccc00000000"
assert_eq "the tagged one is not listed" "$(grep -c dddd "$T/out")" 0
assert_eq "no build cache: no prune line" "$(grep -c 'builder prune' "$T/out")" 0

reset_state
rc=$(DOCKER_STUB_BUILD_CACHE=19.42GB sweep list)
assert_eq "list: exit 0" "$rc" 0
assert_eq "list: nothing removed" "$(removed)" ""
assert_eq "list: only read-only questions" \
    "$(awk '{print $1" "$2}' "$DOCKER_STUB_LOG" | grep -v -E '^(info|image ls|ps -a|inspect -f|history --no-trunc|system df)' | grep -c .)" 0
assert_contains "list: would remove" "$(out)" "would remove"
assert_contains "list: the build cache with its command" "$(out)" "Build cache: 19.42GB; remove with: docker builder prune"
assert_contains "list: and whose it is" "$(out)" "every project"
assert_eq "list: nothing is after anything" "$(grep -c 'After the' "$T/out")" 0

reset_state
rc=$(sweep list one-agent)
assert_contains "list after removals: the held image is shown as freed then" "$(out)" "After the updates or removals above"
assert_contains "with its own range" "$(out)" "at least 500 MB, at most 2.0 GB"
assert_eq "and not as staying in use" "$(grep -c 'in use by one-agent' "$T/out")" 0
assert_eq "list after removals: nothing removed" "$(removed)" ""
rc=$(sweep remove one-agent)
assert_eq "remove never takes an image a container still holds" "$(removed)" "rmi $MINE;"

reset_state; printf '%s\t%s\t%s\t%s\n' c4 "$HELD" three-agent exited >> "$DOCKER_STUB_STATE/containers"
rc=$(sweep list one-agent)
assert_contains "one holder stays: the image stays" "$(out)" "in use by one-agent, three-agent"
assert_eq "and nothing is after" "$(grep -c 'After the' "$T/out")" 0

for q in imagels ps inspect; do
    reset_state; rc=$(DOCKER_STUB_FAIL=$q sweep remove)
    assert_eq "failed $q: nothing removed" "$(removed)" ""
    assert_eq "failed $q: exit 1" "$rc" 1
    assert_contains "failed $q: says so" "$(out)" "nothing is removed"
done
reset_state; rc=$(DOCKER_STUB_FAIL=history sweep remove)
assert_eq "failed history: nothing removed" "$(removed)" ""
assert_eq "failed history: exit 1" "$rc" 1
assert_contains "failed history: named" "$(out)" "aaaa00000000  3.1GB  its history could not be read"
reset_state; rc=$(DOCKER_STUB_NO_DAEMON=1 DOCKER_STUB_STATE= sweep remove)
assert_eq "no daemon: exit 1" "$rc" 1
assert_eq "no daemon: one line" "$(grep -c . "$T/out")" 1
assert_eq "no daemon: nothing removed" "$(removed)" ""

reset_state; rc=$(DOCKER_STUB_FAIL=df sweep remove)
assert_contains "df fails: the full size as the most" "$(out)" "at most 3.1 GB"
assert_contains "df fails: why" "$(out)" "docker system df -v failed"
assert_eq "df fails: no least" "$(grep -c 'at least' "$T/out")" 0
assert_eq "df fails: still removed" "$(removed)" "rmi $MINE;"
reset_state; rc=$(AI_SANDBOX_DF_TIMEOUT=1 DOCKER_STUB_DF_SLEEP=20 sweep remove)
assert_contains "df too slow: says so" "$(out)" "took over 1 s"
assert_eq "df too slow: still removed" "$(removed)" "rmi $MINE;"
reset_state; rc=$(DOCKER_STUB_DF_RAW='TYPE TOTAL' sweep remove)
assert_contains "df unreadable: says so" "$(out)" "not in the expected form"
assert_eq "df unreadable: still removed" "$(removed)" "rmi $MINE;"

reset_state; rc=$(DOCKER_STUB_FAIL="rmi:$MINE" sweep remove)
assert_eq "rmi fails: exit 1" "$rc" 1
assert_contains "rmi fails: named" "$(out)" "aaaa00000000: could not be removed"
assert_eq "rmi fails: the image is still there" "$(has_image "$MINE")" 1

# a build in another terminal can give a listed image a tag again before the rmi: it stays
reset_state; rc=$(DOCKER_STUB_TAG_LATE="$MINE" sweep remove)
assert_eq "tagged since the listing: not removed" "$(removed)" ""
assert_eq "tagged since the listing: exit 0" "$rc" 0
assert_contains "tagged since the listing: said" "$(out)" "aaaa00000000  3.1GB  has a tag now; kept"
reset_state; rc=$(DOCKER_STUB_FAIL=imageinspect sweep remove)
assert_eq "tags unreadable: not removed" "$(removed)" ""
assert_eq "tags unreadable: exit 1" "$rc" 1
assert_contains "tags unreadable: said" "$(out)" "aaaa00000000: its tags could not be read; not removed"
reset_state; rc=$(DOCKER_STUB_FAIL=inspect-empty sweep remove)
assert_eq "an empty inspect answer: exit 1" "$rc" 1
assert_contains "an empty inspect answer: a message" "$(out)" "could not inspect a container; nothing is removed"
assert_eq "an empty inspect answer: no bash error" "$(grep -c 'bad array subscript' "$T/out")" 0
# the stub refuses what the real client refuses, or a test of a wrong rmi would pass
reset_state
assert_eq "stub: rmi of an image a container uses fails" "$(docker rmi "$HELD" >/dev/null 2>&1; echo $?) $(has_image "$HELD")" "1 1"
assert_eq "stub: rmi of an unknown id fails" "$(docker rmi sha256:beef >/dev/null 2>&1; echo $?)" 1
assert_eq "stub: rmi by tag of an unused image works" "$(docker rmi "$FOREIGN" >/dev/null 2>&1; echo $?) $(has_image "$FOREIGN")" "0 0"

reset_state; : > "$DOCKER_STUB_STATE/images"
rc=$(sweep remove)
assert_contains "no untagged image: says so" "$(out)" "No unused untagged ai-sandbox image"

for m in dry-run ""; do
    reset_state; rc=$(sweep "$m")
    assert_eq "mode '$m': exit 2" "$rc" 2
    assert_eq "mode '$m': docker is not asked and nothing is removed" "$(grep -c . "$DOCKER_STUB_LOG")" 0
done

# gc runs under 'set -euo pipefail': the sweep still finishes its report there.
strict() { bash -c 'set -euo pipefail; . "$1/bin/ai/ai-sandbox-lib.sh"; . "$1/bin/ai/ai-sandbox-housekeeping.sh"; shift; ai_sandbox_images_sweep "$@"' _ "$REPO_ROOT" "$@" >"$T/out" 2>&1; echo $?; }
reset_state
assert_eq "strict shell: exit 0" "$(DOCKER_STUB_BUILD_CACHE=1GB strict list one-agent)" 0
assert_contains "strict shell: reaches the last line" "$(out)" "builder prune"
assert_eq "strict shell, df and history failing: exit 1" "$(DOCKER_STUB_FAIL='df history' strict remove)" 1
assert_contains "strict shell: still reports what stays" "$(out)" "Untagged images that stay:"

# --- the removal of a sandbox, which ai-sandbox-rm and gc share -----------------------------------------
new_sandbox() {   # <name>: a sandbox directory with a compose file and a display to stop
    d="$AI_SANDBOX_ROOT/$1"; mkdir -p "$d/knowledge"
    printf 'services:\n  s:\n    container_name: "%s"\n' "$1" > "$d/docker-compose.yml"; : > "$d/.env"
    printf '#!/bin/sh\necho stopped >> "%s"\n' "$T/display.log" > "$d/stop-display.sh"; chmod +x "$d/stop-display.sh"
    : > "$T/display.log"; : > "$T/hook.log"; : > "$DOCKER_STUB_LOG"
}
hook_ok() { printf '%s|%s|%s\n' "$1" "$(grep -c ' down -v' "$DOCKER_STUB_LOG")" "$([ -d "$1/knowledge" ] && echo there)" >> "$T/hook.log"; }
hook_bad() { hook_ok "$1"; return 1; }
remove() { local rc=0; ai_sandbox_remove_sandbox "$@" >"$T/out" 2>&1 || rc=$?; echo "$rc"; }

new_sandbox r1-agent
assert_eq "removal: 0" "$(remove "$d" r1-agent)" 0
assert_contains "removal: compose down -v of that sandbox" "$(cat "$DOCKER_STUB_LOG")" "compose -f $d/docker-compose.yml --env-file $d/.env down -v"
assert_eq "removal: the display is stopped" "$(cat "$T/display.log")" stopped
assert_no_file "removal: the directory is gone" "$d"
new_sandbox r2-agent
assert_eq "container stays, no step given: 1" "$(DOCKER_STUB_FAIL=down remove "$d" r2-agent)" 1
assert_no_file "container stays, no step given: the directory goes, as ai-sandbox-rm does" "$d"
new_sandbox r3-agent
assert_eq "container stays, a step given: 1" "$(DOCKER_STUB_FAIL=down remove "$d" r3-agent hook_ok)" 1
assert_file "container stays, a step given: the directory is kept" "$d/docker-compose.yml"
assert_eq "container stays, a step given: the step is not run, the display not stopped" "$(cat "$T/hook.log" "$T/display.log")" ""
new_sandbox r4-agent
assert_eq "with a step: 0" "$(remove "$d" r4-agent hook_ok)" 0
assert_eq "the step runs after the container went and before the directory goes" "$(cat "$T/hook.log")" "$d|1|there"
assert_no_file "with a step: the directory is gone" "$d"
new_sandbox r5-agent
assert_eq "the step fails: 3" "$(remove "$d" r5-agent hook_bad)" 3
assert_file "the step fails: the directory is kept" "$d/docker-compose.yml"
if [ "$(id -u)" != 0 ]; then
    new_sandbox r6-agent; mkdir -p "$d/locked/inner"; : > "$d/locked/inner/f"; chmod 000 "$d/locked"
    assert_eq "something is left: 2" "$(remove "$d" r6-agent)" 2
    assert_contains "something is left: the fix-up command" "$(out)" "sudo rm -rf $d"
    chmod 700 "$d/locked"; rm -rf "${d:?}"
fi
# pin: ai-sandbox-rm removes the directory and exits 0 when 'compose down -v' fails, as before the move
mkdir -p "$T/work/rm"; d=$(ai_sandbox_dir_for "$T/work/rm"); new_sandbox "$(basename "$d")"
printf '%s\n' "$T/work/rm" > "$d/project-path"
assert_eq "pin: ai-sandbox-rm with a failing down" "$(cd "$T/work/rm" && printf 'y\n' | DOCKER_STUB_FAIL=down bash "$REPO_ROOT/bin/ai/ai-sandbox-rm" >/dev/null 2>&1; echo $?) $([ -e "$d" ] && echo kept || echo gone)" "0 gone"

# --- the marker the sweep reads is in the image create generates ----------------------------------------
unset DOCKER_STUB_STATE
mkdir -p "$T/work/p"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$T/work/p" >"$T/c.out" 2>&1 || cat "$T/c.out"
assert_ne "the generated Dockerfile writes the marker" \
    "$(grep -v '^[[:space:]]*#' "$AI_SANDBOX_ROOT/image/build/Dockerfile" | grep -cF "> $AI_SANDBOX_IMAGE_MARKER")" 0

rm -rf "${T:?}"
finish
