#!/usr/bin/env bash
# ai-sandbox-doctor (C-DOCTOR): one line per check in order and one verdict; exit 0/1/2; changes nothing,
# makes no network call, asks docker only read-only questions; each check is broken in turn.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

DOCTOR="$REPO_ROOT/bin/ai/ai-sandbox-doctor"
T=$(mktemp -d)
# git and ssh wrappers that log every call, so "no network call" is a fact of the log
mkdir -p "$T/wrap"; export NET_LOG="$T/net.log"; : > "$NET_LOG"
for c in git ssh; do
    printf '#!/bin/sh\nprintf "%s %%s\\n" "$*" >> "$NET_LOG"\nexec %s "$@"\n' "$c" "$(command -v $c)" > "$T/wrap/$c"; chmod +x "$T/wrap/$c"
done

HOMES=()      # removed at the end: their read-only tools/ would resist a plain 'rm -rf' of TMPDIR
healthy() {   # a HOME that passes every check
    fake_home >/dev/null; HOMES+=("$FAKE_HOME_DIR"); . "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"   # its paths follow AI_SANDBOX_ROOT
    export PATH="$T/wrap:$AI_SANDBOX_ROOT/bin:$PATH"
    touch "$HOME/.bashrc"; ai_sandbox_write_bashrc_block "$HOME/.bashrc"
    ai_sandbox_write_claude_settings "$HOME/.claude/settings.json" >/dev/null
    # As a real install (ai-sandbox-install makes a revision read-only): the hook programs of check 4 import
    # from tools/, and python would otherwise write __pycache__ there and fail the "HOME unchanged" asserts.
    chmod -R a-w "$AI_SANDBOX_ROOT/installed/rev/test/tools"
    export DOCKER_STUB_IMAGES="ai-sandbox:base-u$(id -u) ai-sandbox:base-gui-u$(id -u) ai-sandbox:docker-u$(id -u) ai-sandbox:docker-gui-u$(id -u)"
}
doctor() { bash "$DOCTOR" "$@" >"$T/out" 2>"$T/err"; echo $?; }
snapshot() { (cd "$HOME" && find . -printf '%p %m %s %T@\n' | LC_ALL=C sort; find . -type f -exec sha256sum {} + | LC_ALL=C sort) | sha256sum; }
expect_finding() {   # <label> <text in the report> [<fix text>]
    local rc; rc=$(doctor)
    assert_eq "$1: exit 1" "$rc" 1
    assert_contains "$1: the finding" "$(cat "$T/out")" "$2"
    [ -z "${3-}" ] || assert_contains "$1: names its fix" "$(cat "$T/out")" "$3"
    assert_contains "$1: the verdict counts it" "$(cat "$T/out")" "finding(s) to fix"
}

# --- the healthy host ---------------------------------------------------------------------------------
healthy
before=$(snapshot); : > "$DOCKER_STUB_LOG"
rc=$(doctor)
out=$(cat "$T/out")
assert_eq "healthy: exit 0" "$rc" 0
assert_eq "the first line says it checks the host" "$(head -1 "$T/out" | grep -c 'checking this host')" 1
assert_eq "one line per check in the contract's order" "$(grep -E '^[0-9]\. ' "$T/out" | sed -E 's/^([0-9])\. ([^:]*):.*/\1=\2/' | tr '\n' ',')" \
    "1=Install,2=Prerequisites,3=Memory budget,4=Host files,5=Shared knowledge,6=Sandboxes,"
assert_contains "one verdict line" "$out" "Verdict: nothing needs fixing."
assert_eq "no finding" "$(grep -c 'finding:' "$T/out")" 0
assert_eq "it changed nothing under HOME (names, modes, sizes, times, bytes)" "$(snapshot)" "$before"
assert_eq "no fetch, clone, ls-remote, push or ssh call" "$(grep -c -E 'fetch|clone|ls-remote|push|pull|^ssh' "$NET_LOG")" 0
assert_eq "docker is asked only read-only questions" \
    "$(awk '{print $1" "$2}' "$DOCKER_STUB_LOG" | sort -u | grep -v -E '^(info|ps|inspect -f|image inspect|compose version|buildx version)' | grep -c .)" 0
