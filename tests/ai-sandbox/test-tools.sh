#!/usr/bin/env bash
# The tools agents kept "fixing" by hand: comby's shared libraries, pnpm/yarn
# shims, and SDKMAN's java in the non-interactive shells agents actually get.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
proj="$tmp/work/p"; mkdir -p "$proj"

# A host SDKMAN, so the SDKMAN tooling notes are generated.
SD="$HOME/.sdkman"
mkdir -p "$SD/bin" "$SD/etc" "$SD/candidates/java/21.0.8-tem/bin"
echo 'init' > "$SD/bin/sdkman-init.sh"
ln -s 21.0.8-tem "$SD/candidates/java/current"

bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$proj" >"$tmp/out" 2>&1 || true
build="$AI_SANDBOX_ROOT/image/build"
df=$(cat "$build/Dockerfile")

# --- image -----------------------------------------------------------------
assert_contains "nano is installed"                      "$df" 'nano'
assert_contains "net-tools is installed"                 "$df" 'net-tools'
assert_contains "comby's shared libraries are installed" "$df" 'libev4 libpcre3 libsqlite3-0'
assert_contains "comby is smoke-tested at build time"    "$df" 'comby -version'
assert_contains "uv is pinned"                           "$df" 'ARG UV_VERSION=0.13.8'
assert_contains "headroom is pinned"                     "$df" 'ARG HEADROOM_VERSION=0.42.0'
assert_contains "python packages install with uv"        "$df" 'uv pip install --system'
assert_contains "uv has a BuildKit cache mount"          "$df" '--mount=type=cache,target=/root/.cache/uv'
assert_contains "headroom installs with the sandbox extra" "$df" 'headroom-ai[sandbox]==${HEADROOM_VERSION}'
assert_contains "the image build runs under BuildKit"    "$(cat "$REPO_ROOT/bin/ai/create.d/image.sh")" 'DOCKER_BUILDKIT=1 docker build'
py_apt=$(printf '%s\n' "$df" | grep -n 'python3 python3-pip python3-venv' | head -1 | cut -d: -f1)
big_apt=$(printf '%s\n' "$df" | grep -n 'google-cloud-cli cloudflared gh nodejs' | head -1 | cut -d: -f1)
uv_run=$(printf '%s\n' "$df" | grep -n 'uv pip install --system' | head -1 | cut -d: -f1)
assert_eq "python apt layer is its own, before the big apt layer" "$([ -n "$py_apt" ] && [ "$py_apt" -lt "$big_apt" ] && echo yes)" yes
assert_eq "python packages follow the python apt layer, before the big one" "$([ -n "$uv_run" ] && [ "$uv_run" -gt "$py_apt" ] && [ "$uv_run" -lt "$big_apt" ] && echo yes)" yes
big_start=$(printf '%s\n' "$df" | head -n "$big_apt" | grep -n '^RUN apt-get update' | tail -1 | cut -d: -f1)
assert_eq "big apt layer no longer lists python"         "$(printf '%s\n' "$df" | sed -n "${big_start},${big_apt}p;/dbus-uuidgen/q" | grep -c python3)" 0
assert_eq "python apt layer sits outside the big apt layer" "$([ "$py_apt" -lt "$big_start" ] && echo yes)" yes
# Each version ARG sits right before its RUN: the Python ARGs after the python apt layer,
# the Chrome and Antigravity ones after the Python install, so their bumps leave it cached.
arg_line() { printf '%s\n' "$df" | grep -n "^ARG $1=" | head -1 | cut -d: -f1; }
assert_eq "UV_VERSION is declared after the python apt layer" "$([ "$(arg_line UV_VERSION)" -gt "$py_apt" ] && echo yes)" yes
# The default (no display) build has no GUI pins; an xpra build has them, after the same install.
for gui in GOOGLE_CHROME_VERSION ANTIGRAVITY_HUB_VERSION ANTIGRAVITY_IDE_VERSION; do
    assert_eq "no display: $gui is not in the Dockerfile" "$(arg_line "$gui")" ""
done
assert_eq "no display: the big apt layer has no GUI package" "$(printf '%s\n' "$df" | grep -c -E 'claude-desktop|openbox|xwayland')" 0
for later in ANTIGRAVITY_CLI_VERSION PLAYWRIGHT_VERSION PUPPETEER_CORE_VERSION COMBY_VERSION GITLEAKS_VERSION; do
    l=$(arg_line "$later")
    assert_eq "$later is declared after the python install" "$([ -n "$l" ] && [ "$l" -gt "$uv_run" ] && echo yes)" yes
