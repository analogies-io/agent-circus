#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
proj="$tmp/work/p"; mkdir -p "$proj"
dir="$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$proj")-agent"
mkdir -p "$dir/.antigravity/extensions/ext-a" "$AI_SANDBOX_ROOT/shared"
printf '%s\n' "$proj" > "$dir/project-path"
printf 'working_dir: "%s"\n' "$proj" > "$dir/docker-compose.yml"
echo payload > "$dir/.antigravity/extensions/ext-a/package.json"

# M2: the first sandbox to migrate MOVES its copy into shared/.
bash "$REPO_ROOT/bin/ai/ai-sandbox-migrate" >"$tmp/m" 2>&1 || { echo FAILED; cat "$tmp/m"; }
assert_file "extensions moved to shared" \
            "$AI_SANDBOX_ROOT/shared/antigravity-extensions/ext-a/package.json"
assert_no_file "sandbox copy gone" "$dir/.antigravity/extensions/ext-a"

# A second sandbox with its own copy is REPORTED, never silently deleted.
dir2="$AI_SANDBOX_ROOT/other-agent"
mkdir -p "$dir2/.antigravity/extensions/ext-b" "$tmp/work/other"   # its project exists: no sandbox without one here
printf '%s\n' "$tmp/work/other" > "$dir2/project-path"
echo payload > "$dir2/.antigravity/extensions/ext-b/package.json"
out=$(bash "$REPO_ROOT/bin/ai/ai-sandbox-migrate" 2>&1)
assert_file     "duplicate left in place" "$dir2/.antigravity/extensions/ext-b/package.json"
assert_contains "duplicate reported"      "$out" 'ai-sandbox-gc'

# Rows whose third field is empty live only in the container: M2 must not invent
# a sandbox-side directory for them.
assert_no_file "container-only row not materialised" "$dir/.antigravity-ide"

# gc removes nothing without confirmation.
bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" </dev/null >"$tmp/gc" 2>&1 || true
assert_file "gc without confirmation removes nothing" \
            "$dir2/.antigravity/extensions/ext-b/package.json"
assert_contains "gc lists what it would remove" "$(cat "$tmp/gc")" 'other-agent'

bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" --yes >/dev/null 2>&1 || true
assert_no_file "gc --yes removes the duplicate" "$dir2/.antigravity/extensions/ext-b"
assert_file    "gc kept the shared copy" \
               "$AI_SANDBOX_ROOT/shared/antigravity-extensions/ext-a/package.json"

