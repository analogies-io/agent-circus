#!/usr/bin/env bash
# Host side of a sandbox's git hosting: the list of its repositories (C-REPOS) and the GitHub
# App client (C-TOKEN). Sourced by ai-sandbox-repos after ai-sandbox-lib.sh, never run.
# Outside the MANIFEST kind 'generation' on purpose: create sources none of it, so a change
# here marks no sandbox outdated.

# AI_SANDBOX_GIT_HOSTING (the lib) holds KEY=VALUE lines, read with sed, never sourced.
# Provisional one-app form until P5-Q2 is answered; only the two lookups below read it.
# reads-outside: GitHub's REST API (PROJECT_MAP.md coupling register).
AI_SANDBOX_GITHUB_API=https://api.github.com
# A locked keyring may wait for a prompt nobody sees (A13): every lookup has a time limit.
AI_SANDBOX_KEYRING_TIMEOUT=20
AI_SANDBOX_HTTP_TIMEOUT=30
# Milestone 1's permission set (C-TOKEN): what every token request names, and the bound every
# response is checked against. None of them lets a token write a ref (A27). 'contents' also lets
# it comment on a commit, so a change here changes what 'add' asks the user (ai-sandbox-repos).
AI_SANDBOX_GITHUB_PERMISSIONS='{"issues":"write","pull_requests":"read","metadata":"read","contents":"read","checks":"read","statuses":"read"}'
AI_SANDBOX_GITHUB_HOST=github.com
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

# C-PIPE: only these two forms confirm a line. Any other value, a hand-edited one too, is none:
# no token, and 'add' asks again. 'confirmed' covers all that 'issues' does.
ai_sandbox_repo_confirmed() {   # <options>
    [[ $(ai_sandbox_repo_option "$1" pipelines) =~ ^(issues|confirmed):[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]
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

# The id of the app's installation that covers <owner>/<repo>; <assertion> when the caller has one.
# 0 printed; 1 not installed there, or no such repository; 2 GitHub gave no answer;
# 3 keyring; 4 no app configured; 5 GitHub refuses the app's credentials.
ai_sandbox_github_installation() {   # <slug> [<assertion>]
    local client jwt=${2:-} out id
    if [ -z "$jwt" ]; then
        client=$(ai_sandbox_github_client_id "${1%/*}") || return 4
        jwt=$(ai_sandbox_github_assertion "$client") || return 3
    fi
    out=$(ai_sandbox_github_call "$jwt" GET "/repos/$1/installation") || return 2
    case ${out##*$'\n'} in
        200) id=$(printf '%s' "${out%$'\n'*}" | python3 -I -c 'import json,sys; print(int(json.load(sys.stdin)["id"]))' 2>/dev/null) || return 2
             printf '%s\n' "$id" ;;
        404) return 1 ;;
        401|403) return 5 ;;
        *)   return 2 ;;
    esac
}

# --- tokens (C-TOKEN) ------------------------------------------------------------------------
# A token lives in this process's memory and in pipes: never in a file, never in an argument.