assert_contains "no sandbox is an info line with the create command" "$out" "create-ai-sandbox.sh <project dir>"
assert_eq "--help: exit 0" "$(doctor --help)" 0
assert_contains "--help prints the usage" "$(cat "$T/out")" "ai-sandbox-doctor"
assert_eq "an argument: exit 2" "$(doctor extra)" 2
assert_eq "two arguments: exit 2" "$(doctor a b)" 2

# --- check 1: install, each anchor in turn, the link, the block ------------------------------------------------
healthy; chmod -R u+w "${AI_SANDBOX_ROOT:?}/installed/rev/test/tools"; rm -rf "${AI_SANDBOX_ROOT:?}/installed/rev/test/tools"
expect_finding "no tools" "has no tools directory" "ai-sandbox-install"
healthy; rm -f "${AI_SANDBOX_ROOT:?}/installed/rev/test/bin/ai/ai-sandbox-install"
expect_finding "no installer" "no installer is on PATH" "git clone <url>"
assert_contains "no installer: the recovery command" "$(cat "$T/out")" "bin/ai/ai-sandbox-install"
healthy; rm -f "${AI_SANDBOX_ROOT:?}/installed/current"
expect_finding "no current" "no revision is installed" "ai-sandbox-install"
healthy; ln -sfn rev/gone "$AI_SANDBOX_ROOT/installed/current"
expect_finding "current names a missing revision" "rev/gone, which does not exist" "ai-sandbox-install"
healthy; rm -f "${AI_SANDBOX_ROOT:?}/bin"
expect_finding "no bin link" "does not link to installed/current/bin/ai"
healthy; : > "$HOME/.bashrc"
expect_finding "no bashrc block" "block is not in" "ai-sandbox-install"
healthy; PATH=$(printf '%s' "$PATH" | sed "s|$AI_SANDBOX_ROOT/bin:||"); rc=$(doctor)
assert_eq "PATH without the bin entry: still exit 0 (an info line)" "$rc" 0
assert_contains "and says to open a new shell" "$(cat "$T/out")" "open a new shell"

# --- check 2: prerequisites, all at once --------------------------------------------------------------------------
healthy; mkdir -p "$T/nogit"
for c in rsync python3 id tr grep sed cat head tail sort uniq awk date hostname env dirname basename readlink find bash apt-get flock realpath mktemp stat diff wc; do
    p=$(command -v $c 2>/dev/null) && ln -sf "$p" "$T/nogit/$c"
done
ln -sf "$REPO_ROOT/tests/ai-sandbox/stub/docker" "$T/nogit/docker"
rc=$(PATH="$T/nogit" bash "$DOCTOR" >"$T/out" 2>"$T/err"; echo $?)
assert_eq "no git: exit 1" "$rc" 1
assert_contains "no git: named with its fix" "$(cat "$T/out")" "'git' is not installed"
healthy; rc=$(DOCKER_STUB_NO_BUILDX=1 doctor)
assert_eq "no buildx: exit 1" "$rc" 1
assert_contains "no buildx: named" "$(cat "$T/out")" "'docker buildx' (BuildKit) is required"

