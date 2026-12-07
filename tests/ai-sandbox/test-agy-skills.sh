#!/usr/bin/env bash
# agy's delivery of the knowledge skills (skills-layer spec, Delivery): the sandbox's read-only mount at
# ~/.gemini/config/skills with its target prepared and its create-time warning, and the host's real copies
# with the record of placed names.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
today=$(date +%F)
kn() { DOCKER_STUB_IMAGES="$kimages" bash "$REPO_ROOT/bin/ai/ai-knowledge" "$@"; }
mkproj() { mkdir -p "$1"; git -C "$1" init -q; d=$(ai_sandbox_dir_for "$1"); mkdir -p "$d"
    printf 'services: {}\n' > "$d/docker-compose.yml"; printf 'SANDBOX_KNOWLEDGE=2\nSANDBOX_PROJECT_DIR=%s\n' "$1" > "$d/.env"; }
# upstream <name> <text>: main's skill <name> holds <text>; an empty <text> removes the skill
upstream() {
    git -C "$tmp/seedclone" pull -q origin main 2>/dev/null
    if [ -n "$2" ]; then
        mkdir -p "$tmp/seedclone/skills/$1"
        printf -- '---\nname: %s\ndescription: d\n---\n%s\n' "$1" "$2" > "$tmp/seedclone/skills/$1/SKILL.md"
    else
        rm -rf "${tmp:?}/seedclone/skills/$1"
        # the stub rsync of this suite ignores --delete, so the render's own copy goes by hand
        rm -rf "${AI_KNOWLEDGE_RENDER:?}/skills/$1"
    fi
    git -C "$tmp/seedclone" add -A; git -C "$tmp/seedclone" commit -qm "skill $1"; git -C "$tmp/seedclone" push -q origin main
    kn sync "$proj" >"$tmp/sync.out" 2>"$tmp/sync.err" </dev/null
}
# the seeded main also holds propose-rule: the cases below name the skills they add and ignore that one
recnames() { grep -v '^propose-rule$' "$rec" 2>&1 | LC_ALL=C sort | tr '\n' ' '; }
rerender() { kn render >"$tmp/render.out" 2>"$tmp/render.err" </dev/null; }

fake_home >/dev/null; tmp=$FAKE_HOME_DIR
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
git config --global user.email t@example.com; git config --global user.name t; git config --global init.defaultBranch main
export AI_KNOWLEDGE_GIT_TIMEOUT=20
kimages="$(ai_sandbox_image_name base) $(ai_sandbox_image_name docker) $(ai_sandbox_image_name base gui) $(ai_sandbox_image_name docker gui)"
remote="$tmp/remote.git"; git init -q --bare "$remote"
mkdir -p "$HOME/.gemini" "$HOME/.claude"; printf '# Rules\n' > "$HOME/.gemini/GEMINI.md"
integ="$tmp/work/dev-tools"; mkproj "$integ"
kn init "file://$remote" --integrator "$integ" >/dev/null 2>&1 </dev/null
git clone -q "$remote" "$tmp/seedclone"
proj="$tmp/work/p"; mkproj "$proj"; sb=$(ai_sandbox_dir_for "$proj")
agyd="$HOME/.gemini/config/skills"; rec="$AI_KNOWLEDGE_ROOT/agy-config-skills.placed"

# ---------------------------------------------------------------- O11: the host's copies and the record
mkdir -p "$HOME/.gemini/config/plugins" "$agyd/mine"
echo mine > "$agyd/mine/SKILL.md"
upstream alpha "alpha one"
assert_contains "O11 first render with no record: the skill is copied" "$(cat "$agyd/alpha/SKILL.md" 2>&1)" "alpha one"
assert_eq "O11 first render with no record: the record lists it" "$(recnames)" "alpha "
assert_eq "O11 the user's other directory is untouched" "$(cat "$agyd/mine/SKILL.md")" mine
assert_link "O11 the ~/.gemini/skills links are as before" "$HOME/.gemini/skills/alpha" "../../.agents/skills/alpha"
assert_eq "O11 the copy is a real directory, not a link" "$([ -d "$agyd/alpha" ] && [ ! -L "$agyd/alpha" ] && echo real)" real

