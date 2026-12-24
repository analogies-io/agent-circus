# Host-only checks of the host's own state (C-DOCTOR), sourced by ai-sandbox-doctor and by the install's
# finish (ai-sandbox-finish.sh). Outside the MANIFEST kind 'generation' on purpose: nothing here is read by
# create, so editing it marks no sandbox outdated (a test hashes the tree with this file changed).
# Needs ai-sandbox-lib.sh sourced first. Changes nothing, makes no network call, asks docker only
# 'info', 'ps -a' (also with -s), 'inspect -f', 'image inspect' and the client-side 'compose version' /
# 'buildx version'. The sandbox check prints one line per sandbox: running or stopped, configuration (current,
# outdated, stale, unstamped, or its project gone or unavailable), image (current, older, no container), memory,
# what is switched on, container size, last start; "unknown" where docker or the directory cannot say.
#
# The table: one row per check, "<number>|<name>|<function>|<what triggers it>". A check function
# prints one line per result, tab separated: "finding<TAB><what><TAB><the one command that fixes it>",
# "info<TAB><text>" or "ok<TAB><text>"; nothing printed is an ok. The order of the rows is the order
# of the output. B1H adds its optional rows here, B1K completes check 5's integrator wording.

. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/ai-sandbox-housekeeping.sh"   # check 6: project and container state

AI_SANDBOX_HOST_CHECKS=(
    "1|Install|ai_sandbox_hostcheck_install|C-INSTALL: current, the anchors, the bin link, the bashrc block"
    "2|Prerequisites|ai_sandbox_hostcheck_prerequisites|project_prerequisites (the lib): git, docker, compose, buildx, rsync, python3; with git hosting also secret-tool, openssl, curl"
    "3|Memory budget|ai_sandbox_hostcheck_budget|the budget refusal: unset or invalid"
    "4|Host files|ai_sandbox_hostcheck_hostfiles|a root-owned ~/.claude or ~/.gemini; the Claude Code settings entries"
    "5|Shared knowledge|ai_sandbox_hostcheck_knowledge|the render, the agy placement, the integrator record"
    "6|Sandboxes|ai_sandbox_hostcheck_sandboxes|stale, outdated and orphaned sandboxes, older images"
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
    local cur target link want=$AI_SANDBOX_BIN_TARGET bashrc="$HOME/.bashrc" origin=""
    cur="$AI_SANDBOX_INSTALLED/current"
    if [ ! -L "$cur" ]; then
        ai_sandbox_hc_finding "no revision is installed ($cur does not exist)" "ai-sandbox-install"
    else
        target=$(readlink "$cur")
        if [ ! -d "$AI_SANDBOX_INSTALLED/$target" ]; then
            ai_sandbox_hc_finding "installed/current names $target, which does not exist" "ai-sandbox-install"
        elif ! ai_sandbox_rev_installed "$AI_SANDBOX_INSTALLED/$target"; then
            # The lib decides whether the revision is damaged (the installer reads the same test); the anchors
            # only choose the words and the fix.
            if [ ! -f "$AI_SANDBOX_INSTALLED/$target/bin/ai/ai-sandbox-install" ]; then
                # The origin src.git stores is the one the installer validated; a local read, no network.
                origin=$(ai_sandbox_host_git "$AI_SANDBOX_INSTALLED/src.git" config --get remote.origin.url 2>/dev/null || true)
                case $(ai_sandbox_origin_url_kind "$origin") in https|ssh) ;; *) origin="<url>" ;; esac
                ai_sandbox_hc_finding "the installed revision has no bin/ai/ai-sandbox-install, so no installer is on PATH" \
                    "git clone $origin <a directory outside every project directory>, then <that directory>/bin/ai/ai-sandbox-install"
            else
                ai_sandbox_hc_finding "the installed revision has no tools directory (create refuses without it)" "ai-sandbox-install"
            fi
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
    ai_sandbox_hc_uses_git_hosting || return 0
    local cmd pkg
    for cmd in secret-tool openssl curl; do
        command -v "$cmd" >/dev/null 2>&1 && continue
        pkg=$cmd; [ "$cmd" != secret-tool ] || pkg=libsecret-tools
        if command -v apt-get >/dev/null 2>&1; then fix="sudo apt install $pkg"
        else fix="install $pkg with your package manager"; fi
        ai_sandbox_hc_finding "'$cmd' is not installed (a sandbox's git tokens need it)" "$fix"
    done
}