# --- check 2: the git hosting programs, asked for only on a host that uses git hosting (O15) -------------------
mkdir -p "$T/nohost"
ln -s "$REPO_ROOT/tests/ai-sandbox/stub/docker" "$T/nohost/docker"
# every program of PATH (the first of a name wins, as in a lookup) but the three
while IFS= read -r d; do
    for f in "$d"/*; do
        [ -f "$f" ] && [ -x "$f" ] && [ ! -e "$T/nohost/${f##*/}" ] && ln -s "$f" "$T/nohost/${f##*/}"
    done
done < <(printf '%s' "$PATH" | tr ':' '\n')
rm -f "$T/nohost/secret-tool" "$T/nohost/openssl" "$T/nohost/curl"
bare() { PATH="$T/nohost" bash "$DOCTOR" >"$T/out" 2>"$T/err"; echo $?; }
hosting_findings() { grep -c -E "finding: '(secret-tool|openssl|curl)' is not installed" "$T/out"; }
a_list() {   # <service field>: a sandbox whose list has that project line
    mkdir -p "$AI_SANDBOX_ROOT/p-0-agent"; : > "$AI_SANDBOX_ROOT/p-0-agent/docker-compose.yml"
    printf 'project|%s|.|\n' "$1" > "$AI_SANDBOX_ROOT/p-0-agent/repos"
}
healthy; rc=$(bare)
assert_eq "O15: no git hosting: none of the three is asked for" "$rc $(hosting_findings)" "0 0"
healthy; a_list 'none|'; rc=$(bare)
assert_eq "O15: a list naming no service: still not asked for" "$(hosting_findings)" 0
healthy; : > "$AI_SANDBOX_ROOT/git-hosting"; rc=$(bare)
assert_eq "O15: with git-hosting: one finding each, exit 1" "$rc $(hosting_findings)" "1 3"
assert_contains "O15: secret-tool names its package" "$(cat "$T/out")" "libsecret-tools"
healthy; a_list 'github|acme/app'; rc=$(bare)
assert_eq "O15: a list naming a service alone: asked for" "$(hosting_findings)" 3
healthy; : > "$AI_SANDBOX_ROOT/git-hosting"
for c in secret-tool openssl curl; do ln -sf /bin/true "$T/nohost/$c"; done
rc=$(bare)
assert_eq "O15: all three there: no finding" "$(hosting_findings)" 0

# --- check 3: the budget -----------------------------------------------------------------------------------------
healthy; rm -f "${AI_SANDBOX_ROOT:?}/config"
expect_finding "no budget" "memory budget is not set" "ai-sandbox-install"
healthy; printf 'AI_SANDBOX_MEMORY_BUDGET_GB=lots\n' > "$AI_SANDBOX_ROOT/config"
expect_finding "an invalid budget" "memory budget is not set to a whole number"

# --- check 4: host files and settings ----------------------------------------------------------------------------------
healthy; chmod 555 "$HOME/.claude"
expect_finding "a ~/.claude the user cannot write" "$HOME/.claude is not yours or not writable" "sudo chown -R \"\$USER\": $HOME/.claude, then ai-sandbox-install"
chmod 755 "$HOME/.claude"
healthy; mkdir -p "$HOME/.gemini"; chmod 555 "$HOME/.gemini"
expect_finding "a ~/.gemini the user cannot write" "$HOME/.gemini is not yours or not writable"
chmod 755 "$HOME/.gemini"
healthy; printf '{ not json' > "$HOME/.claude/settings.json"
expect_finding "invalid settings JSON" "is not valid JSON" "ai-sandbox-install"
healthy; printf '{}\n' > "$HOME/.claude/settings.json"
expect_finding "settings without the entries" "has no statusLine entry"
assert_contains "and no hook entry" "$(cat "$T/out")" "no SessionStart lead-rules-hook entry"
assert_contains "and no Stop entry" "$(cat "$T/out")" "no Stop idle-handover entry"
assert_contains "and no UserPromptSubmit entry" "$(cat "$T/out")" "no UserPromptSubmit idle-handover entry"
healthy; python3 -I - "$HOME/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); del d["hooks"]["Stop"]
json.dump(d, open(sys.argv[1], "w"))
PY
expect_finding "settings without the Stop entry" "has no Stop idle-handover entry" "ai-sandbox-install"
ai_sandbox_write_claude_settings "$HOME/.claude/settings.json" >/dev/null 2>&1
assert_eq "after the writer ran the doctor is satisfied with the Stop entry" "$(doctor)" 0
healthy; rm -f "${HOME:?}/.claude/settings.json"
expect_finding "no settings file" "does not exist"
healthy; python3 -I - "$HOME/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["statusLine"] = {"type": "command", "command": "mine"}
json.dump(d, open(sys.argv[1], "w"))
PY
rc=$(doctor); assert_eq "a statusLine of the user's: exit 0, an info line" "$rc" 0
assert_contains "the info line" "$(cat "$T/out")" "has a statusLine of your own"
healthy; printf '#!/usr/bin/env bash\nexit 1\n' > "$AI_SANDBOX_ROOT/installed/rev/test/bin/ai/lead-rules-hook"
expect_finding "a hook program that fails" "does not exit 0"
healthy; printf '#!/usr/bin/env bash\nexit 1\n' > "$AI_SANDBOX_ROOT/installed/rev/test/bin/ai/idle-handover"
expect_finding "an idle-handover program that fails" "idle-handover" "ai-sandbox-install"
healthy; rm -f "${AI_SANDBOX_ROOT:?}/installed/rev/test/bin/ai/idle-handover"
expect_finding "an idle-handover program that is missing" "is not there or not executable"

# --- check 5: shared knowledge -------------------------------------------------------------------------------------------
healthy; rc=$(doctor)
assert_contains "knowledge not configured: an info line" "$(cat "$T/out")" "shared knowledge is not configured (optional)"
kn_setup() {
    healthy
    mkdir -p "$AI_KNOWLEDGE_ROOT/main" "$AI_KNOWLEDGE_RENDER/skills/foo" "$HOME/.claude/agents" "$HOME/.gemini/config/skills" "$HOME/.agents/skills"
    printf 'REMOTE=x\nINTEGRATOR=\n' > "$AI_KNOWLEDGE_CONFIG"
    printf 'one\n' > "$AI_KNOWLEDGE_RENDER/skills/foo/SKILL.md"
}
kn_setup; expect_finding "a rendered skill not placed" "foo is rendered but not placed for agy" "ai-sandbox-install"
kn_setup; cp -a "$AI_KNOWLEDGE_RENDER/skills/foo" "$HOME/.gemini/config/skills/foo"; printf 'foo\n' > "$AI_KNOWLEDGE_ROOT/agy-config-skills.placed"
rc=$(doctor); assert_eq "a placed skill that matches: exit 0" "$rc" 0
printf 'changed\n' > "$HOME/.gemini/config/skills/foo/SKILL.md"
expect_finding "a stale placed copy" "differs from the render"
rm -f "${HOME:?}/.gemini/config/skills/foo/SKILL.md"
expect_finding "a partial copy" "differs from the render"
kn_setup; cp -a "$AI_KNOWLEDGE_RENDER/skills/foo" "$HOME/.gemini/config/skills/foo"; printf 'mine\n' > "$HOME/.gemini/config/skills/foo/SKILL.md"
rc=$(doctor); assert_eq "a same-named directory the record does not name: exit 0" "$rc" 0
assert_contains "it is the user's, an info line" "$(cat "$T/out")" "is yours (not placed by the render)"
kn_setup; rm -rf "${AI_KNOWLEDGE_RENDER:?}"
expect_finding "no render" "knowledge render" "ai-sandbox-install"
kn_setup; chmod 555 "$HOME/.gemini/config/skills"
expect_finding "an unwritable ~/.gemini/config/skills" "$HOME/.gemini/config/skills is not yours or not writable"
assert_contains "the placement finding names the ownership fix first" "$(cat "$T/out")" "sudo chown -R \"\$USER\": $HOME/.gemini/config/skills"
chmod 755 "$HOME/.gemini/config/skills"
kn_setup; rm -rf "${AI_KNOWLEDGE_RENDER:?}/skills/foo"; printf 'REMOTE=x\nINTEGRATOR=%s\n' "$T/gone-project" > "$AI_KNOWLEDGE_CONFIG"
rc=$(doctor); assert_eq "an INTEGRATOR= naming a gone directory: exit 0, info" "$rc" 0
assert_contains "the info line names the config line" "$(cat "$T/out")" "change or clear the INTEGRATOR= line"

# --- check 6: sandboxes ----------------------------------------------------------------------------------------------------
healthy; proj="$T/work/p"; mkdir -p "$proj" "$T/work/neighbour"   # an empty parent would read as an unmounted disk
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$proj" >"$T/c.out" 2>&1 || cat "$T/c.out"
dir=$(ai_sandbox_dir_for "$proj"); name=$(basename "$dir")
rc=$(doctor); assert_eq "a current sandbox: exit 0" "$rc" 0
assert_contains "one line, stopped, current" "$(cat "$T/out")" "$name (stopped): current"
rc=$(DOCKER_STUB_PS="$name" doctor)
assert_contains "running is read from docker ps" "$(cat "$T/out")" "$name (running)"
rc=$(DOCKER_STUB_NO_DAEMON=1 doctor)
assert_contains "docker unreachable: unknown, not stopped" "$(cat "$T/out")" "$name (unknown)"
assert_eq "docker unreachable is a finding (prerequisites)" "$rc" 1
ai_sandbox_env_unset "$dir" "$AI_SANDBOX_GENERATION_KEY"
rc=$(doctor); assert_eq "an outdated sandbox is an info line, exit 0" "$rc" 0
assert_contains "it names the bulk command" "$(cat "$T/out")" "create-ai-sandbox.sh --outdated"
ai_sandbox_env_unset "$dir" SANDBOX_KNOWLEDGE
expect_finding "a stale (unstamped) sandbox" "$name (stopped) is unstamped" "create-ai-sandbox.sh $proj"
rm -rf "${proj:?}"
rc=$(doctor); assert_eq "an orphan (project gone) is an info line, exit 0" "$rc" 0
assert_contains "named" "$(cat "$T/out")" "its project $proj is gone"
# the state of the project is ai-sandbox-gc's (ai_sandbox_project_presence), not '[ -d ]'
mkdir -p "$T/work/other"; printf '%s\n' "$T/work/other" > "$dir/project-path"
rc=$(doctor); assert_contains "disagreeing paths: both named" "$(cat "$T/out")" "recorded paths disagree: $proj is not there and $T/work/other is there"
assert_eq "and not called gone" "$(grep -c 'is gone' "$T/out")" 0
printf '%s\n' "$T/nodisk/p" > "$dir/project-path"; ai_sandbox_env_set "$dir" SANDBOX_PROJECT_DIR "$T/nodisk/p"
rc=$(doctor); assert_contains "an unmounted disk: unavailable" "$(cat "$T/out")" "project unavailable: $T/nodisk/p is not there and the directory above it is missing"
assert_eq "not called gone" "$(grep -c 'is gone' "$T/out")" 0

# --- check 6: every field of the line (C-DOCTOR), each state ------------------------------------------------------
healthy; proj="$T/work/l"; mkdir -p "$proj" "$T/work/neighbour"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$proj" >"$T/c.out" 2>&1 || cat "$T/c.out"
dir=$(ai_sandbox_dir_for "$proj"); name=$(basename "$dir")
tag=$(sed -n 's/^    image: "\(.*\)"$/\1/p' "$dir/docker-compose.yml")
export DOCKER_STUB_STATE="$T/dstate" TZ=UTC; mkdir -p "$DOCKER_STUB_STATE"
NEW="sha256:bbbb$(printf '%060d' 0)"; OLD="sha256:cccc$(printf '%060d' 0)"
printf '%s\t3GB\t1GB\tyes\t%s\n' "$NEW" "$tag" > "$DOCKER_STUB_STATE/images"
ctr() {   # <image> <state> [<started>]
    printf 'c1\t%s\t%s\t%s\t12MB (virtual 3.1GB)\t%s\n' "$1" "$name" "$2" "${3:-2026-12-23T10:11:12.5Z}" > "$DOCKER_STUB_STATE/containers"
}
line() { rc=$(doctor); grep -F -- "$name (" "$T/out"; }
ai_sandbox_env_set "$dir" SANDBOX_MEMORY_GB 8
ai_sandbox_env_set "$dir" SANDBOX_DISPLAY_MODE none
for key in SANDBOX_WITH_DOCKER SANDBOX_WITH_AUDIO SANDBOX_KNOWLEDGE SANDBOX_HOST_LOGINS; do ai_sandbox_env_set "$dir" $key 0; done
rm -f "${dir:?}/repos" "${dir:?}/.seeded"
ctr "$NEW" exited
assert_eq "the whole line of a stopped, current sandbox" "$(line | sed 's/^ *info: //')" \
    "$name (stopped): current; image current; memory 8 GB; on: nothing; container 12MB (virtual 3.1GB); last start 2026-12-23 10:11"
ctr "$OLD" running
assert_contains "running, on an older image" "$(line)" "$name (running): current; image older;"
ctr "$NEW" exited 0001-01-01T00:00:00Z
assert_contains "never started" "$(line)" "last start never"
: > "$DOCKER_STUB_STATE/containers"
assert_contains "no container" "$(line)" "$name (stopped): current; image no container; memory 8 GB; on: nothing; container none; last start none"
ctr "$NEW" exited
for fail in ps inspect imageinspect; do
    rc=$(DOCKER_STUB_FAIL=$fail doctor); l=$(grep -F -- "$name (" "$T/out")
    assert_contains "'$fail' fails: the image is unknown" "$l" "image unknown"
    case $fail in
        ps) assert_contains "a failed ps: the state is unknown, not stopped" "$l" "$name (unknown)"
            assert_contains "a failed ps: the size too" "$l" "container unknown" ;;
        inspect) assert_contains "a failed inspect: the last start is unknown" "$l" "last start unknown" ;;
    esac