# The token response against its request, failing closed: the schema requires only 'token' and
# 'expires_at', so a field that is missing shows nothing. Prints the token, the expiry and the
# repositories covered; on failure the cause, and status 1.
# reads-outside: GitHub's installation-token response (PROJECT_MAP.md coupling register).
ai_sandbox_github_token_check() {   # <request body> <owner>; the response on stdin
    python3 -I -c '
import json, re, sys
want, owner = json.loads(sys.argv[1]), sys.argv[2].lower()
def refuse(why):
    print(why)
    sys.exit(1)
def word(x):   # a value of the response, safe for the status file
    return re.sub(r"[^A-Za-z0-9_./-]", "?", str(x))[:100]
try:
    r = json.load(sys.stdin)
    assert isinstance(r, dict)
except Exception:
    refuse("the response is not a JSON object")
token, expires = r.get("token"), r.get("expires_at")
if not (isinstance(token, str) and re.fullmatch(r"[!-~]+", token)):
    refuse("no usable token in the response")
if not (isinstance(expires, str) and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", expires, re.ASCII)):
    refuse("no expires_at in UTC in the response")
perms = r.get("permissions")
if not isinstance(perms, dict):
    refuse("no permissions in the response")
rank = {"read": 1, "write": 2}
for name, level in perms.items():
    asked = rank.get(want["permissions"].get(name), 0)
    if not isinstance(level, str) or not 0 < rank.get(level, 9) <= asked:
        refuse("permission %s:%s is beyond the request" % (word(name), word(level)))
if r.get("repository_selection") != "selected":
    refuse("repository_selection is not selected")
repos = r.get("repositories")
if not (isinstance(repos, list) and repos):
    refuse("no repositories in the response")
asked = {"%s/%s" % (owner, n.lower()) for n in want["repositories"]}
names = []
for repo in repos:
    full = repo.get("full_name") if isinstance(repo, dict) else None
    if not isinstance(full, str) or full.lower() not in asked:
        refuse("repository %s is beyond the request" % word(full))
    names.append(full.lower())
print(token)
print(expires)
print(" ".join(names))
' "$1" "$2"
}

# One installation token. 0: the check's three lines; 1 not installed; 2 no answer; 5 the app's
# credentials refused; 6 the request refused (prints the HTTP status); 7 the response fails the
# check (prints the cause).
ai_sandbox_github_token() {   # <assertion> <installation id> <owner> <request body>
    local out code
    out=$(ai_sandbox_github_call "$1" POST "/app/installations/$2/access_tokens" "$4") || return 2
    code=${out##*$'\n'}
    case $code in
        201) out=$(printf '%s' "${out%$'\n'*}" | ai_sandbox_github_token_check "$4" "$3") \
                 || { printf '%s' "$out"; return 7; }
             printf '%s\n' "$out" ;;
        401|403) return 5 ;;
        404) return 1 ;;
        4*)  printf '%s' "$code"; return 6 ;;
        *)   return 2 ;;
    esac
}

# The record this process last delivered for each owner (lowercase): token, expiry, the
# repositories it covers. Memory only, so a refused or failed refresh can send it until it
# expires, and a process that has delivered nothing sends nothing for that owner.
# Beside it: the repositories that record was asked for, and the owners whose last request failed.
declare -gA AI_SANDBOX_HELD_TOKEN=() AI_SANDBOX_HELD_EXPIRES=() AI_SANDBOX_HELD_REPOS=()
declare -gA AI_SANDBOX_HELD_ASKED=() AI_SANDBOX_FAILED_OWNER=()
ai_sandbox_tokens_forget() {
    AI_SANDBOX_HELD_TOKEN=() AI_SANDBOX_HELD_EXPIRES=() AI_SANDBOX_HELD_REPOS=()
    AI_SANDBOX_HELD_ASKED=() AI_SANDBOX_FAILED_OWNER=()
}
ai_sandbox_tokens_drop() {   # <owner>
    unset "AI_SANDBOX_HELD_TOKEN[$1]" "AI_SANDBOX_HELD_EXPIRES[$1]" "AI_SANDBOX_HELD_REPOS[$1]" \
        "AI_SANDBOX_HELD_ASKED[$1]"
}
# The time a held token must outlive to be left alone.
ai_sandbox_tokens_soon() { date -u -d "+$AI_SANDBOX_REFRESH_MARGIN seconds" +%Y-%m-%dT%H:%M:%SZ; }

ai_sandbox_credential_record() {   # <slug> <token>
    printf 'protocol=https\nhost=%s\npath=%s.git\nusername=x-access-token\npassword=%s\n\n' \
        "$AI_SANDBOX_GITHUB_HOST" "$1" "$2"
}

