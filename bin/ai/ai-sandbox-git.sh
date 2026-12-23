#!/usr/bin/env bash
# Host side of a sandbox's git hosting: the list of its repositories (C-REPOS) and the GitHub
# App client (C-TOKEN). Sourced by ai-sandbox-repos after ai-sandbox-lib.sh, never run.
# Outside the MANIFEST kind 'generation' on purpose: create sources none of it, so a change
# here marks no sandbox outdated.

# Host-wide: which GitHub App the host authenticates as. KEY=VALUE lines, read with sed, never
# sourced. Provisional one-app form until P5-Q2 is answered; only the two lookups below read it.
# reads-outside: the user writes ~/.ai-sandbox/git-hosting by hand (PROJECT_MAP.md coupling register).
AI_SANDBOX_GIT_HOSTING="$AI_SANDBOX_ROOT/git-hosting"
# reads-outside: GitHub's REST API (PROJECT_MAP.md coupling register).
AI_SANDBOX_GITHUB_API=https://api.github.com
# A locked keyring may wait for a prompt nobody sees (A13): every lookup has a time limit.
AI_SANDBOX_KEYRING_TIMEOUT=20
AI_SANDBOX_HTTP_TIMEOUT=30
# What a line confirms about its repository's pipelines (C-PIPE). Milestone 1 writes 'issues'.
AI_SANDBOX_PIPELINES_ISSUES=issues
# The project line of a list nobody has written to (C-REPOS).
AI_SANDBOX_REPOS_NONE='project|none||.|'

ai_sandbox_git_hosting_value() {   # <key>; 1 when unset or not a plain word
    local v=""
    [ -f "$AI_SANDBOX_GIT_HOSTING" ] && v=$(sed -n "s/^$1=//p" "$AI_SANDBOX_GIT_HOSTING" | tail -1)
    case $v in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
    printf '%s\n' "$v"
}
# Per owner, so that an app per owner (P5-Q2) changes what these read and not their callers.
ai_sandbox_github_client_id() { ai_sandbox_git_hosting_value GITHUB_APP_CLIENT_ID; }   # <owner>
ai_sandbox_github_app_slug() { ai_sandbox_git_hosting_value GITHUB_APP_SLUG; }         # <owner>

ai_sandbox_valid_slug() {   # <owner>/<repo>
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]] || return 1
    case ${1#*/} in .|..|*.git) return 1 ;; esac
}
# An extra's directory name: one path component, never '.', '..' or an option.
ai_sandbox_valid_repo_dir() { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; }

# GitHub slugs are case-insensitive: every comparison goes through here.
ai_sandbox_slug_key() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# The last two path components of a remote URL in any form (https, ssh://, host:path, path),
# as a comparison key. An ssh host alias is not resolved, so the host is not compared at all.
ai_sandbox_remote_slug_key() {   # <url>
    local u=$1
    while [ "${u%/}" != "$u" ]; do u=${u%/}; done
    u=${u%.git}
    u=$(printf '%s' "$u" | tr ':' '/')
    ai_sandbox_slug_key "$(printf '%s' "$u" | awk -F/ 'NF >= 2 { print $(NF-1) "/" $NF }')"
}

# reads-outside: the user may edit <sandbox dir>/repos by hand (PROJECT_MAP.md coupling register).
ai_sandbox_repos_file() { printf '%s/repos' "$1"; }   # <sandbox dir>

# 0 when <line> is a line of the list: role|service|slug|dir|options.
ai_sandbox_repo_line_ok() {   # <line>
    local role service slug dir options rest
    [[ $1 == *'|'*'|'*'|'*'|'* ]] || return 1
    IFS='|' read -r role service slug dir options rest <<<"$1"
    [ -z "$rest" ] || return 1
    case $options in *'|'*) return 1 ;; esac
    case $role in
        project) [ "$dir" = . ] || return 1 ;;
        extra)   ai_sandbox_valid_repo_dir "$dir" && [ "$service" != none ] || return 1 ;;
        *) return 1 ;;
    esac
    case $service in
        none)             [ -z "$slug" ] ;;
        github|bitbucket) ai_sandbox_valid_slug "$slug" ;;
        *) return 1 ;;
    esac
}