done
rc=$(DOCKER_STUB_NO_DAEMON=1 doctor); l=$(grep -F -- "$name (" "$T/out")
assert_contains "no daemon: state, image, size and start unknown" "$l" "$name (unknown): current; image unknown; memory 8 GB; on: nothing; container unknown; last start unknown"
# what is switched on
ai_sandbox_env_set "$dir" SANDBOX_DISPLAY_MODE xpra
ai_sandbox_env_set "$dir" SANDBOX_WITH_DOCKER 1
ai_sandbox_env_set "$dir" SANDBOX_WITH_AUDIO 2
ai_sandbox_env_set "$dir" SANDBOX_HOST_LOGINS 1
printf 'project|github|acme/app|\nlib|none||\nx|bitbucket|acme/x|\n' > "$dir/repos"
assert_contains "switched on" "$(line)" "on: display xpra, docker, audio, host logins, git repos 2;"
ai_sandbox_env_set "$dir" SANDBOX_KNOWLEDGE 2
assert_contains "knowledge is named" "$(line)" "audio, knowledge, host logins"
ai_sandbox_env_set "$dir" SANDBOX_WITH_AUDIO 1   # written while audio was the default: the host's sound is shared
assert_contains "audio shared by the old default is named" "$(line)" "docker, audio, knowledge"
ai_sandbox_env_set "$dir" SANDBOX_KNOWLEDGE 0
ai_sandbox_env_unset "$dir" SANDBOX_HOST_LOGINS; : > "$dir/.seeded"
assert_contains "logins of a sandbox from before the mode was recorded" "$(line)" "host logins not recorded"
# a memory value that is not a whole number: not stated as a fact, and nothing of it reaches the terminal
ai_sandbox_env_set "$dir" SANDBOX_MEMORY_GB $'8x\033[31m'
assert_contains "a malformed memory value reads unknown" "$(line)" "; memory unknown; on:"
assert_eq "and nothing of it is printed, on either stream" "$(cat "$T/out" "$T/err" | grep -c '8x')" 0
ai_sandbox_env_set "$dir" SANDBOX_MEMORY_GB 8
# the report over sandboxes with containers only reads
before=$(snapshot); : > "$DOCKER_STUB_LOG"; rc=$(doctor)
assert_eq "with a container: HOME unchanged" "$(snapshot)" "$before"
assert_eq "with a container: docker asked only read-only questions" \
    "$(awk '{print $1" "$2}' "$DOCKER_STUB_LOG" | sort -u | grep -v -E '^(info|ps -a|ps --format|inspect -f|image inspect|compose version|buildx version)' | grep -c .)" 0