# The host-only programs are asked for only where they would be used (the repository is public):
# git-hosting exists, or a sandbox's list names a service.
ai_sandbox_hc_uses_git_hosting() {
    local d
    [ -e "$AI_SANDBOX_GIT_HOSTING" ] && return 0
    while IFS=$'\t' read -r -u3 d _; do
        grep -qE '^[^|]*\|(github|bitbucket)\|' "$(ai_sandbox_repos_file "$d")" 2>/dev/null && return 0
    done 3< <(ai_sandbox_list)
    return 1
}

ai_sandbox_hostcheck_budget() {
    ai_sandbox_memory_budget_gb >/dev/null 2>&1 \
        || ai_sandbox_hc_finding "the memory budget is not set to a whole number of GB in $AI_SANDBOX_CONFIG" "ai-sandbox-install"
}

# The Claude Code settings file alone: check 4's settings part, which the install's legacy path (an installed
# revision with no doctor) also runs.
ai_sandbox_hostcheck_settings() {
    local settings="$HOME/.claude/settings.json" out kind rest
    if [ ! -f "$settings" ]; then
        ai_sandbox_hc_finding "$settings does not exist (no statusLine, no SessionStart lead-rules-hook, no Stop or UserPromptSubmit idle-handover)" "ai-sandbox-install"
    else
        # The predicate is the writer's (ai_sandbox_claude_settings_rule_py): a shape it keeps is fixed by hand.
        if ! command -v python3 >/dev/null 2>&1; then out="unchecked"   # check 2 reports the missing python3
        elif out=$(python3 -I -c "$(ai_sandbox_claude_settings_rule_py)
import sys
path = sys.argv[1]
try:
    data = settings_load(path)
except (ValueError, OSError) as e:
    print('invalid\t%s' % e); sys.exit(0)
status, states = settings_state(data)
if status == 'missing': print('missing\tstatusLine')
elif status == 'other': print('otherstatus')
shown = set()
for event, state in states.items():
    if state == 'missing': print('missing\t%s %s' % (event, HOOKS[event][0]))
    elif state != 'present' and (state == 'bad-list' or state not in shown):   # bad-hooks is one finding, not three
        shown.add(state); print('badshape\t%s (%s)' % (state, event))" "$settings" 2>/dev/null); then :
        else out="crashed"; fi
        while IFS=$'\t' read -r kind rest; do
            case $kind in
                invalid) ai_sandbox_hc_finding "$settings is not valid JSON ($rest); the installer leaves it untouched" "fix $settings by hand, then ai-sandbox-install" ;;
                missing) ai_sandbox_hc_finding "$settings has no $rest entry" "ai-sandbox-install" ;;
                badshape) ai_sandbox_hc_finding "$settings has a $rest shape the installer keeps (it adds no hook entry to it)" "fix $settings by hand, then ai-sandbox-install" ;;
                crashed) ai_sandbox_hc_finding "the settings check could not read $settings (the program failed)" "fix $settings by hand, then ai-sandbox-install" ;;
                unchecked) ai_sandbox_hc_info "$settings could not be checked (see check 2 for python3)" ;;
                otherstatus) ai_sandbox_hc_info "$settings has a statusLine of your own; the installer keeps it" ;;
            esac
        done <<<"$out"
    fi
}