done
assert_eq "no unfilled ARG placeholder is left"          "$(printf '%s\n' "$df" | grep -c '@[A-Z_0-9]*@')" 0
assert_contains "playwright is pinned"                   "$df" 'ARG PLAYWRIGHT_VERSION=1.65.1'
assert_contains "puppeteer-core is pinned"               "$df" 'ARG PUPPETEER_CORE_VERSION=25.17.0'
# A project's own 'npx playwright install' writes into PLAYWRIGHT_BROWSERS_PATH (lock dir included): the sandbox user must be able to.
assert_contains "the browsers path is writable by the sandbox user" "$df" 'chmod -R a+rwX "${PLAYWRIGHT_BROWSERS_PATH}"'
assert_contains "and its top directory takes new revisions and locks"  "$df" 'chmod 1777 "${PLAYWRIGHT_BROWSERS_PATH}"'
# NODE_PATH is not global (a project's require must not see the global modules); only the build smoke test sets it.
assert_eq "NODE_PATH is set once, for the smoke test only" "$(printf '%s\n' "$df" | grep -c 'NODE_PATH=')" 1
assert_contains "and there it prefixes the node command" "$df" 'NODE_PATH=/usr/lib/node_modules node -e'
# Without buildx the build cannot use cache mounts: fail before doing anything.
DOCKER_STUB_NO_BUILDX=1 bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --no-start "$proj" >"$tmp/out.nobx" 2>&1; nobx_rc=$?
assert_ne       "create refuses without docker buildx"   "$nobx_rc" 0
assert_contains "and names buildx"                       "$(cat "$tmp/out.nobx")" "'docker buildx' (BuildKit) is required"
for gone in torch lancedb fastembed pypdf tqdm 'headroom-ai\[all\]' semantic-docs semantic_docs; do
    assert_eq "the image no longer mentions $gone" "$(printf '%s\n' "$df" | grep -c -E "$gone")" 0
done
assert_contains "the agent-log-trimmer wrapper stays"    "$df" 'tools.agent_log_trimmer'
assert_contains "headroom is still smoke-tested"         "$df" "python3 -c 'import headroom'"
assert_contains "gitleaks is downloaded at the pinned release" "$df" 'releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz'
assert_contains "the pinned gitleaks version is passed to the build" "$df" 'ARG GITLEAKS_VERSION=8.30.1'
assert_contains "the gitleaks tarball is verified against the pinned sha256" "$df" 'sha256sum -c -'
assert_contains "the pinned sha256 is passed to the build" "$df" 'ARG GITLEAKS_LINUX_X64_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb'
assert_contains "gitleaks is extracted root-owned" "$df" 'tar -xzf /tmp/gitleaks.tar.gz --no-same-owner'
# (the copies of the version in .githooks and README.md are checked by tests/git-hooks/test-hooks.sh)
assert_contains "gitleaks is smoke-tested at build time" "$df" 'gitleaks version; '
assert_contains "agy is installed from the antigravity tarball" \
    "$df" 'mv /tmp/antigravity /usr/local/bin/agy'
# Managed settings: the only place Claude Code accepts classifier (autoMode)
# rules from inside a sandbox, and root-owned so the sandbox user cannot edit it.
assert_contains "managed settings are installed for Claude Code" "$df" \
    'COPY claude-managed-settings.json /etc/claude-code/managed-settings.json'
ms=$(cat "$build/claude-managed-settings.json")
assert_contains "agy -p is allowed by permission rule"  "$ms" '"Bash(agy -p *)"'
assert_contains "agy models is allowed by permission rule" "$ms" '"Bash(agy models)"'
assert_contains "and made read-only to the sandbox user" "$df" 'chmod 0644 /etc/claude-code/managed-settings.json'
assert_contains "autoMode inherits the defaults"        "$ms" '"$defaults"'
assert_contains "autoMode authorises agy"               "$ms" 'agy (Antigravity CLI, Gemini) is a user-approved model provider'
assert_contains "ai-delegate is allowed by permission rule" "$ms" '"Bash(ai-delegate *)"'
assert_contains "autoMode authorises ai-delegate"        "$ms" '`agy -p` or `ai-delegate` is authorized'
assert_eq "managed settings JSON parses" "$(python3 -m json.tool "$build/claude-managed-settings.json" >/dev/null 2>&1; echo $?)" '0'
# The status line: one command for every sandbox, installed beside ai-delegate.
assert_eq "managed settings run context-statusline as the status line" \
    "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["statusLine"]["command"])' "$build/claude-managed-settings.json" 2>&1)" \
    'context-statusline'
assert_contains "context-statusline is installed in the image" "$df" 'COPY context-statusline /usr/local/bin/context-statusline'
assert_file     "context-statusline is in the build context"   "$build/context-statusline"
# The lead hook (P27): one SessionStart entry, no matcher, beside the status line.
assert_eq "managed settings run lead-rules-hook at session start, with no matcher" \
    "$(python3 -c 'import json,sys; e=json.load(open(sys.argv[1]))["hooks"]["SessionStart"]; h=e[0]["hooks"][0]; print(len(e), len(e[0]["hooks"]), "matcher" in e[0], "matcher" in h, h["type"], h["command"])' "$build/claude-managed-settings.json" 2>&1)" \
    '1 1 False False command lead-rules-hook'