# the configuration column
ai_sandbox_env_unset "$dir" "$AI_SANDBOX_GENERATION_KEY"
assert_contains "outdated, with the command, and the other fields" "$(line)" "outdated: it records no generation, so it was not made by the installed revision's create (re-create all with create-ai-sandbox.sh --outdated); image current;"
ai_sandbox_env_unset "$dir" SANDBOX_KNOWLEDGE
assert_contains "stale or unstamped is a finding with the other fields" "$(line)" "finding: $name (stopped) is unstamped: it was created before the knowledge stamp existed; image current; memory 8 GB;"
assert_contains "and its fix" "$(cat "$T/out")" "fix: create-ai-sandbox.sh $proj"
rm -rf "${proj:?}"
assert_contains "orphaned, with ai-sandbox-gc" "$(line)" "$name (stopped): orphaned, its project $proj is gone (it blocks nothing; remove it with ai-sandbox-gc); image current;"
rm -f "${dir:?}/project-path"; ai_sandbox_env_unset "$dir" SANDBOX_PROJECT_DIR
assert_contains "no recorded project, its configuration still judged" "$(line)" "$name (stopped) is unstamped"
assert_contains "and said" "$(line)" "no recorded project"
assert_eq "one line per sandbox" "$(rc=$(doctor); grep -c -E "(info|finding): $name " "$T/out")" 1
unset DOCKER_STUB_STATE TZ

