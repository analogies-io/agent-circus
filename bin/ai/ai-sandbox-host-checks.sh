# Host-only checks of the host's own state (C-DOCTOR), sourced by ai-sandbox-doctor and, from T07,
# by the install's finish. Outside the MANIFEST kind 'generation' on purpose: nothing here is read by
# create, so editing it marks no sandbox outdated (a test hashes the tree with this file changed).
# Needs ai-sandbox-lib.sh sourced first. Changes nothing, makes no network call, asks docker only
# 'info', 'ps', 'image inspect' and the client-side 'compose version' / 'buildx version'.
#
# The table: one row per check, "<number>|<name>|<function>|<what triggers it>". A check function
# prints one line per result, tab separated: "finding<TAB><what><TAB><the one command that fixes it>",
# "info<TAB><text>" or "ok<TAB><text>"; nothing printed is an ok. The order of the rows is the order
# of the output. B1H adds its optional rows here, B1K completes check 5's integrator wording.

AI_SANDBOX_HOST_CHECKS=(
    "1|Install|ai_sandbox_hostcheck_install|C-INSTALL: current, the anchors, the bin link, the bashrc block"
    "2|Prerequisites|ai_sandbox_hostcheck_prerequisites|project_prerequisites (the lib): git, docker, compose, buildx, rsync, python3"
    "3|Memory budget|ai_sandbox_hostcheck_budget|the budget refusal: unset or invalid"
    "4|Host files|ai_sandbox_hostcheck_hostfiles|a root-owned ~/.claude or ~/.gemini; the Claude Code settings entries"
    "5|Shared knowledge|ai_sandbox_hostcheck_knowledge|the render, the agy placement, the integrator record"
    "6|Sandboxes|ai_sandbox_hostcheck_sandboxes|stale, outdated and orphaned sandboxes"
)

# Output helpers: one place for the line shapes the runner parses.
ai_sandbox_hc_finding() { printf 'finding\t%s\t%s\n' "$1" "$2"; }   # <what> <fix command>
ai_sandbox_hc_info() { printf 'info\t%s\n' "$1"; }

# The directory the toolchain writes, or its deepest existing ancestor, must be the user's and writable.
# Prints the path that is not, nothing when it is fine.
ai_sandbox_hc_unusable_dir() {   # <path>
    local p=$1
    while [ ! -e "$p" ] && [ "$p" != / ] && [ "$p" != "$HOME" ]; do p=$(dirname -- "$p"); done
    { [ -O "$p" ] && [ -w "$p" ]; } || printf '%s\n' "$p"
}

ai_sandbox_hostcheck_install() {
    local cur target link want="installed/current/bin/ai" bashrc="$HOME/.bashrc"
    cur="$AI_SANDBOX_INSTALLED/current"
    if [ ! -L "$cur" ]; then
        ai_sandbox_hc_finding "no revision is installed ($cur does not exist)" "ai-sandbox-install"
    else
        target=$(readlink "$cur")
        if [ ! -d "$AI_SANDBOX_INSTALLED/$target" ]; then
            ai_sandbox_hc_finding "installed/current names $target, which does not exist" "ai-sandbox-install"
        elif [ ! -f "$AI_SANDBOX_INSTALLED/$target/bin/ai/ai-sandbox-install" ]; then
            ai_sandbox_hc_finding "the installed revision has no bin/ai/ai-sandbox-install, so no installer is on PATH" \
                "git clone <url> <a directory outside every project directory>, then <that directory>/bin/ai/ai-sandbox-install"
        elif [ ! -d "$AI_SANDBOX_INSTALLED/$target/tools" ]; then
            ai_sandbox_hc_finding "the installed revision has no tools directory (create refuses without it)" "ai-sandbox-install"
        fi
    fi
    link="$AI_SANDBOX_ROOT/bin"
    if [ "$(readlink "$link" 2>/dev/null)" != "$want" ]; then
        ai_sandbox_hc_finding "$link does not link to $want" "ai-sandbox-install"
    fi
    if ! grep -qF -- "$AI_SANDBOX_BASHRC_BEGIN" "$bashrc" 2>/dev/null; then
        ai_sandbox_hc_finding "the ai-sandbox block is not in $bashrc" "ai-sandbox-install"
    fi
    case ":$PATH:" in
        *":$AI_SANDBOX_ROOT/bin:"*|*":$HOME/.ai-sandbox/bin:"*) ;;
        *) ai_sandbox_hc_info "this shell's PATH has no $AI_SANDBOX_ROOT/bin: open a new shell" ;;
    esac
}

ai_sandbox_hostcheck_prerequisites() {
    local what fix
    while IFS='|' read -r what fix; do
        [ -n "$what" ] || continue
        ai_sandbox_hc_finding "$what" "$fix"
    done < <(ai_sandbox_prerequisite_findings)
}