# the user's own directory of a knowledge skill's name
mkdir -p "$agyd/beta"; echo usermade > "$agyd/beta/SKILL.md"
upstream beta "beta main"
assert_eq "O11 an unrecorded directory of a knowledge skill's name is unchanged" "$(cat "$agyd/beta/SKILL.md")" usermade
assert_eq "O11 ... and not recorded" "$(recnames)" "alpha "
assert_contains "O11 ... and a warning names it" "$(cat "$tmp/sync.err")" "$agyd/beta"

# a changed skill
upstream alpha "alpha two"
assert_contains "O11 a changed skill: its recorded copy is updated" "$(cat "$agyd/alpha/SKILL.md")" "alpha two"

# a recorded directory deleted by hand
rm -rf "$agyd/alpha"
rerender
assert_contains "O11 a recorded directory deleted by hand is copied again" "$(cat "$agyd/alpha/SKILL.md" 2>&1)" "alpha two"
assert_eq "O11 ... and stays recorded" "$(recnames)" "alpha "

# a recorded name main no longer has
upstream gamma "gamma one"
assert_eq "O11 a second skill is recorded" "$(recnames)" "alpha gamma "
upstream gamma ""; rerender
assert_no_file "O11 a recorded name main lost: its directory is removed" "$agyd/gamma"
assert_eq "O11 ... and dropped from the record" "$(recnames)" "alpha "
assert_eq "O11 ... the other directories stay" "$(cat "$agyd/mine/SKILL.md")/$(cat "$agyd/beta/SKILL.md")" "mine/usermade"

# a record that does not name what is on disk: names outside the pattern are never acted on
mkdir -p "$HOME/.gemini/config/canary" "$agyd/stale"; echo c > "$HOME/.gemini/config/canary/file"; echo s > "$agyd/stale/SKILL.md"
printf 'alpha\npropose-rule\n..\n../canary\na/b\n-lead\nstale\n' > "$rec"
rerender
assert_eq "O11 a record line with .. or /: the canary beside the skills directory is untouched" "$(cat "$HOME/.gemini/config/canary/file" 2>&1)" c
assert_file "O11 ... the plugins directory beside it is untouched" "$HOME/.gemini/config/plugins"
assert_no_file "O11 a valid recorded name main lacks is still removed" "$agyd/stale"
assert_eq "O11 the rewritten record holds valid names only" "$(recnames)" "alpha "

# no record while copies of earlier renders exist
mkdir -p "$agyd/stale2"; echo s > "$agyd/stale2/SKILL.md"
rm -f "$rec"
rerender
assert_eq "O11 no record: nothing is deleted" "$(ls "$agyd" | grep -v '^propose-rule$' | LC_ALL=C sort | tr '\n' ' ')" "alpha beta mine stale2 "
assert_contains "O11 no record: the copy of an earlier render is named in a warning" "$(cat "$tmp/render.err")" "$agyd/alpha"
assert_eq "O11 no record: the copy is not recorded" "$(recnames)" ""
rm -rf "$agyd/alpha"; rerender
assert_eq "O11 after the user removes it once, the render copies and records it" "$(recnames)" "alpha "
rm -rf "$agyd/stale2"