# A store that left the shared table is stale only once no compose file binds
# it: an older sandbox's compose file still mounts shared/cache read-write.
mkdir -p "$AI_SANDBOX_ROOT/shared/cache" "$AI_SANDBOX_ROOT/shared/npm"
echo payload > "$AI_SANDBOX_ROOT/shared/cache/x"; echo payload > "$AI_SANDBOX_ROOT/shared/npm/x"
printf '      - "%s/shared/cache:/home/dev/.cache"\n' "$AI_SANDBOX_ROOT" >> "$dir/docker-compose.yml"
out=$(bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" </dev/null 2>&1)
assert_contains "gc reports the still-mounted store as kept" "$out" "Kept: shared stores"
assert_contains "gc names the sandbox holding it" "$out" "$(basename "$dir")"
bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" --yes >/dev/null 2>&1 || true
assert_file    "gc keeps a store an old compose file mounts" "$AI_SANDBOX_ROOT/shared/cache/x"
assert_no_file "gc removes a store nothing mounts"          "$AI_SANDBOX_ROOT/shared/npm/x"
rm -rf "$AI_SANDBOX_ROOT/shared/cache"

# Trash leftovers (D4/D8): gc lists */build-caches/.trash/* entries, removes
# them after confirmation, and once nothing remains (no duplicates, no stale
# stores, no trash, no legacy images) reports "Nothing to reclaim." -- an
# undeletable entry is reported with "sudo rm -rf" rather than aborting the run.
mkdir -p "$dir/build-caches/.trash/x"
echo payload > "$dir/build-caches/.trash/x/file"
out=$(bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" </dev/null 2>&1)
assert_contains "gc lists the trash leftover" "$out" "$dir/build-caches/.trash/x"
assert_file "gc without confirmation leaves the trash entry" "$dir/build-caches/.trash/x/file"
bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" --yes >/dev/null 2>&1 || true
assert_no_file "gc --yes removes the trash entry" "$dir/build-caches/.trash/x"

out=$(bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" </dev/null 2>&1)
assert_contains "nothing to reclaim once trash is gone too" "$out" "Nothing to reclaim."

if [ "$(id -u)" != 0 ]; then
    mkdir -p "$dir/build-caches/.trash/y/locked/inner"
    echo stuck > "$dir/build-caches/.trash/y/locked/inner/file"
    chmod 000 "$dir/build-caches/.trash/y/locked"
    out=$(bash "$REPO_ROOT/bin/ai/ai-sandbox-gc" --yes 2>&1); rc=$?
    assert_eq "gc does not abort on an undeletable trash entry" "$rc" 0
    assert_contains "gc names sudo rm -rf for the undeletable leftover" "$out" "sudo rm -rf"
    assert_contains "gc names the leftover path" "$out" "$dir/build-caches/.trash/y"
    # restore permissions so the final cleanup below can remove the tree
    chmod 700 "$dir/build-caches/.trash/y/locked" 2>/dev/null || true
    rm -rf "$dir/build-caches/.trash/y"
fi

# Idempotence: with nothing left to do, migrate is silent.
out=$(bash "$REPO_ROOT/bin/ai/ai-sandbox-migrate" 2>&1)
assert_eq "migrate silent when nothing to do" "$out" ''

# The extension bootstrap seeds from the host when the host has extensions.
fake_home >/dev/null; tmp2="$FAKE_HOME_DIR"
mkdir -p "$AI_SANDBOX_ROOT/bin" "$HOME/.antigravity-ide/extensions/ide-ext"
echo payload > "$HOME/.antigravity-ide/extensions/ide-ext/package.json"
bash "$REPO_ROOT/bin/ai/ai-sandbox-extensions" >"$tmp2/ext" 2>&1 || true
assert_file "extensions seeded from the host" \
            "$AI_SANDBOX_ROOT/shared/antigravity-ide-extensions/ide-ext/package.json"

# With no -gui image the install step refuses clearly (the IDE is only in the -gui images); with
# one, it runs the IDE from that image. Nothing is seeded from the host here, so it must install.
rm -rf "$AI_SANDBOX_ROOT/shared/antigravity-ide-extensions"
mkdir -p "$tmp2/bin"
out=$(DOCKER_STUB_IMAGES="$(ai_sandbox_image_name base) $(ai_sandbox_image_name docker)" HOME="$tmp2/emptyhome" AI_SANDBOX_ROOT="$tmp2/emptyroot" bash "$REPO_ROOT/bin/ai/ai-sandbox-extensions" 2>&1) || true
assert_contains "extensions: only headless images, refuses clearly" "$out" "no -gui sandbox image exists"
: > "$DOCKER_STUB_LOG"
out=$(DOCKER_STUB_IMAGES="$(ai_sandbox_image_name base gui)" HOME="$tmp2/emptyhome" AI_SANDBOX_ROOT="$tmp2/emptyroot" bash "$REPO_ROOT/bin/ai/ai-sandbox-extensions" 2>&1) || true
assert_contains "extensions: a -gui image is used" "$(cat "$DOCKER_STUB_LOG")" "antigravity2-ide"
assert_contains "extensions: and names it" "$out" "using $(ai_sandbox_image_name base gui)"

# The image must no longer bake extensions in -- shared/ is now their only home.
proj2="$tmp2/work/q"; mkdir -p "$proj2"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$proj2" >>"$tmp2/o" 2>&1 || true
df=$(cat "$AI_SANDBOX_ROOT/image/build/Dockerfile")
case "$df" in
    *"--install-extension"*) TESTS_RUN=$((TESTS_RUN+1)); _fail "image bakes no extensions" "still installs them" ;;
    *)                       TESTS_RUN=$((TESTS_RUN+1)); _pass "image bakes no extensions" ;;
esac

rm -rf "$tmp" "$tmp2"

# --- options, the dry run and the sweep of the images --------------------------------------------------
fake_home >/dev/null; tmp3="$FAKE_HOME_DIR"
GC="$REPO_ROOT/bin/ai/ai-sandbox-gc"
PTY="$REPO_ROOT/tests/ai-sandbox/pty-run.py"
export DOCKER_STUB_STATE="$tmp3/state"; mkdir -p "$DOCKER_STUB_STATE"
IMG="sha256:aaaa$(printf '%060d' 0)"
trash="$AI_SANDBOX_ROOT/p-agent/build-caches/.trash/x"
reset() {
    mkdir -p "$trash"; echo payload > "$trash/file"
    printf '%s\t%s\t%s\t%s\t%s\n' "$IMG" 3.1GB 1.2GB yes - > "$DOCKER_STUB_STATE/images"
    : > "$DOCKER_STUB_STATE/containers"; : > "$DOCKER_STUB_LOG"
}
left() { echo "files=$([ -e "$trash/file" ] && echo kept || echo gone) rmi=$(grep -c '^rmi ' "$DOCKER_STUB_LOG")"; }
run() { rc=0; out=$(bash "$GC" "$@" </dev/null 2>&1) || rc=$?; }
tty() { rc=0; out=$(python3 "$PTY" --answer "$1" -- bash "$GC" "${@:2}" 2>&1) || rc=$?; }
asked() { printf '%s\n' "$out" | grep -c '\[y/N\]'; }
# the docker questions that change nothing
writes() { grep -cvE '^(info|images|image ls|image inspect|ps|inspect -f|history|system df)( |$)' "$DOCKER_STUB_LOG"; }

for bad in "--bogus" "--yes --bogus" "yes" "--container-only --container-and-data"; do
    reset; run $bad
    assert_eq "'$bad': exit 2" "$rc" 2
    assert_eq "'$bad': nothing removed, docker not asked" "$(left) asked=$(grep -c . "$DOCKER_STUB_LOG")" "files=kept rmi=0 asked=0"
    assert_contains "'$bad': the usage" "$out" "usage: ai-sandbox-gc"
done

reset; run
assert_eq "</dev/null removes nothing" "$(left)" "files=kept rmi=0"
assert_eq "</dev/null: exit 0" "$rc" 0
assert_contains "</dev/null: the images are listed" "$out" "aaaa00000000"
assert_contains "</dev/null: and how they are removed" "$out" "Images are removed only at a terminal"

reset; rc=0; out=$(printf 'y\n' | bash "$GC" 2>&1) || rc=$?
assert_eq "a piped y answers the old confirmation only" "$(left)" "files=gone rmi=0"

# half a terminal is not one: neither stream alone lets the images be removed
reset; python3 "$PTY" --stdin pipe --answer y -- bash "$GC" >/dev/null 2>&1
assert_eq "stdin a pipe, stdout a terminal: no image removed" "$(left)" "files=gone rmi=0"
reset; python3 "$PTY" --answer y -- bash -c 'bash "$1" | cat' _ "$GC" >/dev/null 2>&1
assert_eq "stdout a pipe, stdin a terminal: no image removed" "$(left)" "files=gone rmi=0"
reset; tty n
assert_eq "a refusal at a terminal keeps the files and still sweeps the images" "$(left)" "files=kept rmi=1"
assert_eq "a refusal: exit 0" "$rc" 0
assert_contains "a refusal is said" "$out" "Cancelled."
reset; tty y
assert_eq "a yes at a terminal: both" "$(left)" "files=gone rmi=1"
assert_eq "one question only" "$(asked)" 1
assert_contains "the images come after the files" "${out##*Reclaimed.}" "Removing unused untagged"

reset; run --yes
assert_eq "--yes: both, no question" "$(left) asked=$(asked)" "files=gone rmi=1 asked=0"
run --yes
assert_contains "nothing old to reclaim: said" "$out" "Nothing to reclaim."
reset; rm -rf "$trash"; run --yes
assert_eq "nothing old to reclaim: the images are still swept" "$(grep -c '^rmi ' "$DOCKER_STUB_LOG")" 1

for opt in --container-only --container-and-data; do
    reset; tty y $opt
    assert_eq "$opt: asks nothing, keeps the old targets, sweeps" "$(left) asked=$(asked)" "files=kept rmi=1 asked=0"
    assert_contains "$opt: says what removes the old targets" "$out" "--yes removes"
    reset; run $opt
    assert_eq "$opt without a terminal: the same" "$(left)" "files=kept rmi=1"
    reset; run $opt --yes
    assert_eq "$opt --yes: removes the old targets too" "$(left)" "files=gone rmi=1"
done

reset
before=$(snap "$HOME")
for opts in "" "--yes" "--container-only" "--container-and-data" "--yes --container-only" "--container-and-data --yes"; do
    for how in tty pipe; do
        : > "$DOCKER_STUB_LOG"
        if [ $how = tty ]; then tty y --dry-run $opts; else run $opts --dry-run; fi
        assert_eq "dry run '$opts' ($how): nothing changed, nothing asked" "$(left) asked=$(asked) rc=$rc writes=$(writes)" "files=kept rmi=0 asked=0 rc=0 writes=0"
        assert_eq "dry run '$opts' ($how): HOME untouched" "$(snap "$HOME")" "$before"
        assert_contains "dry run '$opts' ($how): the files with their size" "$out" "$trash"
        assert_contains "dry run '$opts' ($how): the images with theirs" "$out" "at least 1.2 GB, at most 3.1 GB"
        case $opts in
            *--yes*) assert_contains "dry run '$opts' ($how): says it removes without asking" "$out" "removes the above without asking" ;;
            *--container*) assert_contains "dry run '$opts' ($how): says it only lists" "$out" "only lists the above" ;;
            *) assert_contains "dry run '$opts' ($how): says it asks" "$out" "asks before it removes the above" ;;
        esac
    done