# One token per owner for the sandbox's confirmed GitHub repositories.
# Sets AI_SANDBOX_TOKEN_STREAM (git-credential records: the whole set the sandbox is to hold)
# and AI_SANDBOX_TOKEN_STATUS (the text of status/credentials, C-STATUS). Call it in the shell
# that keeps the held records, never in a subshell. With AI_SANDBOX_TOKEN_REUSE=1 (a refresher's
# tick) a held record stands, unasked, while its owner's repositories are unchanged, its last
# request did not fail and it is not yet due; every other pass asks for every owner.
# 0 done, whatever GitHub said; 1 the list cannot be read; 3 the keyring gives no key.
ai_sandbox_tokens_issue() {   # <sandbox dir>
    local text line service slug options owner state=ok rc=0 r
    local -a listed=() owners=() causes=()
    local -A confirmed=() missing=() expires=()
    AI_SANDBOX_TOKEN_STREAM=""
    AI_SANDBOX_TOKEN_STATUS=""
    AI_SANDBOX_TOKEN_FAILED=0
    if ! text=$(ai_sandbox_repos_read "$1"); then
        ai_sandbox_tokens_status warn "the repository list cannot be read: run 'ai-sandbox-repos list' on the host"
        return 1
    fi
    while IFS='|' read -r _ service slug _ options; do
        [ "$service" = github ] || continue
        listed+=("$slug")
        if ! ai_sandbox_repo_confirmed "$options"; then
            missing[$slug]=no-pipeline-confirmation
            causes+=("$slug: no pipeline confirmation ('ai-sandbox-repos add' it again)")
            state=$(ai_sandbox_worse_state "$state" warn)
            continue
        fi
        owner=$(ai_sandbox_slug_key "${slug%/*}")
        [ -n "${confirmed[$owner]:-}" ] || owners+=("$owner")
        confirmed[$owner]+="$slug "
    done <<<"$text"

    # an owner that left the list leaves nothing behind
    for owner in "${!AI_SANDBOX_HELD_EXPIRES[@]}" "${!AI_SANDBOX_FAILED_OWNER[@]}"; do
        [ -z "${confirmed[$owner]:-}" ] || continue
        ai_sandbox_tokens_drop "$owner"
        unset "AI_SANDBOX_FAILED_OWNER[$owner]"
    done
    for owner in "${owners[@]}"; do
        ai_sandbox_tokens_owner "$owner" "${confirmed[$owner]}" || rc=3
    done

    for slug in "${listed[@]}"; do
        if [ -n "${expires[$slug]:-}" ]; then r="expires=${expires[$slug]}"
        else r="missing=${missing[$slug]:-not-in-token}"; fi
        AI_SANDBOX_TOKEN_STATUS+="repo=$slug $r"$'\n'
    done
    local count=${#expires[@]} summary=""
    for r in "${causes[@]}"; do summary+="${summary:+; }$r"; done
    if [ -z "$summary" ]; then
        if [ "$count" -eq 0 ]; then summary="no repository needs a token"
        else summary="tokens for $count repositories"; fi
    fi
    ai_sandbox_tokens_status "$state" "$summary" "$AI_SANDBOX_TOKEN_STATUS"
    return "$rc"
}

ai_sandbox_tokens_status() {   # <state> <message> [<repo lines>]
    AI_SANDBOX_TOKEN_STATUS="$(ai_sandbox_status_line1 "$1" "$2")"$'\n'"${3:-}"
}

# 'refused' over 'offline' over 'warn' over 'ok': what the user most needs to act on.
ai_sandbox_worse_state() {   # <state> <state>
    local s
    for s in refused offline warn; do
        if [ "$1" = "$s" ] || [ "$2" = "$s" ]; then printf '%s' "$s"; return; fi
    done
    printf ok
}

# One owner's part of ai_sandbox_tokens_issue, on that function's locals: the request, then the
# new record or the held one. 1 when the keyring gives no key.
ai_sandbox_tokens_owner() {   # <owner> <confirmed slugs>
    local owner=$1 client jwt id out="" body names="" slug first rc=0 why="" reason="" kind=warn
    local -a slugs
    read -r -a slugs <<<"$2"
    first=${slugs[0]}
    for slug in "${slugs[@]}"; do names+="${names:+,}\"${slug#*/}\""; done
    body="{\"repositories\":[$names],\"permissions\":$AI_SANDBOX_GITHUB_PERMISSIONS}"

    if [ "${AI_SANDBOX_TOKEN_REUSE:-0}" -eq 1 ] && [ -z "${AI_SANDBOX_FAILED_OWNER[$owner]:-}" ] \
        && [ "${AI_SANDBOX_HELD_ASKED[$owner]:-}" = "$2" ] \
        && [[ ${AI_SANDBOX_HELD_EXPIRES[$owner]} > $(ai_sandbox_tokens_soon) ]]; then
        :   # the held record stands
    elif ! client=$(ai_sandbox_github_client_id "$owner"); then rc=4
    elif ! jwt=$(ai_sandbox_github_assertion "$client"); then rc=3
    else
        id=$(ai_sandbox_github_installation "$first" "$jwt") || rc=$?
        if [ "$rc" -eq 0 ]; then out=$(ai_sandbox_github_token "$jwt" "$id" "$owner" "$body") || rc=$?; fi
    fi
    case $rc in
        0)  # no output: the held record stood. Else token, expiry, repositories: split by
            # expansion, since a here-string may be a temporary file (bash before 5.1) and the
            # token never goes to disk
            if [ -n "$out" ]; then
                AI_SANDBOX_HELD_TOKEN[$owner]=${out%%$'\n'*}
                out=${out#*$'\n'}
                AI_SANDBOX_HELD_EXPIRES[$owner]=${out%%$'\n'*}
                AI_SANDBOX_HELD_REPOS[$owner]=" ${out#*$'\n'} "
                AI_SANDBOX_HELD_ASKED[$owner]=$2
            fi
            unset "AI_SANDBOX_FAILED_OWNER[$owner]" ;;
        1)  reason=not-installed why="the app is not installed on $first (or on every listed repository of this owner)" kind=refused ;;
        2)  reason=offline why="no usable answer from GitHub" kind=offline ;;
        3)  reason=keyring why="the keyring gives no key for the app" ;;
        4)  reason=no-app why="no GitHub App is configured in $AI_SANDBOX_GIT_HOSTING" ;;
        5)  reason=credentials why="GitHub refused the app's credentials: $(ai_sandbox_github_credentials_hint)" kind=refused ;;
        6)  reason=refused why="GitHub refused the token request (HTTP $out): is the app installed on each of these repositories, with these permissions?" kind=refused ;;
        7)  reason=response why=$out kind=refused ;;
    esac

    if [ "$rc" -ne 0 ]; then
        AI_SANDBOX_TOKEN_FAILED=1
        AI_SANDBOX_FAILED_OWNER[$owner]=1
        state=$(ai_sandbox_worse_state "$state" "$kind")
        causes+=("$owner: $why")
        # the held record, while it lives
        if ! [[ ${AI_SANDBOX_HELD_EXPIRES[$owner]:-} > $(date -u +%Y-%m-%dT%H:%M:%SZ) ]]; then
            ai_sandbox_tokens_drop "$owner"
        fi
    fi

    for slug in "${slugs[@]}"; do
        if [[ ${AI_SANDBOX_HELD_REPOS[$owner]:-} == *" $(ai_sandbox_slug_key "$slug") "* ]]; then
            AI_SANDBOX_TOKEN_STREAM+="$(ai_sandbox_credential_record "$slug" "${AI_SANDBOX_HELD_TOKEN[$owner]}")"$'\n\n'
            expires[$slug]=${AI_SANDBOX_HELD_EXPIRES[$owner]}
        elif [ "$rc" -ne 0 ]; then
            missing[$slug]=$reason
        else
            missing[$slug]=not-in-token
            state=$(ai_sandbox_worse_state "$state" warn)
            causes+=("$slug: not in the token GitHub gave")
        fi
    done
    [ "$rc" -ne 3 ]
}