ai_sandbox_hostcheck_hostfiles() {
    local d bad hook
    local -a dirs=("$HOME/.claude" "$HOME/.gemini")
    ai_knowledge_configured && dirs+=("$HOME/.claude/agents" "$HOME/.gemini/config" "$HOME/.gemini/config/skills" "$HOME/.agents/skills")
    for d in "${dirs[@]}"; do
        bad=$(ai_sandbox_hc_unusable_dir "$d")
        [ -z "$bad" ] || ai_sandbox_hc_finding "$bad is not yours or not writable (the toolchain writes $d)" \
            "sudo chown -R \"\$USER\": $bad, then ai-sandbox-install"
    done
    ai_sandbox_hostcheck_settings
    hook="$AI_SANDBOX_ROOT/bin/lead-rules-hook"
    if [ -x "$hook" ]; then
        "$hook" </dev/null >/dev/null 2>&1 || ai_sandbox_hc_finding "the SessionStart hook program $hook does not exit 0" "ai-sandbox-install"
    else
        ai_sandbox_hc_finding "the SessionStart hook program $hook is not there or not executable" "ai-sandbox-install"
    fi
    hook="$AI_SANDBOX_ROOT/bin/idle-handover"
    if [ -x "$hook" ]; then
        # empty stdin: the program must end 0 and silent (a hook never blocks the lead), whatever the subcommand
        "$hook" stop </dev/null >/dev/null 2>&1 || ai_sandbox_hc_finding "the Stop and UserPromptSubmit hook program $hook does not exit 0" "ai-sandbox-install"
    else
        ai_sandbox_hc_finding "the Stop and UserPromptSubmit hook program $hook is not there or not executable" "ai-sandbox-install"
    fi
}

