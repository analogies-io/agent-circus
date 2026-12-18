#!/usr/bin/env bash
# The install's finish (C-BOOT "Finish", O-FINISH, O-OLD, O-PIN): after the switch, on "already installed" and
# after a failed fetch; it installs nothing; the budget question; exit 4; the legacy path for a revision with
# no doctor; the bashrc block written by a rename.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

T=$(mktemp -d)
mkdir -p "$T/tree/bin"; cp -a "$REPO_ROOT/bin/ai" "$T/tree/bin/ai"
INSTALL="$T/tree/bin/ai/ai-sandbox-install"
PTY="$REPO_ROOT/tests/ai-sandbox/pty-run.py"
# git and ssh wrappers that log every call: "fetches nothing" is a fact of the log
mkdir -p "$T/wrap"; export NET_LOG="$T/net.log"; : > "$NET_LOG"
for c in git ssh; do
    printf '#!/bin/sh\nprintf "%s %%s\\n" "$*" >> "$NET_LOG"\nexec %s "$@"\n' "$c" "$(command -v $c)" > "$T/wrap/$c"; chmod +x "$T/wrap/$c"
done

new_home() {
    fake_home >/dev/null; . "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"   # its paths follow AI_SANDBOX_ROOT
    rm -rf "${AI_SANDBOX_ROOT:?}/installed" "${AI_SANDBOX_ROOT:?}/bin"
    export PATH="$T/wrap:$PATH"
    git config --global user.email t@example.com; git config --global user.name t
    git config --global init.defaultBranch main
    export DOCKER_STUB_IMAGES="ai-sandbox:base-u$(id -u) ai-sandbox:base-gui-u$(id -u) ai-sandbox:docker-u$(id -u) ai-sandbox:docker-gui-u$(id -u)"
    unset AI_SANDBOX_MEMINFO
}
inst() { printf '%s' "${ANS-y}" | bash "$INSTALL" "$@" >"$T/out" 2>"$T/err"; echo $?; }
INST() { printf '%s/installed' "$AI_SANDBOX_ROOT"; }
# a repository holding this tree's own roots (so the revision holds the doctor and the finish), and one origin
mkreal() {   # <dir>
    git init -q "$1"; mkdir -p "$1/bin" "$1/tests"
    cp -a "$REPO_ROOT/bin/ai" "$1/bin/ai"; cp -a "$REPO_ROOT/tools" "$1/tools"
    cp -a "$REPO_ROOT/tests/ai-sandbox" "$1/tests/ai-sandbox"; cp "$REPO_ROOT/verify-ai-sandbox-on-host.sh" "$1/"
    git -C "$1" add -A && git -C "$1" commit -q -m real && git -C "$1" rev-parse HEAD
}
fresh_install() {   # a host with the real revision installed and the origin set
    new_home; INSTD=$(INST)
    W="$T/real"; rm -rf "${W:?}" "${T:?}/origin.git"; r1=$(mkreal "$W"); git clone -q --bare "$W" "$T/origin.git"
    git init -q --bare "$INSTD/src.git"; git --git-dir="$INSTD/src.git" remote add origin "$T/origin.git"
    ANS=y inst main >/dev/null
}
bashrc_has() { grep -qF -- "$AI_SANDBOX_BASHRC_BEGIN" "$HOME/.bashrc"; }

# --- after the switch: the finish runs, in order, and exit 0 on a whole host --------------------------------
new_home; INSTD=$(INST)
W="$T/real"; r1=$(mkreal "$W"); git clone -q --bare "$W" "$T/origin.git"
git init -q --bare "$INSTD/src.git"; git --git-dir="$INSTD/src.git" remote add origin "$T/origin.git"
rc=$(inst main); out=$(cat "$T/out")
assert_eq "a first install of a revision with the doctor: exit 0" "$rc" 0
assert_contains "it ran the finish's checks" "$out" "Checks 1 to 5 of ai-sandbox-doctor:"
assert_contains "M-4: a clean finish ends with its verdict" "$out" "No findings: the install is complete."
assert_eq "the bin link is set" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
assert_eq "the bashrc block is written" "$(bashrc_has && echo yes)" yes
assert_contains "the settings entries are written" "$(cat "$HOME/.claude/settings.json")" "context-statusline"
assert_eq "the revision is not described as having no finish" "$(grep -c 'no finish and no doctor' "$T/out")" 0
assert_eq "check lines 1 to 5, no sixth" "$(grep -c -E '^[1-6]\. ' "$T/out")" 5