# The list of a sandbox, checked, one line each; an absent file is the empty project. A line it
# cannot read fails the whole list: no token may follow from a guess about the user's file.
ai_sandbox_repos_read() {   # <sandbox dir>
    local f line n=0 projects=0 out=()
    f=$(ai_sandbox_repos_file "$1")
    if [ ! -e "$f" ]; then printf '%s\n' "$AI_SANDBOX_REPOS_NONE"; return 0; fi
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        if ! ai_sandbox_repo_line_ok "$line"; then
            echo "$f: line $n is not a repository line (role|service|slug|dir|options). Correct or delete it." >&2
            return 1
        fi
        [ "${line%%|*}" != project ] || projects=$((projects + 1))
        out+=("$line")
    done < "$f"
    if [ "$projects" -ne 1 ]; then
        echo "$f: it must hold exactly one project line, not $projects." >&2
        return 1
    fi
    printf '%s\n' "${out[@]}"
}

# Replaces the list in one step, mode 0600.
ai_sandbox_repos_write() {   # <sandbox dir> <line>...
    local f tmp
    f=$(ai_sandbox_repos_file "$1"); shift
    tmp=$(mktemp "$f.XXXXXX") || return 1
    printf '%s\n' "$@" > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

ai_sandbox_repo_option() {   # <options> <key>: its value, empty when absent
    printf '%s' "$1" | tr ',' '\n' | sed -n "s/^$2=//p" | tail -1
}

# --- the GitHub App --------------------------------------------------------------------------
# The key and the assertion stay in this process and in pipes: never in a file, never in an
# argument of a program.

ai_sandbox_b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# What to look at when GitHub refuses the app: the two things the user set up by hand.
ai_sandbox_github_credentials_hint() {
    printf '%s' "check GITHUB_APP_CLIENT_ID in $AI_SANDBOX_GIT_HOSTING and the app's key in the keyring (service=ai-sandbox kind=github-app-key app=<client id>)"
}

# The app's assertion (RS256, inside GitHub's ten minutes). 3: the keyring gives no usable key.
# reads-outside: the keyring item the user stores with secret-tool (PROJECT_MAP.md coupling register).
ai_sandbox_github_assertion() {   # <client id>
    local key now head claims sig
    key=$(timeout "$AI_SANDBOX_KEYRING_TIMEOUT" secret-tool lookup service ai-sandbox kind github-app-key app "$1") || return 3
    [ -n "$key" ] || return 3
    now=$(date +%s)
    head=$(printf '{"alg":"RS256","typ":"JWT"}' | ai_sandbox_b64url)
    # a minute back for a clock that runs ahead of GitHub's
    claims=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$1" | ai_sandbox_b64url)
    sig=$(printf '%s.%s' "$head" "$claims" | openssl dgst -sha256 -sign <(printf '%s\n' "$key") -binary 2>/dev/null | ai_sandbox_b64url) || return 3
    [ -n "$sig" ] || return 3
    printf '%s.%s.%s' "$head" "$claims" "$sig"
}

# One call as the app: prints the body, then the HTTP status on a line of its own.
# 2: GitHub could not be reached. -q keeps the user's ~/.curlrc out of an authenticated call.
ai_sandbox_github_call() {   # <assertion> <method> <path> [<json body>]
    curl -q -sS --max-time "$AI_SANDBOX_HTTP_TIMEOUT" -X "$2" \
        -K <(printf 'header = "Authorization: Bearer %s"\n' "$1") \
        -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
        ${4:+--data "$4"} -w '\n%{http_code}' "$AI_SANDBOX_GITHUB_API$3" || return 2
}

# The id of the app's installation that covers <owner>/<repo>.
# 0 printed; 1 not installed there, or no such repository; 2 GitHub gave no answer;
# 3 keyring; 4 no app configured; 5 GitHub refuses the app's credentials.
ai_sandbox_github_installation() {   # <slug>
    local client jwt out id
    client=$(ai_sandbox_github_client_id "${1%/*}") || return 4
    jwt=$(ai_sandbox_github_assertion "$client") || return 3
    out=$(ai_sandbox_github_call "$jwt" GET "/repos/$1/installation") || return 2
    case ${out##*$'\n'} in
        200) id=$(printf '%s' "${out%$'\n'*}" | python3 -I -c 'import json,sys; print(int(json.load(sys.stdin)["id"]))' 2>/dev/null) || return 2
             printf '%s\n' "$id" ;;
        404) return 1 ;;
        401|403) return 5 ;;
        *)   return 2 ;;
    esac
}