ai_sandbox_hostcheck_knowledge() {
    local render="$AI_KNOWLEDGE_RENDER" rec=$AI_KNOWLEDGE_AGY_PLACED dest="$HOME/.gemini/config/skills"
    local f name line existing mine integrator bad chown=""
    local -A recorded=()
    if ! ai_knowledge_configured; then
        ai_sandbox_hc_info "shared knowledge is not configured (optional)"
        return 0
    fi
    [ -d "$AI_KNOWLEDGE_MAIN" ] || ai_sandbox_hc_finding "the knowledge checkout $AI_KNOWLEDGE_MAIN is missing" "ai-sandbox-install"
    [ -d "$render" ] || { ai_sandbox_hc_finding "the knowledge render $render is missing" "ai-sandbox-install"; return 0; }
    bad=$(ai_sandbox_hc_unusable_dir "$dest")
    [ -z "$bad" ] || chown="sudo chown -R \"\$USER\": $bad, then "
    if [ -f "$rec" ]; then
        while IFS= read -r line || [ -n "$line" ]; do recorded[$line]=1; done < "$rec"
    fi
    for f in "$render"/skills/*/; do
        [ -d "$f" ] || continue
        name=$(basename "$f")
        [[ $name =~ $AI_KNOWLEDGE_AGY_SKILL_NAME_RE ]] || continue
        if [ ! -e "$dest/$name" ] && [ ! -L "$dest/$name" ]; then
            ai_sandbox_hc_finding "the skill $name is rendered but not placed for agy ($dest/$name is missing)" "${chown}ai-sandbox-install"
        elif [ -z "${recorded[$name]:-}" ]; then
            ai_sandbox_hc_info "$dest/$name is yours (not placed by the render); left as it is"
        elif [ -L "$dest/$name" ] || ! diff -r -q -- "$f" "$dest/$name" >/dev/null 2>&1; then
            ai_sandbox_hc_finding "the placed skill $dest/$name differs from the render" "${chown}ai-sandbox-install"
        fi
    done
    integrator=$(ai_knowledge_read_config INTEGRATOR)
    if [ -n "$integrator" ]; then
        if [ ! -d "$integrator" ]; then
            ai_sandbox_hc_info "INTEGRATOR= names $integrator, which is gone; change or clear the INTEGRATOR= line in $AI_KNOWLEDGE_CONFIG"
        fi
        existing=$(ai_knowledge_origin_readme "$AI_KNOWLEDGE_MAIN" | ai_knowledge_recorded_integrator)
        mine=$(ai_knowledge_integrator_identity "$integrator")
        if [ -n "$existing" ] && [ "$existing" != "$mine" ]; then
            ai_sandbox_hc_info "the repository's record (as last fetched) names the integrator $existing; this host's config names $mine"
        fi
    fi
}

# What a sandbox has switched on, from its .env and its repository list.
ai_sandbox_hc_switched_on() {   # <sandbox dir>
    local d=$1 v n out=""
    v=$(ai_sandbox_env_value "$d" SANDBOX_DISPLAY_MODE)
    [ -z "$v" ] || [ "$v" = none ] || out+=", display $v"
    [ "$(ai_sandbox_env_value "$d" SANDBOX_WITH_DOCKER)" != 1 ] || out+=", docker"
    case $(ai_sandbox_env_value "$d" SANDBOX_WITH_AUDIO) in 1|2) out+=", audio" ;; esac   # 1: shared by the old default
    v=$(ai_sandbox_knowledge_stamp "$d")
    [ -z "$v" ] || [ "$v" = 0 ] || out+=", knowledge"
    v=$(ai_sandbox_env_value "$d" SANDBOX_HOST_LOGINS)
    if [ "$v" = 1 ]; then out+=", host logins"
    elif [ -z "$v" ] && [ -f "$d/.seeded" ]; then out+=", host logins not recorded"; fi   # it may hold copies
    n=$(grep -cE '^[^|]*\|(github|bitbucket)\|' "$(ai_sandbox_repos_file "$d")" 2>/dev/null) || n=${n:-0}
    [ "${n:-0}" = 0 ] || out+=", git repos $n"
    out=${out#, }
    echo "${out:-nothing}"
}

# <container name>: its last start in local time, "never" or "unknown".
ai_sandbox_hc_last_start() {
    local at
    at=$(docker inspect -f '{{.State.StartedAt}}' "$1" 2>/dev/null) || { echo unknown; return 0; }
    case $at in
        0001-01-01T*) echo never ;;
        ?*) date -d "$at" '+%Y-%m-%d %H:%M' 2>/dev/null || echo unknown ;;
        *) echo unknown ;;
    esac
}

# One line per sandbox: state, configuration, image, memory, what is switched on, container size, last start.
# A stale configuration makes the line a finding; everything else is info.
ai_sandbox_hostcheck_sandboxes() {
    local d project name state why note config image size start line memory sizes="" sizes_known=no docker_ok=no n=0
    local -A csize=()
    if ai_sandbox_docker_answers; then
        docker_ok=yes
        if sizes=$(ai_sandbox_container_sizes); then
            sizes_known=yes
            while IFS=$'\t' read -r name size; do
                [ -z "$name" ] || csize[$name]=$size
            done <<<"$sizes"
        fi
    fi
    while IFS=$'\t' read -r -u3 d _; do
        n=$((n + 1))
        name=$(basename "$d")
        project=$(ai_sandbox_project_dir "$d")
        state=unknown; image=unknown; size=unknown; start=unknown
        [ "$docker_ok" = no ] || state=$(ai_sandbox_container_state "$name")
        case $state in
            none) state=stopped; image="no container"; size=none; start=none ;;
            running|stopped)
                image=$(ai_sandbox_image_state "$d" "$name")
                [ "$sizes_known" = no ] || size=${csize[$name]:-unknown}
                start=$(ai_sandbox_hc_last_start "$name") ;;
        esac
        [ "$image" != none ] || image="no container"
        # a malformed value is the sandbox directory's text: not printed, and no default stated as its size
        memory=$(ai_sandbox_env_value "$d" SANDBOX_MEMORY_GB)
        if [ -z "$memory" ] || ai_sandbox_whole_gb "$memory"; then memory="$(ai_sandbox_memory_gb "$d") GB"
        else memory=unknown; fi
        line="image $image; memory $memory; on: $(ai_sandbox_hc_switched_on "$d"); container $size; last start $start"
        note=""
        case $(ai_sandbox_project_presence "$d") in
            gone)
                if [ "$(ai_sandbox_recorded_paths "$d" | wc -l)" -gt 1 ]; then why=$(ai_sandbox_project_note "$d")
                else why="its project $project is gone"; fi
                ai_sandbox_hc_info "$name ($state): orphaned, $why (it blocks nothing; remove it with ai-sandbox-gc); $line"
                continue ;;
            unavailable)
                ai_sandbox_hc_info "$name ($state): project unavailable: $(ai_sandbox_project_note "$d"); $line"
                continue ;;
            unrecorded) note=" (no recorded project)" ;;
            present)
                [ "$(ai_sandbox_recorded_paths "$d" | wc -l)" -le 1 ] || note=" ($(ai_sandbox_project_note "$d"))" ;;
        esac
        why=$(ai_sandbox_stale_reason "$d")
        if [ -n "$why" ]; then
            ai_sandbox_hc_finding "$name ($state) is $why$note; $line" "$(ai_sandbox_recreate_command "$d")"
            continue
        fi
        why=$(ai_sandbox_outdated_reason "$d")
        config=current
        [ -z "$why" ] || config="$why (re-create all with $AI_SANDBOX_BULK_COMMAND)"
        ai_sandbox_hc_info "$name ($state): $config$note; $line"
    done 3< <(ai_sandbox_list)
    [ "$n" -gt 0 ] || ai_sandbox_hc_info "no sandbox yet: create one with create-ai-sandbox.sh <project dir>"
}

# The rows the install's legacy path runs for an installed revision that has no finish (C-BOOT "Installing
# an older revision"): check 1 and check 4's settings part, the three things that path writes.
AI_SANDBOX_HOST_CHECKS_LEGACY=(
    "1|Install|ai_sandbox_hostcheck_install|the link and the bashrc block"
    "4|Host files (settings)|ai_sandbox_hostcheck_settings|the Claude Code settings entries"
)

# Runs the rows named in "$@" (numbers; none = all) and prints the report.
ai_sandbox_host_checks_report() {   # [check number...]
    local row num want status
    local -a rows=()
    for row in "${AI_SANDBOX_HOST_CHECKS[@]}"; do
        IFS='|' read -r num _ <<<"$row"
        if [ $# -gt 0 ]; then
            want=no; for status in "$@"; do [ "$status" != "$num" ] || want=yes; done
            [ "$want" = yes ] || continue
        fi
        rows+=("$row")
    done
    ai_sandbox_host_checks_print "${rows[@]}"
}

# Prints the report of the rows given: one line per check with its status, its findings and info lines
# indented below it. Sets AI_SANDBOX_HOST_FINDINGS to the number of findings, so run it in the current
# shell, not inside $(...). The text printed has been through ai_sandbox_display_clean (C-DOCTOR's display
# rule), whoever calls it: it holds sandbox project paths and reasons read from sandbox directories.
ai_sandbox_host_checks_print() {   # <row>...
    local row num name fn trigger line kind what fix status out=""
    local -a lines
    AI_SANDBOX_HOST_FINDINGS=0
    for row in "$@"; do
        IFS='|' read -r num name fn trigger <<<"$row"
        mapfile -t lines < <("$fn")
        status=ok
        for line in "${lines[@]}"; do
            case $line in finding$'\t'*) status=FINDING; AI_SANDBOX_HOST_FINDINGS=$((AI_SANDBOX_HOST_FINDINGS + 1)) ;; info$'\t'*) [ "$status" = ok ] && status=info ;; esac
        done
        out+=$(printf '%s. %s: %s' "$num" "$name" "$status")$'\n'
        for line in "${lines[@]}"; do
            IFS=$'\t' read -r kind what fix <<<"$line"
            case $kind in
                finding) out+=$(printf '   finding: %s\n     fix: %s' "$what" "$fix")$'\n' ;;
                info) out+=$(printf '   info: %s' "$what")$'\n' ;;
            esac
        done
    done
    printf '%s' "$out" | ai_sandbox_display_clean
}