# --- O-PIN: --finish fetches, exports and switches nothing -------------------------------------------------
before_cur=$(readlink "$INSTD/current"); before_revs=$(ls -A "$INSTD/rev" | tr '\n' ' ')
before_refs=$(git --git-dir="$INSTD/src.git" for-each-ref | sha256sum)
assert_ne "the install itself fetched (a known case on the same log)" "$(grep -c 'fetch' "$NET_LOG")" 0
: > "$NET_LOG"
bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish >"$T/out" 2>"$T/err"; rc=$?
assert_eq "--finish run directly: exit 0 on a whole host" "$rc" 0
assert_eq "current is unchanged" "$(readlink "$INSTD/current")" "$before_cur"
assert_eq "no revision was exported or removed" "$(ls -A "$INSTD/rev" | tr '\n' ' ')" "$before_revs"
assert_eq "src.git's refs are unchanged" "$(git --git-dir="$INSTD/src.git" for-each-ref | sha256sum)" "$before_refs"
assert_eq "no fetch, clone, ls-remote, push, pull or ssh call" "$(grep -c -E 'fetch|clone|ls-remote|push|pull|^ssh' "$NET_LOG")" 0
assert_eq "--finish with a revision: usage, exit 2" "$(bash "$INSTALL" --finish main >/dev/null 2>&1; echo $?)" 2
# it takes no lock of its own: it runs while another run holds it
( exec 9>"$INSTD/.lock"; flock -n 9 && bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish >"$T/out" 2>&1; echo $? > "$T/held.rc" )
assert_eq "--finish under a held lock runs (the caller's lock is its)" "$(cat "$T/held.rc")" 0
# the doctor and the finish are in one revision
assert_file "the revision holds the doctor" "$INSTD/current/bin/ai/ai-sandbox-doctor"
assert_file "and the finish code" "$INSTD/current/bin/ai/ai-sandbox-finish.sh"
assert_eq "and the finish code is a MANIFEST source line" "$(grep -c -x 'source bin/ai/ai-sandbox-finish.sh' "$REPO_ROOT/bin/ai/MANIFEST")" 1
assert_contains "the header names --finish as internal" "$(bash "$INSTALL" --help)" "ai-sandbox-install --finish"

# --- already installed: the entries are repaired, the checks run, exit 0 ----------------------------------------
rm -f "${AI_SANDBOX_ROOT:?}/bin"; : > "$HOME/.bashrc"; rm -f "${HOME:?}/.claude/settings.json"
rc=$(ANS= inst main); out=$(cat "$T/out")
assert_eq "already installed: exit 0" "$rc" 0
assert_contains "it says so" "$out" "already installed"
assert_eq "and asks nothing" "$(grep -c 'Install it?' "$T/out")" 0
assert_eq "the link is back" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
assert_eq "the block is back" "$(bashrc_has && echo yes)" yes
assert_file "the settings are back" "$HOME/.claude/settings.json"