done
assert_contains "dry run: the total of the files" "$out" "The directories above take about"
run --dry-run
assert_contains "dry run without a terminal: images only listed" "$out" "Images are removed only at a terminal"
tty y --dry-run
assert_eq "dry run at a terminal: no such line" "$(printf '%s\n' "$out" | grep -c 'Images are removed only')" 0

reset; DOCKER_STUB_NO_DAEMON=1 run --yes
assert_eq "no daemon: the files go as before, nothing in docker" "$(left)" "files=gone rmi=0"
assert_eq "no daemon: one line about docker" "$(printf '%s\n' "$out" | grep -ci docker)" 1
assert_contains "no daemon: it says so" "$out" "docker does not answer"
assert_eq "no daemon: exit 1" "$rc" 1
reset; DOCKER_STUB_NO_DAEMON=1 run --dry-run
assert_eq "no daemon, dry run: nothing changed" "$(left)" "files=kept rmi=0"
assert_eq "no daemon, dry run: one line about docker" "$(printf '%s\n' "$out" | grep -ci docker)" 1
assert_eq "no daemon, dry run: exit 1" "$rc" 1
reset; DOCKER_STUB_NO_DAEMON=1 run
assert_eq "no daemon, </dev/null: nothing removed, exit 1" "$(left) rc=$rc" "files=kept rmi=0 rc=1"
reset; DOCKER_STUB_FAIL="rmi:$IMG" run --yes
assert_eq "a failed rmi: exit 1, the files are gone" "$rc $([ -e "$trash" ] && echo kept || echo gone)" "1 gone"
# --- an old target that cannot be deleted, the old-scheme images' sizes, "Nothing to reclaim." ----------------
if [ "$(id -u)" != 0 ]; then
    reset
    mkdir -p "$AI_SANDBOX_ROOT/shared/npm/locked" "$AI_SANDBOX_ROOT/shared/zz"
    echo x > "$AI_SANDBOX_ROOT/shared/npm/locked/f"; echo x > "$AI_SANDBOX_ROOT/shared/zz/f"
    chmod 000 "$AI_SANDBOX_ROOT/shared/npm/locked"
    run --yes
    assert_eq "an undeletable stale store: exit 1" "$rc" 1
    assert_contains "and it is named with the command that finishes it" "$out" "sudo rm -rf $AI_SANDBOX_ROOT/shared/npm"
    assert_no_file "the rest of the old list is still removed" "$AI_SANDBOX_ROOT/shared/zz/f"
    assert_eq "and the trash and the images" "$(left)" "files=gone rmi=1"
    chmod 700 "$AI_SANDBOX_ROOT/shared/npm/locked"
    rm -rf "${AI_SANDBOX_ROOT:?}/shared/npm" "${AI_SANDBOX_ROOT:?}/shared/zz"
    # a duplicate that cannot be deleted, the other loop
    reset
    mkdir -p "$AI_SANDBOX_ROOT/p-agent/.antigravity/extensions/e/locked" "$AI_SANDBOX_ROOT/shared/antigravity-extensions/e"
    echo x > "$AI_SANDBOX_ROOT/p-agent/.antigravity/extensions/e/locked/f"
    chmod 000 "$AI_SANDBOX_ROOT/p-agent/.antigravity/extensions/e/locked"
    run --yes
    assert_eq "an undeletable duplicate: exit 1, the rest removed" "$rc $(left)" "1 files=gone rmi=1"
    assert_contains "and it is named" "$out" "sudo rm -rf $AI_SANDBOX_ROOT/p-agent/.antigravity/extensions"
    chmod 700 "$AI_SANDBOX_ROOT/p-agent/.antigravity/extensions/e/locked"
    rm -rf "${AI_SANDBOX_ROOT:?}/p-agent/.antigravity" "${AI_SANDBOX_ROOT:?}/shared/antigravity-extensions"