assert_contains "lead-rules-hook is installed in the image" "$df" 'COPY lead-rules-hook /usr/local/bin/lead-rules-hook'
assert_contains "lead-rules-hook is made executable (in the chmod list)" "$df" '                /usr/local/bin/lead-rules-hook \'
assert_file     "lead-rules-hook is in the build context"   "$build/lead-rules-hook"
# The idle handover (Stop asyncRewake timer, UserPromptSubmit killer): wrapper in the image, entries in the managed settings.
assert_eq "managed settings run the idle-handover Stop timer in the background, with a timeout above the idle time" \
    "$(python3 -c 'import json,sys; sys.path.insert(0, sys.argv[2]); from tools.idle_handover.idle_handover import IDLE_SECONDS; e=json.load(open(sys.argv[1]))["hooks"]["Stop"]; h=e[0]["hooks"][0]; print(len(e), len(e[0]["hooks"]), h["command"], h["asyncRewake"], h["timeout"] > IDLE_SECONDS)' "$build/claude-managed-settings.json" "$REPO_ROOT" 2>&1)" \
    '1 1 idle-handover stop True True'
assert_eq "managed settings run idle-handover on every user message" \
    "$(python3 -c 'import json,sys; e=json.load(open(sys.argv[1]))["hooks"]["UserPromptSubmit"]; h=e[0]["hooks"][0]; print(len(e), len(e[0]["hooks"]), h["command"])' "$build/claude-managed-settings.json" 2>&1)" \
    '1 1 idle-handover prompt'
assert_contains "idle-handover is installed in the image" "$df" 'COPY idle-handover /usr/local/bin/idle-handover'
assert_contains "idle-handover is made executable (in the chmod list)" "$df" '                /usr/local/bin/idle-handover \'
assert_file     "idle-handover is in the build context"   "$build/idle-handover"
assert_contains "corepack shims are enabled"             "$df" 'corepack enable'
assert_contains "pnpm and yarn are pre-warmed"           "$df" 'corepack prepare pnpm@latest yarn@stable --activate'
assert_contains "corepack cache is shared, not root's"   "$df" 'COREPACK_HOME=/usr/local/share/corepack'
assert_contains "and handed to the sandbox user"         "$df" '"${COREPACK_HOME}"'
assert_contains "env file reaches non-interactive bash"  "$df" 'ENV BASH_ENV=/etc/ai-sandbox-env.sh'
assert_contains "env file reaches login shells"          "$df" 'ln -s /etc/ai-sandbox-env.sh /etc/profile.d/ai-sandbox.sh'
assert_contains "sdk wrapper is installed"               "$df" 'COPY sandbox-sdk      /usr/local/bin/sdk'
assert_file     "env file is in the build context"       "$build/sandbox-env.sh"
assert_file     "sdk wrapper is in the build context"    "$build/sandbox-sdk"
assert_contains "interactive shells use the same env file" \
    "$(cat "$build/sandbox-bashrc.sh")" '. /etc/ai-sandbox-env.sh'