# --- a failed fetch: the entries are repaired offline and the fetch's status stays ---------------------------------
git --git-dir="$INSTD/src.git" remote set-url origin "$T/nowhere.git"
rm -f "${AI_SANDBOX_ROOT:?}/bin"
rc=$(inst main); out=$(cat "$T/out")$(cat "$T/err")
assert_eq "an unreachable origin: the fetch's status 1" "$rc" 1
assert_contains "the repair is announced" "$out" "Repairing the host entries"
assert_eq "the link is repaired" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
assert_eq "current is unchanged" "$(readlink "$INSTD/current")" "$before_cur"
git --git-dir="$INSTD/src.git" remote set-url origin "$T/origin.git"
# with no revision installed there is nothing to repair
new_home; INSTD=$(INST); git init -q --bare "$INSTD/src.git"; git --git-dir="$INSTD/src.git" remote add origin "$T/nowhere.git"
rc=$(inst main)
assert_eq "no revision installed, fetch fails: exit 1" "$rc" 1
assert_eq "no repair is announced" "$(cat "$T/out" "$T/err" | grep -c 'Repairing')" 0
assert_no_file "no bin link" "$AI_SANDBOX_ROOT/bin"
# a fetch cut short by the timeout (124) is repaired too, and keeps its status
fresh_install
slow="$T/slow"; mkdir -p "$slow"
printf '#!/bin/sh\ncase " $* " in *" fetch "*) exec sleep 10 ;; esac\nexec %s "$@"\n' "$(command -v git)" > "$slow/git"; chmod +x "$slow/git"
rm -f "${AI_SANDBOX_ROOT:?}/bin"
rc=$(PATH="$slow:$PATH" AI_SANDBOX_GIT_TIMEOUT=1 inst main)
assert_eq "a fetch that times out: status 124 kept" "$rc" 124
assert_contains "the repair ran" "$(cat "$T/out")" "Repairing the host entries"
assert_eq "the link is repaired" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
# a refused fetch (no hosting remote to take): the installed revision's finish still runs, status 1
git --git-dir="$INSTD/src.git" remote remove origin; rm -f "${AI_SANDBOX_ROOT:?}/bin"
rc=$(inst main)
assert_eq "no hosting remote with a whole revision installed: status 1 kept" "$rc" 1
assert_contains "the message is today's" "$(cat "$T/err")" "no hosting remote is set"
assert_contains "the repair ran" "$(cat "$T/out")" "Repairing the host entries"
assert_eq "the link is repaired" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
# an installed revision whose --finish ends otherwise than 0 or 4 (it holds the doctor but no finish, or the
# child is killed): the running installer writes the entries itself and reports the child's status, exit 4
for st in 2 137; do
    new_home; INSTD=$(INST)
    X="$T/mid$st"; rm -rf "${X:?}"; git init -q "$X"; mkdir -p "$X/bin/ai" "$X/tools/pkg" "$X/tests/ai-sandbox"
    printf '#!/bin/sh\nexit %s\n' "$st" > "$X/bin/ai/ai-sandbox-install"; chmod 755 "$X/bin/ai/ai-sandbox-install"
    printf '#!/bin/sh\n' > "$X/bin/ai/ai-sandbox-doctor"; chmod 755 "$X/bin/ai/ai-sandbox-doctor"
    printf 'pkg\n' > "$X/tools/pkg/m.py"; printf '#!/bin/sh\n' > "$X/tests/ai-sandbox/run-tests.sh"; printf '#!/bin/sh\n' > "$X/verify-ai-sandbox-on-host.sh"
    git -C "$X" add -A && git -C "$X" commit -q -m mid
    git init -q --bare "$INSTD/src.git"; git --git-dir="$INSTD/src.git" remote add origin "$X"
    rc=$(inst main)
    assert_eq "a finish that ends with status $st: exit 4" "$rc" 4
    assert_contains "the child's status is reported" "$(cat "$T/out") $(cat "$T/err")" "status $st"
    assert_eq "the link was written by the installer" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
    assert_eq "and the block" "$(bashrc_has && echo yes)" yes
    assert_file "and the settings" "$HOME/.claude/settings.json"
done
# a writable ~/.bashrc linked into a directory the user cannot write cannot be replaced by a rename: refused before the screen
new_home; INSTD=$(INST); mkdir -p "$T/ro"; printf 'x\n' > "$T/ro/real"; chmod 555 "$T/ro"; ln -s "$T/ro/real" "$HOME/.bashrc"
git init -q --bare "$INSTD/src.git"; git --git-dir="$INSTD/src.git" remote add origin "$T/origin.git"
rc=$(inst main)
chmod 755 "$T/ro"
assert_eq "~/.bashrc in a directory that cannot be written: exit 1, nothing installed" "$rc/$(ls "$INSTD/rev" 2>/dev/null | wc -l | tr -d ' ')" "1/0"
assert_contains "it says why" "$(cat "$T/err")" "cannot read and write"