fi

reset
export DOCKER_STUB_LEGACY=$'ai-sandbox-old:latest\t2.5GB'
run --dry-run
assert_contains "old-scheme images: the dry run shows their size" "$out" "2.5GB  ai-sandbox-old:latest"
run --yes
assert_eq "old-scheme images: removed by their name" "$(grep -cx 'rmi ai-sandbox-old:latest' "$DOCKER_STUB_LOG")" 1
unset DOCKER_STUB_LEGACY

reset; rm -rf "${trash:?}"
run --dry-run
assert_eq "only images: nothing old is not 'Nothing to reclaim.'" "$(printf '%s\n' "$out" | grep -c 'Nothing to reclaim')" 0
assert_contains "and it is said which part is empty" "$out" "No old files or revisions"
assert_contains "only images: the dry run ends with the line that nothing is changed" "$(printf '%s\n' "$out" | tail -n 1)" "nothing is changed"
: > "$DOCKER_STUB_STATE/images"
run --dry-run
assert_contains "nothing at all: said" "$out" "Nothing to reclaim."
assert_contains "nothing at all: the dry run still ends so" "$(printf '%s\n' "$out" | tail -n 1)" "nothing is changed"
reset
run --dry-run
assert_contains "files: the dry run ends with the line" "$(printf '%s\n' "$out" | tail -n 1)" "nothing is changed"
DOCKER_STUB_NO_DAEMON=1 run --dry-run
assert_contains "no daemon: the dry run ends with the line" "$(printf '%s\n' "$out" | tail -n 1)" "nothing is changed"
unset DOCKER_STUB_STATE
rm -rf "${tmp3:?}"
finish