ai_sandbox_hostcheck_budget() {
    ai_sandbox_memory_budget_gb >/dev/null 2>&1 \
        || ai_sandbox_hc_finding "the memory budget is not set to a whole number of GB in $AI_SANDBOX_CONFIG" "ai-sandbox-install"
}

ai_sandbox_hostcheck_hostfiles() {
    local d bad settings="$HOME/.claude/settings.json" hook out
    local -a dirs=("$HOME/.claude" "$HOME/.gemini")
    ai_knowledge_configured && dirs+=("$HOME/.claude/agents" "$HOME/.gemini/config" "$HOME/.gemini/config/skills" "$HOME/.agents/skills")
    for d in "${dirs[@]}"; do
        bad=$(ai_sandbox_hc_unusable_dir "$d")
        [ -z "$bad" ] || ai_sandbox_hc_finding "$bad is not yours or not writable (the toolchain writes $d)" \
            "sudo chown -R \"\$USER\": $bad, then ai-sandbox-install"
    done
    if [ ! -f "$settings" ]; then
        ai_sandbox_hc_finding "$settings does not exist (no statusLine, no SessionStart lead-rules-hook)" "ai-sandbox-install"
    else
        out=$(python3 -I - "$settings" <<'PYEOF'
import json, sys
SUFFIX = "/.ai-sandbox/bin/lead-rules-hook"
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    if not isinstance(d, dict): raise ValueError("the top level is not an object")
except (ValueError, OSError) as e:
    print("invalid\t%s" % e); sys.exit(0)
sl = d.get("statusLine")
if sl is None: print("missing\tstatusLine")
elif sl != {"type": "command", "command": "~/.ai-sandbox/bin/context-statusline", "refreshInterval": 10}:
    print("otherstatus")
h = d.get("hooks")
ss = h.get("SessionStart") if isinstance(h, dict) else None
ok = isinstance(ss, list) and any(isinstance(e, dict) and isinstance(e.get("hooks"), list)
    and any(isinstance(x, dict) and isinstance(x.get("command"), str) and x["command"].endswith(SUFFIX) for x in e["hooks"]) for e in ss)
if not ok: print("missing\tSessionStart lead-rules-hook")
PYEOF
        ) || out="invalid	python3 could not read it"
        while IFS=$'\t' read -r kind rest; do
            case $kind in
                invalid) ai_sandbox_hc_finding "$settings is not valid JSON ($rest); the installer leaves it untouched" "fix $settings by hand, then ai-sandbox-install" ;;
                missing) ai_sandbox_hc_finding "$settings has no $rest entry" "ai-sandbox-install" ;;
                otherstatus) ai_sandbox_hc_info "$settings has a statusLine of your own; the installer keeps it" ;;
            esac
        done <<<"$out"
    fi
    hook="$AI_SANDBOX_ROOT/bin/lead-rules-hook"
    if [ -x "$hook" ]; then
        "$hook" </dev/null >/dev/null 2>&1 || ai_sandbox_hc_finding "the SessionStart hook program $hook does not exit 0" "ai-sandbox-install"
    else
        ai_sandbox_hc_finding "the SessionStart hook program $hook is not there or not executable" "ai-sandbox-install"
    fi
}