# --- exit 4: a finding of checks 1 to 5 is left; the budget question -------------------------------------------
fresh_install
printf 'MemTotal:       16777216 kB\n' > "$T/meminfo"; export AI_SANDBOX_MEMINFO="$T/meminfo"
rm -f "${AI_SANDBOX_ROOT:?}/config"
rc=$(ANS= inst main); out=$(cat "$T/out")
assert_eq "no budget, no terminal: exit 4" "$rc" 4
assert_contains "without a terminal it names ai-sandbox-install at a terminal" "$out" "run ai-sandbox-install at a terminal"
assert_eq "and prints no hand-written line (R-HAND)" "$(grep -c "echo 'AI_SANDBOX_MEMORY_BUDGET_GB" "$T/out")" 0
assert_contains "the finding is the doctor's check 3" "$out" "memory budget is not set"
assert_contains "it counts" "$out" "finding(s) the install could not repair"
assert_no_file "nothing was written to the config" "$AI_SANDBOX_CONFIG"
for pair in "2097152 2 warn" "5242880 2 nowarn" "10485760 5 nowarn" "4194304 2 nowarn" "3145728 2 warn"; do
    set -- $pair; printf 'MemTotal: %s kB\n' "$1" > "$T/meminfo"; rm -f "${AI_SANDBOX_CONFIG:?}"
    python3 "$PTY" --prompt "Memory budget in GB" --answer "" -- bash "$INSTALL" main >"$T/out" 2>&1
    assert_contains "MemTotal $1 kB suggests $2 (the prompt and what Enter wrote)" "$(cat "$T/out") $(cat "$AI_SANDBOX_CONFIG")" "[$2]: "
    assert_eq "MemTotal $1 kB: Enter wrote the suggestion" "$(cat "$AI_SANDBOX_CONFIG")" "AI_SANDBOX_MEMORY_BUDGET_GB=$2"
    assert_eq "MemTotal $1 kB: the small-host warning is $3" "$(grep -c 'less than 4 GiB' "$T/out")" "$([ "$3" = warn ] && echo 1 || echo 0)"
done
printf 'AI_SANDBOX_MEMORY_BUDGET_GB=lots\n' > "$AI_SANDBOX_CONFIG"
rc=$(ANS= inst main)
assert_eq "an invalid line, no terminal: exit 4" "$rc" 4
assert_contains "the invalid value is shown" "$(cat "$T/out")" "is 'lots', not a whole number of GB"
assert_eq "and the file is as it was" "$(cat "$AI_SANDBOX_CONFIG")" "AI_SANDBOX_MEMORY_BUDGET_GB=lots"
# at a terminal: Enter takes the suggestion, a number is taken, an invalid answer asks again
printf 'MemTotal: 16777216 kB\n' > "$T/meminfo"
rm -f "${AI_SANDBOX_CONFIG:?}"
python3 "$PTY" --prompt "Memory budget in GB" --answer "" -- bash "$INSTALL" main >"$T/out" 2>&1; rc=$?
assert_eq "terminal, Enter: exit 0" "$rc" 0
assert_eq "Enter took the suggestion" "$(cat "$AI_SANDBOX_CONFIG")" "AI_SANDBOX_MEMORY_BUDGET_GB=8"
printf 'AI_SANDBOX_MEMORY_BUDGET_GB=lots\nOTHER=1\n' > "$AI_SANDBOX_CONFIG"
python3 "$PTY" --prompt "Memory budget in GB" --answer $'abc\n6' -- bash "$INSTALL" main >"$T/out" 2>&1; rc=$?
assert_eq "terminal, a wrong answer then 6: exit 0" "$rc" 0
assert_contains "the wrong answer was refused" "$(cat "$T/out")" "'abc' is not a whole number of GB"
assert_eq "the invalid line is replaced, the user's other line kept" "$(cat "$AI_SANDBOX_CONFIG")" "OTHER=1
AI_SANDBOX_MEMORY_BUDGET_GB=6"
assert_eq "a set budget is not asked again" "$(ANS= inst main >/dev/null; grep -c 'Memory budget in GB' "$T/out")" 0
# a finding of check 4 also gives 4: an unwritable ~/.claude
rm -f "${HOME:?}/.claude/settings.json"; chmod 555 "$HOME/.claude"
rc=$(ANS= inst main); chmod 755 "$HOME/.claude"
assert_eq "an unwritable ~/.claude: exit 4" "$rc" 4
assert_contains "named with its command" "$(cat "$T/out")" 'sudo chown -R "$USER":'
# the finish's report is the doctor's, cleaned once: a control character in a project path never reaches the terminal
fresh_install
proj="$T/work/p"; mkdir -p "$proj"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$proj" >"$T/c.out" 2>&1 || cat "$T/c.out"
ai_sandbox_env_set "$(ai_sandbox_dir_for "$proj")" SANDBOX_PROJECT_DIR "$T/work/gone"$'\001'"evil"
ANS= inst main >/dev/null
assert_eq "no control character in the install's output" "$(LC_ALL=C tr -d '\n\t' < "$T/out" | LC_ALL=C grep -c '[[:cntrl:]]')" 0