# --- round 2 of T06's review: one definition, the writer's predicate, the display rule ------------------------------
# I-1: the lib decides whether a revision is installed; the doctor takes its word, whatever the anchors say.
healthy; chmod -R u+w "${AI_SANDBOX_ROOT:?}/installed/rev/test/tools"; rm -rf "${AI_SANDBOX_ROOT:?}/installed/rev/test/tools"
out=$(bash -c '. "$1/bin/ai/ai-sandbox-lib.sh"; . "$1/bin/ai/ai-sandbox-host-checks.sh"; ai_sandbox_rev_installed() { return 0; }; ai_sandbox_hostcheck_install' _ "$REPO_ROOT" 2>&1)
assert_eq "a revision the lib counts as installed is no finding, whatever the anchors" "$(printf '%s' "$out" | grep -c '^finding')" 0
healthy
out=$(bash -c '. "$1/bin/ai/ai-sandbox-lib.sh"; . "$1/bin/ai/ai-sandbox-host-checks.sh"; ai_sandbox_rev_installed() { return 1; }; ai_sandbox_hostcheck_install' _ "$REPO_ROOT" 2>&1)
assert_eq "and one it does not count is a finding even with every anchor present" "$(printf '%s' "$out" | grep -c '^finding')" 1
# M-4: the fresh-clone recovery names the origin src.git holds, when it is a kind the installer takes.
healthy; rm -f "${AI_SANDBOX_ROOT:?}/installed/rev/test/bin/ai/ai-sandbox-install"
git init -q --bare "$AI_SANDBOX_ROOT/installed/src.git"; git --git-dir="$AI_SANDBOX_ROOT/installed/src.git" config remote.origin.url https://example.org/team/agent-circus.git
expect_finding "no installer, an origin in src.git" "no installer is on PATH" "git clone https://example.org/team/agent-circus.git "
git --git-dir="$AI_SANDBOX_ROOT/installed/src.git" config remote.origin.url 'ext::sh -c evil'
expect_finding "an origin of a kind the installer refuses is not shown" "no installer is on PATH" "git clone <url> "
# M-1: the settings check agrees with what the writer repairs.
healthy; : > "$HOME/.claude/settings.json"
expect_finding "an empty settings file is the writer's to repair" "has no statusLine entry" "ai-sandbox-install"
ai_sandbox_write_claude_settings "$HOME/.claude/settings.json" >/dev/null 2>&1
assert_eq "after the writer ran the doctor is satisfied" "$(doctor)" 0
for shape in '{"hooks": []}' '{"hooks": {"SessionStart": "x"}}'; do
    healthy; printf '%s\n' "$shape" > "$HOME/.claude/settings.json"
    ai_sandbox_write_claude_settings "$HOME/.claude/settings.json" >/dev/null 2>&1
    expect_finding "settings $shape, which the writer keeps" "shape the installer keeps" "by hand, then ai-sandbox-install"
    assert_eq "the writer changed nothing in it ($shape)" "$(grep -c 'lead-rules-hook' "$HOME/.claude/settings.json")" 0