ai_sandbox_hostcheck_knowledge() {
    local render="$AI_KNOWLEDGE_RENDER" rec="$AI_KNOWLEDGE_ROOT/agy-config-skills.placed" dest="$HOME/.gemini/config/skills"
    local f name line readme existing mine integrator bad chown=""
    local -A recorded=()
    if ! ai_knowledge_configured; then
        ai_sandbox_hc_info "shared knowledge is not configured (optional)"
        return 0
    fi
    [ -d "$AI_KNOWLEDGE_ROOT/main" ] || ai_sandbox_hc_finding "the knowledge checkout $AI_KNOWLEDGE_ROOT/main is missing" "ai-sandbox-install"
    [ -d "$render" ] || { ai_sandbox_hc_finding "the knowledge render $render is missing" "ai-sandbox-install"; return 0; }
    bad=$(ai_sandbox_hc_unusable_dir "$dest")
    [ -z "$bad" ] || chown="sudo chown -R \"\$USER\": $bad, then "
    if [ -f "$rec" ]; then
        while IFS= read -r line || [ -n "$line" ]; do recorded[$line]=1; done < "$rec"
    fi
    for f in "$render"/skills/*/; do
        [ -d "$f" ] || continue
        name=$(basename "$f")
        [[ $name =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]] || continue
        if [ ! -e "$dest/$name" ] && [ ! -L "$dest/$name" ]; then
            ai_sandbox_hc_finding "the skill $name is rendered but not placed for agy ($dest/$name is missing)" "${chown}ai-sandbox-install"
        elif [ -z "${recorded[$name]:-}" ]; then
            ai_sandbox_hc_info "$dest/$name is yours (not placed by the render); left as it is"
        elif [ -L "$dest/$name" ] || ! diff -r -q -- "$f" "$dest/$name" >/dev/null 2>&1; then
            ai_sandbox_hc_finding "the placed skill $dest/$name differs from the render" "${chown}ai-sandbox-install"
        fi
    done
    integrator=$(sed -n 's/^INTEGRATOR=//p' "$AI_KNOWLEDGE_CONFIG" | head -1)
    if [ -n "$integrator" ]; then
        if [ ! -d "$integrator" ]; then
            ai_sandbox_hc_info "INTEGRATOR= names $integrator, which is gone; change or clear the INTEGRATOR= line in $AI_KNOWLEDGE_CONFIG"
        fi
        readme=$(ai_sandbox_host_git "$AI_KNOWLEDGE_ROOT/main" show refs/remotes/origin/main:README.md 2>/dev/null || true)
        existing=$(printf '%s\n' "$readme" | sed -n 's/^<!-- ai-knowledge integrator: \(.*\) -->$/\1/p' | head -1)
        mine="$(hostname):$integrator"
        if [ -n "$existing" ] && [ "$existing" != "$mine" ]; then
            ai_sandbox_hc_info "the repository's record (as last fetched) names the integrator $existing; this host's config names $mine"
        fi
    fi
}

ai_sandbox_hostcheck_sandboxes() {
    local d project name state why running="" docker_ok=no n=0
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        docker_ok=yes
        running=$(docker ps --format '{{.Names}}' 2>/dev/null || true)
    fi
    for d in "$AI_SANDBOX_ROOT"/*-agent; do
        [ -f "$d/docker-compose.yml" ] || continue
        n=$((n + 1))
        name=$(basename "$d")
        project=$(ai_sandbox_env_value "$d" SANDBOX_PROJECT_DIR)
        [ -n "$project" ] || { [ -f "$d/project-path" ] && project=$(head -1 "$d/project-path"); }
        if [ "$docker_ok" = no ]; then state=unknown
        elif printf '%s\n' "$running" | grep -qxF -- "$name"; then state=running; else state=stopped; fi
        if [ -n "$project" ] && [ ! -d "$project" ]; then
            ai_sandbox_hc_info "$name ($state): its project $project is gone (it blocks nothing)"
            continue
        fi
        why=$(ai_sandbox_stale_reason "$d")
        if [ -n "$why" ]; then
            ai_sandbox_hc_finding "$name ($state) is $why" "$(ai_sandbox_recreate_command "$d")"
            continue
        fi
        why=$(ai_sandbox_outdated_reason "$d")
        if [ -n "$why" ]; then
            ai_sandbox_hc_info "$name ($state) is $why; re-create all with create-ai-sandbox.sh --outdated"
        else
            ai_sandbox_hc_info "$name ($state): current"
        fi
    done
    [ "$n" -gt 0 ] || ai_sandbox_hc_info "no sandbox yet: create one with create-ai-sandbox.sh <project dir>"
}

# Runs the rows named in "$@" (numbers; none = all) and prints the report: one line per check with its
# status, its findings and info lines indented below it. Sets AI_SANDBOX_HOST_FINDINGS to the number of
# findings, so run it in the current shell, not inside $(...). Text that came from a sandbox directory is the caller's to pass through ai_sandbox_display_clean.
ai_sandbox_host_checks_report() {   # [check number...]
    local row num name fn trigger line kind what fix status want
    local -a lines
    AI_SANDBOX_HOST_FINDINGS=0
    for row in "${AI_SANDBOX_HOST_CHECKS[@]}"; do
        IFS='|' read -r num name fn trigger <<<"$row"
        if [ $# -gt 0 ]; then
            want=no; for status in "$@"; do [ "$status" != "$num" ] || want=yes; done
            [ "$want" = yes ] || continue
        fi
        mapfile -t lines < <("$fn")
        status=ok
        for line in "${lines[@]}"; do
            case $line in finding$'\t'*) status=FINDING; AI_SANDBOX_HOST_FINDINGS=$((AI_SANDBOX_HOST_FINDINGS + 1)) ;; info$'\t'*) [ "$status" = ok ] && status=info ;; esac
        done
        printf '%s. %s: %s\n' "$num" "$name" "$status"
        for line in "${lines[@]}"; do
            IFS=$'\t' read -r kind what fix <<<"$line"
            case $kind in
                finding) printf '   finding: %s\n     fix: %s\n' "$what" "$fix" ;;
                info) printf '   info: %s\n' "$what" ;;
            esac
        done
    done
}