# --- the knowledge render, when configured -------------------------------------------------------------
fresh_install
mkdir -p "$AI_KNOWLEDGE_ROOT/main/rules" "$AI_KNOWLEDGE_ROOT/main/roles" "$AI_KNOWLEDGE_ROOT/main/skills/s"
printf '# Rules\n\n- be brief\n' > "$AI_KNOWLEDGE_ROOT/main/rules/global.md"
printf -- '---\nname: s\ndescription: d\n---\nskill\n' > "$AI_KNOWLEDGE_ROOT/main/skills/s/SKILL.md"
printf 'REMOTE=x\nINTEGRATOR=\n' > "$AI_KNOWLEDGE_CONFIG"
assert_no_file "no render yet" "$AI_KNOWLEDGE_RENDER"
ANS= inst main >/dev/null
assert_file "the finish rendered the knowledge" "$AI_KNOWLEDGE_RENDER/skills/s/SKILL.md"
assert_eq "the render failure message is absent" "$(grep -c 'knowledge render failed' "$T/err")" 0
rm -rf "${AI_KNOWLEDGE_ROOT:?}/main/rules"; ln -s "$T" "$AI_KNOWLEDGE_ROOT/main/rules"
ANS= inst main >/dev/null
assert_contains "a render that fails is named, with its command" "$(cat "$T/err")" "the knowledge render failed; run: ai-knowledge render"

# --- O-OLD: an installed revision with no doctor: the legacy steps from the running installer ---------------------
new_home; INSTD=$(INST)
OW="$T/old"; git init -q "$OW"; mkdir -p "$OW/bin/ai" "$OW/tools/pkg" "$OW/tests/ai-sandbox"
printf '#!/bin/sh\n' > "$OW/bin/ai/ai-sandbox-install"; chmod 755 "$OW/bin/ai/ai-sandbox-install"; printf 'pkg\n' > "$OW/tools/pkg/m.py"
printf '#!/bin/sh\n' > "$OW/tests/ai-sandbox/run-tests.sh"; printf '#!/bin/sh\n' > "$OW/verify-ai-sandbox-on-host.sh"
git -C "$OW" add -A && git -C "$OW" commit -q -m old; git clone -q --bare "$OW" "$T/oldorigin.git"
git init -q --bare "$INSTD/src.git"; git --git-dir="$INSTD/src.git" remote add origin "$T/oldorigin.git"
rc=$(inst main); out=$(cat "$T/out")
assert_eq "a revision with no doctor: exit 0" "$rc" 0
assert_contains "the running installer says the revision has no finish" "$out" "The installed revision has no finish and no doctor"
assert_eq "it set the link" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
assert_eq "wrote the block" "$(bashrc_has && echo yes)" yes
assert_file "wrote the settings" "$HOME/.claude/settings.json"
assert_contains "it ran its own checks of the three" "$out" "1. Install: "
assert_eq "and not the doctor's other checks" "$(grep -c -E '^[2356]\. ' "$T/out")" 0
printf '{ not json' > "$HOME/.claude/settings.json"; rm -f "${AI_SANDBOX_ROOT:?}/bin"
rc=$(ANS= inst main)
assert_eq "legacy, settings the installer cannot fix: exit 4" "$rc" 4
assert_contains "the finding names the file and the by-hand fix" "$(cat "$T/out")" "by hand, then ai-sandbox-install"
assert_eq "the link was still repaired" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"

# --- the bashrc block is written by a rename: mode kept, a link kept, no temporary file left -----------------
new_home; mkdir -p "$T/rc"; rm -f "${HOME:?}/.bashrc"
printf 'export KEEP=1\n' > "$T/rc/real"; chmod 600 "$T/rc/real"; ln -s "$T/rc/real" "$HOME/.bashrc"
ino=$(stat -c %i "$T/rc/real")
ai_sandbox_write_bashrc_block "$HOME/.bashrc"
assert_eq "a linked ~/.bashrc stays a link" "$([ -L "$HOME/.bashrc" ] && echo link)" link
assert_eq "the target keeps its mode" "$(stat -c %a "$T/rc/real")" 600
assert_eq "the target was replaced by a rename (a new inode)" "$([ "$(stat -c %i "$T/rc/real")" != "$ino" ] && echo yes)" yes
assert_contains "the user's lines are kept" "$(cat "$T/rc/real")" "export KEEP=1"
assert_eq "the block is in it" "$(grep -c -F -- "$AI_SANDBOX_BASHRC_BEGIN" "$T/rc/real")" 1
assert_eq "no temporary file is left beside it" "$(ls -A "$T/rc" | grep -c -v '^real$')" 0
before=$(stat -c %i "$T/rc/real"); ai_sandbox_write_bashrc_block "$HOME/.bashrc"
assert_eq "a second run rewrites nothing" "$(stat -c %i "$T/rc/real")" "$before"