done
# M-2: no python3: the settings file is "could not be checked", not "not valid JSON"; check 2 names python3.
healthy; mkdir -p "$T/nopy"
for c in git rsync id tr grep sed cat head tail sort uniq awk date hostname env dirname basename readlink find bash apt-get flock realpath mktemp stat diff wc; do
    p=$(command -v $c 2>/dev/null) && ln -sf "$p" "$T/nopy/$c"
done
ln -sf "$REPO_ROOT/tests/ai-sandbox/stub/docker" "$T/nopy/docker"
rc=$(PATH="$T/nopy" bash "$DOCTOR" >"$T/out" 2>"$T/err"; echo $?)
assert_eq "no python3: exit 1" "$rc" 1
assert_contains "check 2 names python3" "$(cat "$T/out")" "python3"
assert_contains "the settings file could not be checked" "$(cat "$T/out")" "could not be checked"
assert_eq "and it is not called invalid JSON" "$(grep -c 'not valid JSON' "$T/out")" 0
# N-1: a crash of the settings program is a finding, not "nothing needs fixing".
healthy; python3 -c 'print("[" * 100000 + "]" * 100000)' > "$HOME/.claude/settings.json"
expect_finding "deeply nested settings JSON crashes the reader" "could not read" "by hand, then ai-sandbox-install"
# I-3: the report cleans its own output: a control character in a project path is dropped, here and for any caller.
healthy; proj="$T/work/q"; mkdir -p "$proj"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$proj" >"$T/c.out" 2>&1 || cat "$T/c.out"
dir=$(ai_sandbox_dir_for "$proj")
ai_sandbox_env_set "$dir" SANDBOX_PROJECT_DIR "$T/work/gone"$'\001'"evil"$'\033'"[31m"
. "$REPO_ROOT/bin/ai/ai-sandbox-host-checks.sh"
assert_eq "the runner's own output holds no control character but newline and tab" "$(ai_sandbox_host_checks_report 6 | LC_ALL=C tr -d '\n\t' | LC_ALL=C grep -c '[[:cntrl:]]')" 0
assert_contains "and still names the project (cleaned)" "$(ai_sandbox_host_checks_report 6)" "work/gone"
assert_contains "the count is set in the current shell" "$(ai_sandbox_host_checks_report 6 >/dev/null; echo "n=$AI_SANDBOX_HOST_FINDINGS")" "n=0"
# M-3: a record naming another integrator is an info line; the host is untouched and no network is used,
# on a host with knowledge configured and a sandbox.
kn_setup; proj="$T/work/r"; mkdir -p "$proj" "$T/integ"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$proj" >"$T/c.out" 2>&1 || cat "$T/c.out"
printf 'REMOTE=x\nINTEGRATOR=%s\n' "$T/integ" > "$AI_KNOWLEDGE_CONFIG"
git init -q "$AI_KNOWLEDGE_ROOT/main"; (cd "$AI_KNOWLEDGE_ROOT/main" && printf 'hi\n\n<!-- ai-knowledge integrator: otherhost:/p -->\n' > README.md \
    && git add README.md && git -c user.name=t -c user.email=t@t commit -q -m r && git update-ref refs/remotes/origin/main HEAD)