# the record names every directory the render owns: one it created this run counts even if its copy failed
mkdir -p "$tmp/stub"
printf '#!/bin/sh\nfor a in "$@"; do case $a in *config/skills/delta/) echo "stub rsync refuses $a" >&2; exit 23 ;; esac; done\nexec %s "$@"\n' "$(command -v rsync)" > "$tmp/stub/rsync"; chmod +x "$tmp/stub/rsync"
upstream delta "delta one"
rm -rf "$agyd/delta"; printf 'alpha\npropose-rule\n' > "$rec"
PATH="$tmp/stub:$PATH" kn render >"$tmp/render.out" 2>"$tmp/render.err" </dev/null
assert_eq "O11 a copy that fails: the record names the directory this run created, with the recorded ones" "$(recnames)" "alpha delta "
assert_contains "O11 ... and says so" "$(cat "$tmp/render.err")" "delta"
rerender
assert_contains "O11 the next render replaces that directory" "$(cat "$agyd/delta/SKILL.md" 2>&1)" "delta one"
assert_eq "O11 ... and both stay recorded" "$(recnames)" "alpha delta "

# M3: a recorded name whose path is now a link or a file is the user's now: left alone, and the warning says that
mkdir -p "$tmp/elsewhere2/target"; echo t > "$tmp/elsewhere2/target/f"
rm -rf "$agyd/delta"; ln -s "$tmp/elsewhere2/target" "$agyd/delta"
rerender
assert_contains "M3 a recorded name that is now a link: the warning says it is recorded and now a link" "$(grep "$agyd/delta" "$tmp/render.err")" "is recorded as placed by the render but is now a link"
assert_eq "M3 ... the link and its target are untouched" "$(readlink "$agyd/delta")/$(cat "$tmp/elsewhere2/target/f")" "$tmp/elsewhere2/target/t"
assert_eq "M3 ... and the name is dropped from the record" "$(recnames)" "alpha "
rm -f "$agyd/delta"; echo file > "$agyd/delta"; printf 'alpha\ndelta\n' > "$rec"
rerender
assert_contains "M3 a recorded name that is now a file: the warning says so" "$(grep "$agyd/delta" "$tmp/render.err")" "is recorded as placed by the render but is now a file"
assert_eq "M3 ... the file is untouched" "$(cat "$agyd/delta")" file
rm -f "$agyd/delta"

# ---------------------------------------------------------------- O09/O10: the sandbox side
# the mount, with its target prepared by the sync and the host's own directory never mounted
cproj="$tmp/work/c"; mkdir -p "$cproj"; git -C "$cproj" init -q
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$cproj" >"$tmp/create.out" 2>&1 || cat "$tmp/create.out"
cdir=$(ai_sandbox_dir_for "$cproj"); compose=$(cat "$cdir/docker-compose.yml")
assert_contains "O09 the compose file mounts the render's skills read-only at ~/.gemini/config/skills" "$compose" \
    "\"$AI_SANDBOX_ROOT/shared/knowledge/skills:$HOME/.gemini/config/skills:ro\""
assert_eq "O09 exactly one mount at that target" "$(printf '%s\n' "$compose" | grep -c "$HOME/.gemini/config/skills")" 1
assert_eq "O09 the target exists, created by the host" "$([ -d "$cdir/.gemini/config/skills" ] && [ "$(stat -c %U "$cdir/.gemini/config/skills")" = "$(id -un)" ] && echo yes)" yes
case "$compose" in
    *"\"$HOME/.gemini/config:"*|*"\"$HOME/.gemini/config/skills:"*) TESTS_RUN=$((TESTS_RUN + 1)); _fail "O09 the host's ~/.gemini/config is not mounted" "found a live mount of a host directory" ;;
    *) TESTS_RUN=$((TESTS_RUN + 1)); _pass "O09 the host's ~/.gemini/config is not mounted" ;;
esac
assert_eq "O09 every shared mount is read-only" "$(printf '%s\n' "$compose" | grep -c '/shared/')" "$(printf '%s\n' "$compose" | grep -c '/shared/.*:ro"')"
assert_eq "O09 no warning without own skills there" "$(grep -c 'hidden' "$tmp/create.out")" 0