# --- O-OFFER: the offer of the bulk re-creation (C-RECREATE "Offered") ------------------------------------------------------------
fresh_install
CRE="$INSTD/current/bin/ai/create-ai-sandbox.sh"
op="$T/offer-proj"; mkdir -p "$op"
bash "$CRE" --display=none --no-start "$op" >/dev/null 2>&1 || echo "offer: create failed"
od=$(ai_sandbox_dir_for "$op"); on=$(basename "$od")
assert_contains "setup: the sandbox is outdated (no image was built, so no generation)" "$(ai_sandbox_outdated_reason "$od")" "outdated"
: > "$DOCKER_STUB_LOG"; : > "$DOCKER_STUB_LOG.stopped"; echo "$on" >> "$DOCKER_STUB_LOG.stopped"
bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish >"$T/out" 2>"$T/err" </dev/null; rc=$?
out=$(cat "$T/out")
assert_eq "an outdated sandbox is no finding: exit 0" "$rc" 0
assert_contains "the stopped outdated sandbox is listed" "$out" "$on: outdated"
assert_contains "the offer says that files kept only in a container are lost" "$out" "files kept only inside a container are lost"
assert_contains "without a terminal it names the command" "$out" "run: create-ai-sandbox.sh --outdated"
assert_eq "and re-creates nothing" "$(grep -c 'FROM\|build ' "$DOCKER_STUB_LOG")" 0
# at a terminal: a no (and Enter) re-creates nothing; a yes does, and says so
python3 "$PTY" --prompt "[y/N] " --answer n -- bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish >"$T/out" 2>&1; rc=$?
assert_eq "a no: exit 0" "$rc" 0
assert_contains "a no names the command" "$(cat "$T/out")" "run: create-ai-sandbox.sh --outdated"
assert_eq "a no re-creates nothing" "$(grep -c 're-created, left stopped' "$T/out")" 0
python3 "$PTY" --prompt "[y/N] " --answer "" -- bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish >"$T/out" 2>&1; rc=$?
assert_eq "Enter alone is a no: exit 0, nothing re-created" "$rc/$(grep -c 're-created, left stopped' "$T/out")" "0/0"
python3 "$PTY" --prompt "[y/N] " --answer y -- bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish >"$T/out" 2>&1; rc=$?
assert_eq "a yes: exit 0" "$rc" 0
assert_contains "a yes runs the bulk re-creation" "$(cat "$T/out")" "$on: re-created, left stopped"
assert_eq "and starts nothing" "$(grep -c ' up -d' "$DOCKER_STUB_LOG")" 0
# a failing re-creation does not change the exit
ai_sandbox_env_unset "$od" SANDBOX_GENERATION; rm -f "$AI_SANDBOX_ROOT"/image/*.stamp   # the image is to be built again
python3 "$PTY" --prompt "[y/N] " --answer y -- env DOCKER_STUB_BUILD_FAIL=1 bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish >"$T/out" 2>&1; rc=$?
assert_eq "a failed re-creation: the install's exit is still 0" "$rc" 0
assert_contains "and the failure is reported with the command" "$(cat "$T/out")" "reported a failure"
# a running sandbox is named with its command and is not offered
rm -f "$DOCKER_STUB_LOG.stopped"; ai_sandbox_env_unset "$od" SANDBOX_GENERATION
out=$(DOCKER_STUB_RUNNING=true bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish 2>&1 </dev/null); rc=$?
assert_eq "a running outdated sandbox: exit 0" "$rc" 0
assert_contains "it is named with its create command" "$out" "$on: create-ai-sandbox.sh $op"
assert_eq "and no re-creation is offered for it" "$(printf '%s' "$out" | grep -c 'files kept only inside a container')" 0
# a current host has nothing to offer
rm -rf "${od:?}"
out=$(bash "$INSTD/current/bin/ai/ai-sandbox-install" --finish 2>&1 </dev/null)
assert_eq "no sandbox, no offer" "$(printf '%s' "$out" | grep -c 'create-ai-sandbox.sh --outdated')" 0

chmod -R u+w "${T:?}" 2>/dev/null; rm -rf "${T:?}"
finish