# --- delivery (C-TOKEN) -----------------------------------------------------------------------
# The stream holds tokens: it travels in variables and pipes only, never in a here-string or a
# here-document.

# reads-outside: the image's program of this name (PROJECT_MAP.md coupling register).
AI_SANDBOX_CREDENTIALS_PROGRAM=/usr/local/bin/sandbox-git-credentials
# The last line of the stream: without it the program takes the stream as cut and installs nothing.
AI_SANDBOX_CREDENTIALS_END=end=ai-sandbox-credentials
# Seconds between the refresher's looks, and how long before a token's expiry it replaces it.
AI_SANDBOX_REFRESH_TICK=${AI_SANDBOX_REFRESH_TICK:-60}
AI_SANDBOX_REFRESH_MARGIN=${AI_SANDBOX_REFRESH_MARGIN:-900}
# Seconds a delivery waits for another one's lock, and that the hand-over may take: a container
# that hangs must not hold up every later delivery, or an entry, without end.
AI_SANDBOX_DELIVERY_LOCK_WAIT=${AI_SANDBOX_DELIVERY_LOCK_WAIT:-60}
AI_SANDBOX_HANDOVER_TIMEOUT=${AI_SANDBOX_HANDOVER_TIMEOUT:-30}

ai_sandbox_status_file() { printf '%s/status/credentials' "$1"; }   # <sandbox dir>