# the sandbox's own directories are hidden by the mount: a warning names each, nothing is deleted
mkdir -p "$cdir/.gemini/config/skills/own-one" "$cdir/.gemini/config/skills/own-two"
echo 1 > "$cdir/.gemini/config/skills/own-one/SKILL.md"; echo 2 > "$cdir/.gemini/config/skills/own-two/SKILL.md"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$cproj" >"$tmp/create2.out" 2>&1 || cat "$tmp/create2.out"
w=$(cat "$tmp/create2.out")
assert_contains "O09 the warning names the first directory" "$w" "own-one"
assert_contains "O09 the warning names the second directory" "$w" "own-two"
assert_contains "O09 the warning says hidden" "$w" "hidden"
assert_contains "O09 the warning says not deleted" "$w" "not deleted"
assert_contains "O09 the warning names the directory path" "$w" "$cdir/.gemini/config/skills"
# M2: a linked skill directory (also a dangling link) is hidden by the mount too, and is named
mkdir -p "$tmp/elsewhere/real"; ln -s "$tmp/elsewhere/real" "$cdir/.gemini/config/skills/own-link"; ln -s "$tmp/elsewhere/gone" "$cdir/.gemini/config/skills/own-dangling"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$cproj" >"$tmp/create3.out" 2>&1 || cat "$tmp/create3.out"
assert_contains "M2 the warning names a linked skill directory" "$(cat "$tmp/create3.out")" "own-link"
assert_contains "M2 the warning names a dangling link" "$(cat "$tmp/create3.out")" "own-dangling"
assert_eq "M2 the links are left as they are" "$(readlink "$cdir/.gemini/config/skills/own-link")" "$tmp/elsewhere/real"
rm -f "$cdir/.gemini/config/skills/own-link" "$cdir/.gemini/config/skills/own-dangling"
assert_eq "O09 nothing is lost" "$(cat "$cdir/.gemini/config/skills/own-one/SKILL.md")$(cat "$cdir/.gemini/config/skills/own-two/SKILL.md")" 12

# a link planted at config or at skills is left as it is, and named
trap_dir="$tmp/trap"; mkdir -p "$trap_dir/dir"; printf 'trap\n' > "$trap_dir/file"
for c in config config/skills; do
    rm -rf "${cdir:?}/.gemini/config"; mkdir -p "$cdir/.gemini/config"
    if [ "$c" = config ]; then rm -rf "${cdir:?}/.gemini/config"; ln -s "$trap_dir/dir" "$cdir/.gemini/config"
    else ln -s "$trap_dir/dir" "$cdir/.gemini/config/skills"; fi
    t0=$(snap "$trap_dir")
    kn sync "$cproj" >"$tmp/o9.out" 2>"$tmp/o9.err" </dev/null; rc=$?
    assert_eq "O09 $c as a link: sync exits 0" "$rc" 0
    assert_eq "O09 $c as a link: the trap is unchanged" "$(snap "$trap_dir")" "$t0"
    assert_contains "O09 $c as a link: standard error names the path" "$(cat "$tmp/o9.err")" "$c"
done

# O10: a sandbox without knowledge gets no such mount and no warning
rm -rf "$tmp"; fake_home >/dev/null; tmp=$FAKE_HOME_DIR
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
nproj="$tmp/work/n"; mkdir -p "$nproj"; git -C "$nproj" init -q
mkdir -p "$HOME/.gemini"; printf 'brain\n' > "$HOME/.gemini/GEMINI.md"
ndir="$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$nproj")-agent"
mkdir -p "$ndir/.gemini/config/skills/own-one"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$nproj" >"$tmp/create.out" 2>&1 || cat "$tmp/create.out"
assert_eq "O10 no knowledge: no mount at ~/.gemini/config/skills" "$(grep -c "$HOME/.gemini/config/skills" "$ndir/docker-compose.yml")" 0
assert_eq "O10 no knowledge: no warning" "$(grep -c 'hidden' "$tmp/create.out")" 0
assert_eq "O10 no knowledge: the own directory is there" "$([ -d "$ndir/.gemini/config/skills/own-one" ] && echo yes)" yes

rm -rf "$tmp"
finish