before=$(snapshot); : > "$NET_LOG"; : > "$DOCKER_STUB_LOG"
rc=$(doctor)
assert_eq "another integrator's record: exit 0" "$rc" 0
assert_contains "the info line names both" "$(cat "$T/out")" "names the integrator otherhost:/p; this host's config names $(hostname):$T/integ"
assert_eq "knowledge and a sandbox: HOME unchanged" "$(snapshot)" "$before"
assert_eq "knowledge and a sandbox: no fetch, clone, ls-remote, push or ssh call" "$(grep -c -E 'fetch|clone|ls-remote|push|pull|^ssh' "$NET_LOG")" 0
assert_eq "knowledge and a sandbox: docker asked only read-only questions" \
    "$(awk '{print $1" "$2}' "$DOCKER_STUB_LOG" | sort -u | grep -v -E '^(info|ps|inspect -f|image inspect|compose version|buildx version)' | grep -c .)" 0
printf 'hi\n\n<!-- ai-knowledge integrator: %s:%s -->\n' "$(hostname)" "$T/integ" > "$AI_KNOWLEDGE_ROOT/main/README.md"
(cd "$AI_KNOWLEDGE_ROOT/main" && git -c user.name=t -c user.email=t@t commit -q -am r2 && git update-ref refs/remotes/origin/main HEAD)
rc=$(doctor); assert_eq "this host's own record: exit 0" "$rc" 0
assert_eq "and no info line about the integrator" "$(grep -c 'names the integrator' "$T/out")" 0

# --- an empty host ---------------------------------------------------------------------------------------------------------------
fake_home >/dev/null; rm -rf "${AI_SANDBOX_ROOT:?}/installed" "${AI_SANDBOX_ROOT:?}/bin" "${AI_SANDBOX_ROOT:?}/config"
rc=$(doctor)
assert_eq "an empty host: exit 1" "$rc" 1
assert_contains "no install" "$(cat "$T/out")" "no revision is installed"
assert_contains "no budget" "$(cat "$T/out")" "memory budget is not set"
assert_contains "no sandbox" "$(cat "$T/out")" "no sandbox yet"
assert_eq "still one line per check" "$(grep -c -E '^[0-9]\. ' "$T/out")" 6

chmod -R u+w "${T:?}" "${HOMES[@]}" 2>/dev/null; rm -rf "${T:?}" "${HOMES[@]}"
finish