# --- the same build for a sandbox with a display: the GUI pins and packages are back ---
xs="$tmp/xstub"; mkdir -p "$xs"
for t in xpra Xvfb xauth; do printf '#!/bin/sh\nexit 0\n' > "$xs/$t"; done
printf '#!/bin/sh\necho 0123456789abcdef0123456789abcdef\n' > "$xs/mcookie"; chmod +x "$xs"/*
PATH="$xs:$PATH" bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=xpra --no-start "$proj" >"$tmp/out.gui" 2>&1 || true
gdf=$(cat "$build/Dockerfile")
assert_contains "xpra build: the GUI apt packages are installed" "$gdf" 'claude-desktop antigravity'
guv=$(printf '%s\n' "$gdf" | grep -n 'uv pip install --system' | head -1 | cut -d: -f1)
for gui in GOOGLE_CHROME_VERSION ANTIGRAVITY_HUB_VERSION ANTIGRAVITY_IDE_VERSION; do
    gl=$(printf '%s\n' "$gdf" | grep -n "^ARG $gui=" | head -1 | cut -d: -f1)
    assert_eq "xpra build: $gui is declared after the python install" "$([ -n "$gl" ] && [ "$gl" -gt "$guv" ] && echo yes)" yes
done
assert_eq "xpra build: no unfilled placeholder" "$(printf '%s\n' "$gdf" | grep -c '@[A-Z_0-9]*@')" 0

# --- the env file, sourced for real ----------------------------------------
# Simulates the container: a farm at ~/.sdkman with java and gradle defaults.
ch="$tmp/container-home"
mkdir -p "$ch/.sdkman/candidates/java/17.0.16-tem/bin" \
         "$ch/.sdkman/candidates/gradle/9.6.1/bin" \
         "$ch/.sdkman/candidates/maven"            # installed, no default
ln -s 17.0.16-tem "$ch/.sdkman/candidates/java/current"
ln -s 9.6.1       "$ch/.sdkman/candidates/gradle/current"
# BASH_ENV (set inside a sandbox) would source the live env file before this one.
env_out=$(env -u BASH_ENV HOME="$ch" PATH=/usr/bin:/bin bash -c '
    unset JAVA_HOME PYTHONPATH SDKMAN_DIR
    . "'"$build/sandbox-env.sh"'"
    p1=$PATH
    . "'"$build/sandbox-env.sh"'"      # a second time, as profile.d + .bashrc would
    echo "PATH=$PATH"
    echo "SAME=$([ "$p1" = "$PATH" ] && echo yes || echo no)"
    echo "JAVA_HOME=$JAVA_HOME"
    echo "SDKMAN_DIR=$SDKMAN_DIR"
    echo "PYTHONPATH=$PYTHONPATH"
    echo "CI=$CI"' 2>&1)
assert_contains "java's bin dir is on PATH"   "$env_out" "$ch/.sdkman/candidates/java/current/bin:"
assert_contains "gradle's bin dir is on PATH" "$env_out" "$ch/.sdkman/candidates/gradle/current/bin:"
assert_contains "sourcing twice adds nothing" "$env_out" 'SAME=yes'
assert_contains "JAVA_HOME points at the default" "$env_out" "JAVA_HOME=$ch/.sdkman/candidates/java/current"
assert_contains "SDKMAN_DIR is exported"      "$env_out" "SDKMAN_DIR=$ch/.sdkman"
assert_contains "PYTHONPATH falls back to HOME" "$env_out" "PYTHONPATH=$ch"
assert_contains "CI is set"                   "$env_out" 'CI=true'
TESTS_RUN=$((TESTS_RUN + 1))
case "$env_out" in
    *maven*) _fail "a candidate without a default is skipped" "$env_out" ;;
    *)       _pass "a candidate without a default is skipped" ;;
esac
# Without SDKMAN on the host nothing must break or be invented.
no_sdk=$(HOME="$tmp/empty-home" PATH=/usr/bin:/bin bash -c '
    unset JAVA_HOME SDKMAN_DIR; . "'"$build/sandbox-env.sh"'"; echo "rc=$? JAVA_HOME=${JAVA_HOME:-unset}"' 2>&1)
assert_eq "no SDKMAN: silent, JAVA_HOME left unset" "$no_sdk" 'rc=0 JAVA_HOME=unset'
# It is sourced by /etc/profile through dash, so it has to be POSIX.
if command -v dash >/dev/null 2>&1; then
    dash_out=$(HOME="$ch" dash -c 'unset SDKMAN_DIR; . "'"$build/sandbox-env.sh"'" && echo "JAVA_HOME=$JAVA_HOME"' 2>&1)
    assert_eq "POSIX sh can source it" "$dash_out" "JAVA_HOME=$ch/.sdkman/candidates/java/current"
fi

# --- the sdk wrapper -------------------------------------------------------
chmod +x "$build/sandbox-sdk"
mkdir -p "$ch/.sdkman/bin"
printf 'sdk() { echo "sdk function got: $*"; }\n' > "$ch/.sdkman/bin/sdkman-init.sh"
unset SDKMAN_DIR                                        # the host's must not leak in
assert_eq "sdk works from a non-interactive shell" \
    "$(HOME="$ch" bash -c '"'"$build/sandbox-sdk"'" default java 17.0.16-tem' 2>&1)" \
    'sdk function got: default java 17.0.16-tem'
use_out=$(HOME="$ch" "$build/sandbox-sdk" use java 17.0.16-tem 2>&1); use_rc=$?
assert_eq       "sdk use is refused: it cannot work here" "$use_rc" '1'
assert_contains "and points at sdk default"   "$use_out" 'sdk default java 17.0.16-tem'
assert_contains "sdk env install still works" \
    "$(HOME="$ch" "$build/sandbox-sdk" env install 2>&1)" 'sdk function got: env install'
none_out=$(HOME="$tmp/empty-home" "$build/sandbox-sdk" default java 17 2>&1); none_rc=$?
assert_eq       "no SDKMAN: sdk fails cleanly" "$none_rc" '1'
assert_contains "and says why"                 "$none_out" 'not available'

# --- what the agents are told ----------------------------------------------
brain=$(cat "$HOME/.gemini/GEMINI.md")
assert_contains "notes forbid apt-installing a JDK" "$brain" 'never apt-get install a JDK'
assert_contains "notes mention comby and ast-grep"  "$brain" '`comby`'
assert_eq "notes no longer mention semantic-docs" "$(printf '%s' "$brain" | grep -c 'semantic-docs')" 0
assert_contains "notes mention pnpm via corepack"   "$brain" 'corepack'
assert_contains "notes mention agy"                 "$brain" '`agy`'
assert_contains "notes mention codex"               "$brain" '`codex`'
assert_contains "notes mention nano"                "$brain" '`nano`'
assert_contains "notes mention gitleaks"             "$brain" '`gitleaks`'
assert_contains "notes say how to call agy"         "$brain" 'agy -p "<prompt>" --model'
# The delegation notes name roles and a skill that only a knowledge repository carries: a host without one is not told them.
assert_eq "no knowledge repository: notes mention ai-delegate is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'ai-delegate <role> <task-file>')" 0
assert_eq "no knowledge repository: notes say when to fall back is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'only when it exits 3 (agy not')" 0
assert_eq "no knowledge repository: notes forbid a second-reviewer subagent is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'Never spawn `second-reviewer` as a Claude subagent.')" 0
assert_eq "no knowledge repository: notes say only the lead delegates is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'Only the lead runs `ai-delegate`; subagents never call it.')" 0
assert_eq "no knowledge repository: notes give the delegate timeout is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'timeout of at least 600000 ms')" 0
assert_eq "no knowledge repository: notes say how to run it in the background is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'or run it in the background')" 0
assert_eq "no knowledge repository: notes route fetched-document tasks away from ai-delegate is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'first, except a task that needs text from a fetched document: that goes to the')" 0
assert_eq "no knowledge repository: notes name the fetched-document route is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- 'Claude scout subagent or a script.')" 0
assert_eq "no knowledge repository: notes point to the delegation skill is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- '`external-model-delegation`, the instruction for using any external model.')" 0
assert_eq "no knowledge repository: notes name the runtimes is absent" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c -F -- '`--runtime agy|codex` (agy when none is named)')" 0
assert_contains "agy stays an approved provider without a knowledge repository" "$brain" 'approved model provider here'
# O16/O18: with no knowledge repository both blocks go to GEMINI.md, the lead block after the all-agents one,
# and a second run replaces them in place.
assert_contains "no knowledge repository: the cache-TTL note is in GEMINI.md" "$brain" 'CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL'
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$proj" >"$tmp/out.again" 2>&1 || true
brain2=$(cat "$HOME/.gemini/GEMINI.md")
assert_eq "second run: all-agents block once" "$(printf '%s\n' "$brain2" | grep -c -F '<!-- BEGIN dev-tools:ai-sandbox-environment -->')" 1
assert_eq "second run: all-agents end marker once" "$(printf '%s\n' "$brain2" | grep -c -F '<!-- END dev-tools:ai-sandbox-environment -->')" 1
assert_eq "second run: lead block once" "$(printf '%s\n' "$brain2" | grep -c -F '<!-- BEGIN dev-tools:ai-sandbox-environment-lead -->')" 1
assert_eq "second run: lead end marker once" "$(printf '%s\n' "$brain2" | grep -c -F '<!-- END dev-tools:ai-sandbox-environment-lead -->')" 1
assert_eq "second run: the lead block follows the all-agents block" \
    "$(printf '%s\n' "$brain2" | awk '/<!-- END dev-tools:ai-sandbox-environment -->/{e=NR} /<!-- BEGIN dev-tools:ai-sandbox-environment-lead -->/{l=NR} END{print (e>0 && l>e) ? "yes" : "no"}')" yes
assert_eq "second run: the knowledge note is still absent" "$(printf '%s\n' "$brain2" | grep -c 'propose-rule')" 0
assert_eq "second run: the delegation notes are still absent" "$(printf '%s' "$brain2" | tr -s ' \n' ' ' | grep -c -F -- 'ai-delegate <role> <task-file>')" 0
# With a knowledge repository configured the same notes are written (to the file rendered into GLOBAL.md).
# The fake home's own paths: the lib's AI_KNOWLEDGE_* were resolved before fake_home.
kroot="$HOME/.ai-sandbox/knowledge"
mkdir -p "$kroot"; printf 'REMOTE=file://%s/none\nINTEGRATOR=none\n' "$tmp" > "$kroot/config"
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$proj" >"$tmp/out.know" 2>&1 || true
kenv=$(tr -s ' \n' ' ' < "$kroot/sandbox-environment-lead.md")
assert_contains "knowledge repository: notes mention ai-delegate" "$kenv" 'ai-delegate <role> <task-file>'
assert_contains "knowledge repository: notes say when to fall back" "$kenv" 'only when it exits 3 (agy not'
assert_contains "knowledge repository: notes forbid a second-reviewer subagent" "$kenv" 'Never spawn `second-reviewer` as a Claude subagent.'
assert_contains "knowledge repository: notes say only the lead delegates" "$kenv" 'Only the lead runs `ai-delegate`; subagents never call it.'
assert_contains "knowledge repository: notes give the delegate timeout" "$kenv" 'timeout of at least 600000 ms'
assert_contains "knowledge repository: notes say how to run it in the background" "$kenv" 'or run it in the background'
assert_contains "knowledge repository: notes route fetched-document tasks away from ai-delegate" "$kenv" 'first, except a task that needs text from a fetched document: that goes to the'
assert_contains "knowledge repository: notes name the fetched-document route" "$kenv" 'Claude scout subagent or a script.'
assert_contains "knowledge repository: notes point to the delegation skill" "$kenv" '`external-model-delegation`, the instruction for using any external model.'
assert_contains "knowledge repository: notes name both runtimes" "$kenv" '`--runtime agy|codex` (agy when none is named)'
assert_contains "knowledge repository: notes say the lead picks the runtime" "$kenv" 'the lead picks the runtime per task'
assert_contains "knowledge repository: notes say each runtime needs a login in the sandbox" "$kenv" 'only if you are logged in to it inside this sandbox (`agy models`, `codex login status`)'
# O15: the lead-only notes are in sandbox-environment-lead.md and absent from sandbox-environment.md; the rest stays in the latter.
kall=$(tr -s ' \n' ' ' < "$kroot/sandbox-environment.md")
kleadfile=$(tr -s ' \n' ' ' < "$kroot/sandbox-environment-lead.md")
for pair in 'delegation notes|ai-delegate <role> <task-file>' 'delegation timeout|timeout of at least 600000 ms' \
            'subagent cache-TTL line|CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL' 'direct agy call note|approved model provider here' \
            'knowledge note|the `knowledge-integrate` skill'; do
    label=${pair%%|*}; needle=${pair#*|}
    assert_contains "knowledge repository: $label is in the lead file" "$kleadfile" "$needle"
    assert_eq "knowledge repository: $label is absent from the all-agents file" "$(printf '%s' "$kall" | grep -c -F -- "$needle")" 0
done
assert_eq "the all-agents file holds its markers once and no lead marker" \
    "$(grep -c -F -e '<!-- BEGIN dev-tools:ai-sandbox-environment -->' -e '<!-- END dev-tools:ai-sandbox-environment -->' "$kroot/sandbox-environment.md") $(grep -c 'environment-lead' "$kroot/sandbox-environment.md")" '2 0'
assert_eq "the lead file holds its markers once and no all-agents marker" \
    "$(grep -c -F -e '<!-- BEGIN dev-tools:ai-sandbox-environment-lead -->' -e '<!-- END dev-tools:ai-sandbox-environment-lead -->' "$kroot/sandbox-environment-lead.md") $(grep -c -F -e 'BEGIN dev-tools:ai-sandbox-environment -->' -e 'END dev-tools:ai-sandbox-environment -->' "$kroot/sandbox-environment-lead.md")" '2 0'
for needle in '`headroom`' '`sg` (ast-grep) and `comby`' 'corepack' '`gitleaks`' '`nano` and `net-tools`' '`./gradlew --offline`' '`sdk` -- SDKMAN' \
              'Networking is bridged' "The sandbox uses the host's timezone" 'Only explicitly passed-through serial ports' 'Double-check what you are doing'; do
    assert_contains "knowledge repository: the all-agents file keeps: $needle" "$kall" "$needle"
done
# O16 (git tokens): the block is host-wide, so what it says about 'gh' depends on the status the sandbox has.
for needle in 'where `sandbox-doctor` shows a `credentials` line' 'reads, creates, edits and comments issues' 'reads pull requests' \
              "A push, a new pull request or a comment on one needs the user's own \`gh\` login" 'A login made by hand takes precedence' \
              'Without that line `gh` is as before'; do
    assert_contains "the environment block on gh: $needle" "$kall" "$needle"
done
# O20: with every feature on (docker, audio, an IDEA directory, SDKMAN, knowledge configured, a 35-character language tag) the two generated blocks stay
# within the pinned SIZE_E and SIZE_E_LEAD of bin/ai/ai-knowledge, the reserves its size budgets subtract.
mkdir -p "$tmp/idea"
# the display notes differ in length (rules.sh DISPLAY_NOTE: xpra is the longest, then wayland, none the shortest): measure
# the block for each of those modes and take the larger; xpra needs stub xpra, Xvfb, xauth, mcookie on PATH (display.sh display_unmet)
mkdir -p "$tmp/xstub"; for b in xpra Xvfb xauth mcookie; do printf '#!/bin/sh\nexit 0\n' > "$tmp/xstub/$b"; chmod +x "$tmp/xstub/$b"; done
mkdir -p "$tmp/xdg"; python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$tmp/xdg/wl-o20"
size_e=$(sed -n 's/^SIZE_E=//p' "$REPO_ROOT/bin/ai/ai-knowledge"); size_el=$(sed -n 's/^SIZE_E_LEAD=//p' "$REPO_ROOT/bin/ai/ai-knowledge")
all_bytes=0; lead_bytes=0; modes_run=""
for mode in none wayland xpra; do
    rm -f "$kroot/sandbox-environment.md" "$kroot/sandbox-environment-lead.md"
    PATH="$tmp/xstub:$PATH" XDG_RUNTIME_DIR="$tmp/xdg" WAYLAND_DISPLAY=wl-o20 IDEA_HOST_DIR="$tmp/idea" bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=$mode --with-docker --audio --memory=16 --language=aaaaaaaaaabbbbbbbbbbccccccccccddddd --no-start "$proj" >"$tmp/out.full.$mode" 2>&1 || true
    [ -f "$kroot/sandbox-environment.md" ] || continue
    modes_run="$modes_run $mode"
    a=$(wc -c < "$kroot/sandbox-environment.md" | tr -d ' '); l=$(wc -c < "$kroot/sandbox-environment-lead.md" | tr -d ' ')
    [ "$a" -le "$all_bytes" ] || all_bytes=$a
    [ "$l" -le "$lead_bytes" ] || lead_bytes=$l
done
assert_eq "O20: all three display modes produced the blocks" "$modes_run" " none wayland xpra"
assert_contains "O20: the full-feature run wrote the language line" "$(cat "$kroot/sandbox-environment.md")" "The user's language is aaaaaaaaaabbbbbbbbbbccccccccccddddd (from the host locale or create-ai-sandbox.sh --language)."
assert_contains "O20: the full-feature run wrote the docker note" "$(cat "$kroot/sandbox-environment.md")" 'Docker'
assert_eq "O20: the all-agents block is at most SIZE_E ($all_bytes of $size_e)" "$([ "$all_bytes" -le "$size_e" ] && echo yes)" yes
assert_eq "O20: the lead block is at most SIZE_E_LEAD ($lead_bytes of $size_el)" "$([ "$lead_bytes" -le "$size_el" ] && echo yes)" yes
rm -f "$kroot/config"
assert_eq "notes no longer claim agy fetches URLs" "$(printf '%s' "$brain" | tr -s ' \n' ' ' | grep -c 'may fetch URLs')" 0
assert_contains "task-trailer-check is installed in the image" "$df" 'COPY task-trailer-check /usr/local/bin/task-trailer-check'
assert_contains "and made executable" "$df" '/usr/local/bin/task-trailer-check \'
assert_file     "task-trailer-check is in the build context" "$build/task-trailer-check"
assert_eq "task-trailer-check is not a host entry point" "$(awk '$1 == "entry" {print $2}' "$REPO_ROOT/bin/ai/MANIFEST" | grep -c 'task-trailer-check')" 0
assert_eq "task-trailer-check is an image file of the manifest" "$(awk '$1 == "image" && $2 == "bin/ai/image/task-trailer-check"' "$REPO_ROOT/bin/ai/MANIFEST" | wc -l | tr -d ' ')" 1
assert_contains "ai-delegate is installed in the image" "$df" 'COPY ai-delegate       /usr/local/bin/ai-delegate'
assert_no_file  "ai-delegate is not a host helper (it runs in the image only)"  "$AI_SANDBOX_ROOT/bin/ai-delegate"
assert_contains "notes mention net-tools"           "$brain" '`net-tools`'

# --- entrypoint merges read_url(*) into the sandbox's own agy settings -----
ep="$build/entrypoint.sh"
merge="$tmp/merge.py"
sed -n "/^python3 - .*antigravity-cli\/settings.json/,/^PYEOF/p" "$ep" | sed '1d;$d' > "$merge"
assert_contains "entrypoint carries the merge" "$(cat "$ep")" 'read_url(*)'
mh="$tmp/merge-home"; mkdir -p "$mh/.gemini/antigravity-cli"
sf="$mh/.gemini/antigravity-cli/settings.json"
printf '{"colorScheme":"x","permissions":{"allow":["a"],"deny":["d"]}}' > "$sf"; chmod 0640 "$sf"
HOME="$mh" python3 "$merge" "$sf"
assert_eq "rules merged, other keys kept" \
    "$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));a=d["permissions"]["allow"];print(d["colorScheme"],a[:2],a[-2],a[-1],len(a),d["permissions"]["deny"])' "$sf")" "x ['a', 'read_url(*)'] read_file($mh/knowledge) read_file($mh/.gemini/agents) 30 ['d']"
assert_eq "knowledge dir is readable outside the workspace" "$(grep -c -F "read_file($mh/knowledge)\"" "$sf")" '1'
assert_eq "the role directory is readable outside the workspace" "$(grep -c -F "read_file($mh/.gemini/agents)\"" "$sf")" '1'
assert_eq "exactly the two read_file grants" "$(python3 -c 'import json,sys;print(sorted(g for g in json.load(open(sys.argv[1]))["permissions"]["allow"] if g.startswith("read_file(")))' "$sf")" "['read_file($mh/.gemini/agents)', 'read_file($mh/knowledge)']"
assert_eq "no write grant" "$(grep -c 'write_file' "$sf")" '0'
assert_contains "ls is granted" "$(cat "$sf")" 'command(ls)'
assert_eq "no write-capable tool is granted" "$(grep -c -E 'command\\((sed|awk|tee|xargs|git|rm|mv|cp|bash|sh|python3?)\\)' "$sf")" '0'
assert_eq "mode kept" "$(stat -c %a "$sf")" '640'
HOME="$mh" python3 "$merge" "$sf"
assert_eq "merge is idempotent" "$(grep -c 'read_url' "$sf")" '1'
assert_eq "read_file grants are idempotent" "$(grep -c 'read_file' "$sf")" '2'
python3 - "$sf" "$mh" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
d["permissions"]["allow"].remove("read_file(%s/.gemini/agents)" % sys.argv[2])
json.dump(d, open(sys.argv[1], "w"))
PYEOF
assert_eq "a 29-entry file loses nothing" "$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["permissions"]["allow"]))' "$sf")" '29'
HOME="$mh" python3 "$merge" "$sf"
assert_eq "a file with today's entries gains exactly the role directory grant" "$(python3 -c 'import json,sys;a=json.load(open(sys.argv[1]))["permissions"]["allow"];print(len(a),a[-1])' "$sf")" "30 read_file($mh/.gemini/agents)"
printf '{"colorScheme":"x"}' > "$sf"; python3 "$merge" "$sf"
assert_contains "allow list created when absent" "$(cat "$sf")" 'read_url(*)'
printf 'not json' > "$sf"; python3 "$merge" "$sf" 2>/dev/null
assert_eq "unparsable file left alone" "$(cat "$sf")" 'not json'
rm -f "$sf"; python3 "$merge" "$sf" 2>/dev/null
assert_no_file "missing file is never created" "$sf"
assert_contains "failure cannot fail the start" "$(cat "$ep")" "|| true"

# --- ~/.local/share and ~/.local/bin exist, user-owned, before the JetBrains mount
# Searched only in the mkdir that the recursive chown of the home directory follows.
home_mkdir=$(printf '%s\n' "$df" | sed -n '/mkdir -p "${USER_HOME}\/.config"/,/chown -R "${USER_ID}:${GROUP_ID}" "${USER_HOME}"/p')
assert_contains "image creates ~/.local/share owned by the user" "$home_mkdir" '"${USER_HOME}/.local/share"'
assert_contains "image creates ~/.local/bin owned by the user"   "$home_mkdir" '"${USER_HOME}/.local/bin"'

# --- entrypoint defaults Claude Code's compaction off, without overriding a choice
cmerge="$tmp/cmerge.py"
sed -n "/^python3 - .*\.claude\/settings.json/,/^PYEOF/p" "$ep" | sed '1d;$d' > "$cmerge"
cs="$tmp/claude-settings.json"
rm -f "$cs"; python3 "$cmerge" "$cs"
assert_eq "absent file: both compaction keys set false" "$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d["idleCompaction"],d["autoCompactEnabled"])' "$cs")" "False False"
printf '{"theme":"x","autoCompactEnabled":true}' > "$cs"; python3 "$cmerge" "$cs"
assert_eq "a user's choice is kept, the other key defaulted, others untouched" "$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d["theme"],d["idleCompaction"],d["autoCompactEnabled"])' "$cs")" "x False True"
printf 'not json' > "$cs"; python3 "$cmerge" "$cs" 2>/dev/null
assert_eq "unparsable file left alone" "$(cat "$cs")" 'not json'
printf '{"theme":"x"}' > "$cs"; chmod 0640 "$cs"; python3 "$cmerge" "$cs"
assert_eq "the merge keeps the file's mode" "$(stat -c %a "$cs")" '640'
assert_no_file "the merge leaves no temporary file" "$cs.tmp"
assert_contains "compaction merge cannot fail the start" "$(grep '^python3 - .*\.claude/settings.json' "$ep")" "|| true"

rm -rf "$tmp"
finish