ai_sandbox_repos_has_hosting() {   # <list text>
    local role service rest
    while IFS='|' read -r role service rest; do
        [ "$service" = none ] || return 0
    done <<<"$1"
    return 1
}

# The refusal of a start: 3 when a repository needs a token and the keyring gives no key.
# A list that cannot be read, or no app configured, is not this refusal; the status names both.
ai_sandbox_keyring_check() {   # <sandbox dir>
    local text line service slug options client
    local -a lines
    text=$(ai_sandbox_repos_read "$1" 2>/dev/null) || return 0
    mapfile -t lines <<<"$text"
    for line in "${lines[@]}"; do
        IFS='|' read -r _ service slug _ options <<<"$line"
        [ "$service" = github ] && ai_sandbox_repo_confirmed "$options" || continue
        client=$(ai_sandbox_github_client_id "${slug%/*}") || continue
        ai_sandbox_github_assertion "$client" </dev/null >/dev/null || return 3
    done
}

# Writes status/credentials in one step: <line 1 and the repo lines>. Readable by the sandbox.
# reads-outside: the image's gh (sandbox-gh) reads this file (PROJECT_MAP.md coupling register).
ai_sandbox_status_write() {   # <sandbox dir> <text>
    local f tmp
    f=$(ai_sandbox_status_file "$1")
    mkdir -p "${f%/*}" && tmp=$(mktemp "$f.XXXXXX") || return 1
    printf '%s' "$2" | ai_sandbox_display_clean > "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$f" \
        || { rm -f "$tmp"; return 1; }
}

# The repo lines that stand: they describe the set inside when nothing new was handed over.
ai_sandbox_status_repo_lines() {   # <sandbox dir>
    sed -n '/^repo=/p' "$(ai_sandbox_status_file "$1")" 2>/dev/null || true
}

# One pass: issue, hand the whole set to the running sandbox, write the status. Call it in the
# shell that keeps the held records, never in a subshell. AI_SANDBOX_ISSUED_LIST records the
# list this pass acted on.
# 0 handed over; 1 nothing to do (no list, or not running); 2 the sandbox cannot receive (it must
# be re-created); 3 handed over what there is, the keyring gave no key; 4 nothing handed over.
ai_sandbox_tokens_deliver() {   # <sandbox dir>
    local dir=$1 name rc=0 text lock
    name=$(basename "$dir")
    AI_SANDBOX_TOKEN_FAILED=0
    [ -e "$(ai_sandbox_repos_file "$dir")" ] || return 1
    ai_sandbox_container_running "$name" || return 1
    text=$(ai_sandbox_repos_read "$dir" 2>/dev/null) || text=$(cat "$(ai_sandbox_repos_file "$dir")")
    AI_SANDBOX_ISSUED_LIST=$text
    # a stale sandbox: the host runs nothing in it
    if [ -n "$(ai_sandbox_stale_reason "$dir")" ]; then
        ai_sandbox_repos_has_hosting "$text" || return 1
        return 2
    fi
    if ! docker exec "$name" test -x "$AI_SANDBOX_CREDENTIALS_PROGRAM" </dev/null >/dev/null 2>&1; then
        ai_sandbox_repos_has_hosting "$text" || return 1
        # an image without the program, or a docker that did not answer: the refresher looks again
        AI_SANDBOX_TOKEN_FAILED=1
        return 2
    fi
    ai_sandbox_tokens_issue "$dir" || rc=$?
    # Every delivery hands over and writes the status under this lock, so that the set inside and
    # the status cannot disagree. Its own lock: not the start lock, not the refresher's.
    if ! exec {lock}>>"$dir/delivery.lock"; then
        ai_sandbox_tokens_not_handed "$dir"
        return 4
    fi
    if flock -w "$AI_SANDBOX_DELIVERY_LOCK_WAIT" "$lock"; then
        ai_sandbox_tokens_hand_over "$dir" "$name" "$rc" || rc=$?
    else
        ai_sandbox_tokens_not_handed "$dir"
        rc=4
    fi
    exec {lock}>&-
    return "$rc"
}

# A pass whose set did not reach the sandbox: the set inside stands, the status says so, and the
# next tick hands over again, with the held tokens while they are valid.
ai_sandbox_tokens_not_handed() {   # <sandbox dir>
    AI_SANDBOX_TOKEN_FAILED=1
    ai_sandbox_tokens_status warn "the tokens could not be handed to the sandbox" "$(ai_sandbox_status_repo_lines "$1")"
    ai_sandbox_status_write "$1" "$AI_SANDBOX_TOKEN_STATUS"
}

# What the program reads: the whole set, then the end line.
ai_sandbox_tokens_stream() { printf '%s%s\n' "$AI_SANDBOX_TOKEN_STREAM" "$AI_SANDBOX_CREDENTIALS_END"; }

# The locked part of a delivery; returns the pass's status.
ai_sandbox_tokens_hand_over() {   # <sandbox dir> <container> <status of the issue>
    local dir=$1 name=$2 rc=$3
    if [ "$rc" -eq 1 ]; then   # the list cannot be read: the set inside is left as it is
        ai_sandbox_status_write "$dir" "$AI_SANDBOX_TOKEN_STATUS$(ai_sandbox_status_repo_lines "$dir")"
        return 4
    fi
    if ! ai_sandbox_tokens_stream \
            | timeout -k 5 "$AI_SANDBOX_HANDOVER_TIMEOUT" docker exec -i "$name" "$AI_SANDBOX_CREDENTIALS_PROGRAM" >/dev/null 2>&1; then
        ai_sandbox_tokens_not_handed "$dir"
        return 4
    fi
    ai_sandbox_status_write "$dir" "$AI_SANDBOX_TOKEN_STATUS"
    return "$rc"
}

# 0 when the refresher has something to do: the list changed, the last pass failed, a held token
# is within the margin of its expiry, or the status, written by whichever process delivered last,
# shows a repository left without a token by a failure that may pass. Such a process holds no
# record and hands over a set without that token.
ai_sandbox_refresh_due() {   # <sandbox dir>
    local text soon e
    [ -e "$(ai_sandbox_repos_file "$1")" ] || return 1
    text=$(ai_sandbox_repos_read "$1" 2>/dev/null) || text=$(cat "$(ai_sandbox_repos_file "$1")")
    [ "$text" = "${AI_SANDBOX_ISSUED_LIST:-}" ] && [ "${AI_SANDBOX_TOKEN_FAILED:-0}" -eq 0 ] || return 0
    ! grep -qE '^repo=[^ ]+ missing=(offline|refused|response|credentials|keyring|not-installed)$' \
        "$(ai_sandbox_status_file "$1")" 2>/dev/null || return 0
    soon=$(ai_sandbox_tokens_soon)
    for e in "${AI_SANDBOX_HELD_EXPIRES[@]}"; do
        [[ $e > $soon ]] || return 0
    done
    return 1
}

# The refresher of one entry: replaces tokens for as long as the process <parent> lives. A lock
# of its own per sandbox lets one refresher work at a time, a waiting one takes over; it is
# never the start lock.
ai_sandbox_refresh_loop() {   # <sandbox dir> <parent pid>
    local dir=$1 parent=$2 nap="" lock working=no waited=no rc
    trap '[ -z "$nap" ] || kill "$nap" 2>/dev/null || true; exit 0' TERM INT HUP
    exec {lock}>>"$dir/refresher.lock" || return 1
    while kill -0 "$parent" 2>/dev/null; do
        if [ "$working" = no ] && flock -n "$lock"; then
            working=yes
            # it may hold records older than what the closed entry's refresher handed over
            [ "$waited" = no ] || { rc=0; ai_sandbox_tokens_deliver "$dir" || rc=$?; }
        fi
        if [ "$working" = no ]; then
            waited=yes
        elif ai_sandbox_refresh_due "$dir"; then
            rc=0; AI_SANDBOX_TOKEN_REUSE=1 ai_sandbox_tokens_deliver "$dir" || rc=$?
        fi
        sleep "$AI_SANDBOX_REFRESH_TICK" {lock}>&- &
        nap=$!
        wait "$nap" || true
        nap=""
    done
}
