#!/usr/bin/env bash
# C-REPOS and the host side of C-TOKEN: ai-sandbox-repos against a stubbed keyring and GitHub.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

fake_home >/dev/null
export PATH="$REPO_ROOT/tests/ai-sandbox/stub-github:$PATH"
T=$FAKE_HOME_DIR
S=$(mktemp -d)   # what the stubs record, outside the fake HOME the secrets must not reach
export CURL_STUB_LOG="$S/curl.log" CURL_STUB_HEADERS="$S/headers" SECRET_STUB_LOG="$S/secret.log" OPENSSL_STUB_LOG="$S/openssl.log"
export SECRET_STUB_KEY="$S/app-key.pem"
openssl genrsa -out "$SECRET_STUB_KEY" 2048 >/dev/null 2>&1
export CURL_STUB_INSTALLED="acme/app acme/lib other/tool"

. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
PROJ="$T/proj"; mkdir -p "$PROJ"
SDIR=$(ai_sandbox_dir_for "$PROJ"); mkdir -p "$SDIR"; : > "$SDIR/docker-compose.yml"; : > "$SDIR/.env"
printf '%s\n' "$PROJ" > "$SDIR/project-path"
LIST="$SDIR/repos"
printf 'GITHUB_APP_CLIENT_ID=Iv1.stubclient\nGITHUB_APP_SLUG=ai-sandbox-git-stub\n' > "$AI_SANDBOX_ROOT/git-hosting"

# repos <answer> <args...>: the command, run in the project, with <answer> on standard input
repos() {
    local answer=$1; shift
    OUT=$(cd "$PROJ" && printf '%s' "$answer" | "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" "$@" 2>&1); RC=$?
}
list_text() { cat "$LIST" 2>/dev/null || echo ABSENT; }
today=$(date +%Y-%m-%d)

# --- O1: the absent file
repos '' list
assert_eq "list of an absent file: exit 0" "$RC" 0
assert_contains "it reads as a project with no service" "$OUT" "project"
assert_contains "and names none" "$OUT" "none"
assert_no_file "list creates nothing" "$LIST"

# --- O1: the confirmation
repos '' add github:acme/app
assert_eq "no answer: refused" "$RC" 1
assert_no_file "no answer: nothing written" "$LIST"
repos 'n
' add github:acme/app
assert_eq "declined: refused" "$RC" 1
assert_no_file "declined: nothing written" "$LIST"
assert_contains "condition 3 is stated" "$OUT" "acts on that text"
assert_contains "condition 7 is stated" "$OUT" "writes a secret"
# what the token reaches, as the question states it (C-PIPE, milestone 1)
ASK=$(printf '%s' "$OUT" | tr -s ' \n' ' ')
for reach in "comment on its commits" "check results" "commit statuses" "files, commits, branches, tags and releases" \
    "a comment (on an issue, a pull request or a commit)" "commits, branches, tags, releases and their assets"; do
    assert_contains "the question names: $reach" "$ASK" "$reach"
done

repos 'y
' add github:acme/app
assert_eq "confirmed: added" "$RC" 0
assert_eq "the project line, with milestone 1's confirmation" "$(list_text)" \
    "project|github|acme/app|.|prefix=agent/,default=merge,pipelines=issues:$today"
assert_eq "the file is 0600" "$(stat -c %a "$LIST")" 600
assert_eq "never 'confirmed'" "$(grep -c 'pipelines=confirmed' "$LIST")" 0

# --- O1: a second project is refused, a repeat asks nothing
before=$(list_text)
repos 'y
' add github:acme/lib
assert_eq "another repository on the project line: refused" "$RC" 1
assert_eq "and the file is unchanged" "$(list_text)" "$before"
repos '' add github:acme/app
assert_eq "a repeated add needs no answer" "$RC" 0
assert_eq "and changes nothing" "$(list_text)" "$before"

# --- O1: extras
repos 'y
' add github:acme/lib --as lib
assert_eq "an extra: added" "$RC" 0
assert_eq "as a second line" "$(sed -n 2p "$LIST")" "extra|github|acme/lib|lib|prefix=agent/,default=merge,pipelines=issues:$today"
before=$(list_text)
repos 'y
' add github:ACME/Lib --as lib2
assert_eq "the same repository under another dir: refused" "$RC" 1
assert_eq "file unchanged" "$(list_text)" "$before"
repos 'y
' add github:other/tool --as lib
assert_eq "a dir in use by another repository: refused" "$RC" 1
assert_eq "file unchanged (dir in use)" "$(list_text)" "$before"

# --- O1: a line without the confirmation gets it by a repeated add, keeping its other options
printf 'project|github|acme/app|.|prefix=bot/,default=ff\n' > "$LIST"
repos '' list
assert_contains "list names the missing confirmation" "$OUT" "no pipeline confirmation"
repos 'n
' add github:acme/app
assert_eq "declined raise leaves the file" "$(list_text)" "project|github|acme/app|.|prefix=bot/,default=ff"
repos 'y
' add github:acme/app
assert_eq "the raise keeps the other options" "$(list_text)" \
    "project|github|acme/app|.|prefix=bot/,default=ff,pipelines=issues:$today"

# --- O1: remove
repos 'y
' add github:acme/lib --as lib
repos '' remove lib
assert_eq "remove an extra" "$RC" 0
assert_eq "its line is gone" "$(grep -c '^extra' "$LIST")" 0
repos '' remove lib
assert_eq "remove an unknown dir: refused" "$RC" 1
repos '' remove .
assert_eq "remove . resets the project line" "$(list_text)" "project|none||.|"
rm -f "$LIST"
repos '' remove .
assert_eq "remove on an absent file creates it with the project line" "$(list_text)" "project|none||.|"
assert_eq "0600 then too" "$(stat -c %a "$LIST")" 600

# --- O1: an extra first: the project line is written before it
rm -f "$LIST"
repos 'y
' add github:acme/lib --as lib
assert_eq "the first write holds the project line" "$(sed -n 1p "$LIST")" "project|none||.|"

# --- O2: what add refuses, writing nothing
rm -f "$LIST"
refused() {   # <name> <exit> <args...>
    local name=$1 want=$2; shift 2
    repos 'y
' "$@"
    assert_eq "$name: exit $want" "$RC" "$want"
    assert_no_file "$name: nothing written" "$LIST"
}
for d in .. . .x -x a/b 'a|b' ''; do
    refused "dir '$d'" 1 add github:acme/app --as "$d"
done
for s in 'acme/app|x' 'acme/a pp' 'acme/..' '../app' 'acme' 'acme/app/x' 'acme/app.git' $'acme/app\nx' '-a/app'; do
    refused "slug '$s'" 1 add "github:$s"
done
refused "bitbucket" 1 add bitbucket:acme/app
refused "service none" 1 add none:
refused "no service" 1 add acme/app
refused "not installed" 1 add github:acme/nothere
assert_contains "it says where to install the app" "$OUT" "https://github.com/apps/ai-sandbox-git-stub,"
assert_contains "and as whom: the repository's account, which need not be the app's owner" "$OUT" "signed in to GitHub as acme"
SECRET_STUB_FAIL=1 refused "keyring unreadable" 3 add github:acme/app
assert_contains "it names the keyring" "$OUT" "keyring"
CURL_STUB_UNREACHABLE=1 refused "GitHub unreachable" 1 add github:acme/app
assert_contains "it says so" "$OUT" "reach"
for st in 401 403; do
    CURL_STUB_DENY=$st refused "GitHub refuses the app's credentials ($st)" 1 add github:acme/app
    assert_contains "$st names the client id setting" "$OUT" "GITHUB_APP_CLIENT_ID"
    assert_contains "$st names the keyring item" "$OUT" "kind=github-app-key"
    assert_eq "$st is not reported as unreachable" "$(printf '%s' "$OUT" | grep -c 'could not reach')" 0
done
mv "$AI_SANDBOX_ROOT/git-hosting" "$S/git-hosting"
refused "no app configured" 1 add github:acme/app
assert_contains "it names the file" "$OUT" "git-hosting"
mv "$S/git-hosting" "$AI_SANDBOX_ROOT/git-hosting"
mkdir -p "$AI_SANDBOX_ROOT/knowledge"
for url in https://github.com/Acme/App.git ssh://git@github.com/ACME/app git@github.com:acme/APP.git https://github.com/acme/app/; do
    printf 'REMOTE=%s\n' "$url" > "$AI_SANDBOX_ROOT/knowledge/config"
    refused "the knowledge remote as $url" 1 add github:acme/app
done
assert_contains "it says why" "$OUT" "knowledge"
rm -rf "$AI_SANDBOX_ROOT/knowledge"

# --- a line the user broke by hand refuses the command and changes nothing
printf 'project|github|acme/app|.|\nextra|github|acme/lib|..|\n' > "$LIST"
before=$(list_text)
repos 'y
' add github:other/tool --as tool
assert_eq "a broken line: refused" "$RC" 1
assert_contains "naming the line" "$OUT" "line 2"
assert_eq "and the file is as it was" "$(list_text)" "$before"
rm -f "$LIST"

# --- the sandbox by name
OUT=$(cd "$T" && printf 'y\n' | "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" --sandbox "$(basename "$SDIR")" add github:acme/app 2>&1); RC=$?
assert_eq "--sandbox from outside the project" "$RC" 0
assert_file "writes that sandbox's list" "$LIST"
repos '' --sandbox ../x list
assert_eq "--sandbox takes a name only" "$RC" 1
repos '' --sandbox no-such-agent list
assert_eq "an unknown sandbox: refused" "$RC" 1

# --- O3: the key and the assertion are in no file and no argument
assert_contains "the request carried an assertion" "$(cat "$CURL_STUB_HEADERS")" "Authorization: Bearer ey"
assert_eq "no assertion in curl's arguments" "$(grep -c -E 'Bearer|eyJ' "$CURL_STUB_LOG")" 0
assert_contains "openssl signed with the key on a pipe" "$(cat "$OPENSSL_STUB_LOG")" "-sign /dev/fd/"
assert_eq "no key in any program's arguments" \
    "$(cat "$CURL_STUB_LOG" "$SECRET_STUB_LOG" "$OPENSSL_STUB_LOG" | grep -c 'PRIVATE KEY')" 0
home_secrets() { grep -r -l -E 'PRIVATE KEY|eyJ[A-Za-z0-9_-]{10,}\.' "$HOME" 2>/dev/null | head -3; }
cp "$SECRET_STUB_KEY" "$HOME/planted.pem"
assert_eq "the search of HOME finds a planted key (known case)" "$(home_secrets)" "$HOME/planted.pem"
rm -f "$HOME/planted.pem"
assert_eq "no key and no assertion in any file under HOME" "$(home_secrets)" ""
assert_contains "the keyring item is named by the app's client id" "$(cat "$SECRET_STUB_LOG")" \
    "lookup service ai-sandbox kind github-app-key app Iv1.stubclient"

# --- C-TOKEN: token issue, one process holding what it delivered
. "$REPO_ROOT/bin/ai/ai-sandbox-git.sh"
export CURL_STUB_STATE="$S/state" PYTHON_STUB_LOG="$S/python.log"
export CURL_STUB_INSTALLED="acme/app acme/lib other/tool other/only"
mkdir -p "$CURL_STUB_STATE"
C=prefix=agent/,default=merge,pipelines=issues:$today
listed() { printf '%s\n' "$@" > "$LIST"; chmod 600 "$LIST"; }
three() {
    listed "project|github|acme/app|.|$C" "extra|github|acme/lib|lib|$C" \
        "extra|github|other/tool|tool|$C"
}
# issue: one pass in this shell, so that the held records survive to the next one; the stubs'
# argument logs of every pass are kept in ARGS_ALL for the O3 search below
ARGS_ALL="$S/args-all.log"
issue() {
    cat "$CURL_STUB_LOG" "$SECRET_STUB_LOG" >> "$ARGS_ALL"
    : > "$CURL_STUB_STATE/bodies"; : > "$CURL_STUB_LOG"; : > "$SECRET_STUB_LOG"
    ai_sandbox_tokens_issue "$SDIR"; RC=$?
    STREAM=$AI_SANDBOX_TOKEN_STREAM STATUS=$AI_SANDBOX_TOKEN_STATUS
}
passwords() { printf '%s' "$STREAM" | sed -n 's/^password=//p' | paste -sd' ' -; }
paths() { printf '%s' "$STREAM" | sed -n 's/^path=//p' | paste -sd' ' -; }
line1() { printf '%s\n' "$STATUS" | head -1; }
state() { line1 | cut -d' ' -f2; }
repo_line() { printf '%s\n' "$STATUS" | grep -F "repo=$1 " ; }
body_of() { sed -n "s/^$1 //p" "$CURL_STUB_STATE/bodies"; }
PERMS='"permissions":{"issues":"write","pull_requests":"read","metadata":"read","contents":"read","checks":"read","statuses":"read"}'

# --- O4, O6: what is requested and delivered
listed "project|github|acme/app|.|$C" "extra|github|acme/lib|lib|$C" "extra|github|other/tool|tool|$C" \
    "extra|github|acme/secret|secret|prefix=agent/,default=merge" "extra|bitbucket|team/x|x|$C"
ai_sandbox_tokens_forget
issue
assert_eq "issue: exit 0" "$RC" 0
assert_eq "one request per owner" "$(wc -l < "$CURL_STUB_STATE/bodies")" 2
assert_eq "acme: exactly its confirmed repositories and milestone 1's set" "$(body_of acme)" "{\"repositories\":[\"app\",\"lib\"],$PERMS}"
assert_eq "other: the same" "$(body_of other)" "{\"repositories\":[\"tool\"],$PERMS}"
assert_eq "a record per confirmed repository" "$(paths)" "acme/app.git acme/lib.git other/tool.git"
assert_eq "the record's form" "$(printf '%s' "$STREAM" | head -6)" \
    "$(printf 'protocol=https\nhost=github.com\npath=acme/app.git\nusername=x-access-token\npassword=%s\n' "$(passwords | cut -d' ' -f1)")"
assert_eq "one token per owner" "$(passwords | tr ' ' '\n' | sort -u | wc -l)" 2
assert_contains "the status names the missing confirmation" "$(line1)" "acme/secret: no pipeline confirmation"
assert_eq "as a warning" "$(state)" warn
assert_eq "and in the repository's line" "$(repo_line acme/secret)" "repo=acme/secret missing=no-pipeline-confirmation"
assert_contains "a delivered repository carries the expiry" "$(repo_line acme/app)" "repo=acme/app expires=20"
assert_eq "no line for a Bitbucket repository" "$(printf '%s' "$STATUS" | grep -c team/x)" 0
listed "project|github|acme/app|.|$C" "extra|github|other/tool|tool|prefix=agent/,default=merge"
ai_sandbox_tokens_forget
issue
assert_eq "an owner with no confirmed repository gets no request" "$(body_of other)" ""
three
ai_sandbox_tokens_forget
issue
assert_eq "all delivered: ok" "$(state)" ok
assert_eq "line 1 is '<time> <state> <text>'" \
    "$(line1 | grep -c -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2} ok .')" 1

# --- O6: only 'issues:<date>' or 'confirmed:<date>' confirms; any other value is none
ai_sandbox_tokens_forget
for v in no '' issues issues: issues:soon confirmed yes:2026-01-02 issues:2026-01-02x; do
    listed "project|github|acme/app|.|prefix=agent/,default=merge,pipelines=$v"
    issue
    assert_eq "pipelines='$v': no request, no record" "$(cat "$CURL_STUB_LOG")$STREAM" ""
    assert_eq "pipelines='$v': said" "$(repo_line acme/app)" "repo=acme/app missing=no-pipeline-confirmation"
    repos '' list
    assert_contains "pipelines='$v': list names it" "$OUT" "no pipeline confirmation"
done
listed "project|github|acme/app|.|prefix=agent/,default=merge,pipelines=confirmed:2026-01-02"
issue
assert_eq "a full confirmation gets a token" "$(paths)" "acme/app.git"
listed "project|github|acme/app|.|prefix=bot/,pipelines=no,default=ff"
repos 'n
' add github:acme/app
assert_eq "add asks again for a value that confirms nothing" "$RC" 1
repos 'y
' add github:acme/app
assert_eq "and replaces it" "$(list_text)" "project|github|acme/app|.|prefix=bot/,default=ff,pipelines=issues:$today"
three

# --- O5: a response the request does not cover delivers nothing for that owner
export CURL_STUB_TOKEN_OWNER=acme
bad_response() {   # <name> <python on r>
    ai_sandbox_tokens_forget
    CURL_STUB_TOKEN_MUTATE=$2 issue
    assert_eq "$1: nothing for acme, the other owner's record" "$(paths)" "other/tool.git"
    assert_eq "$1: refused" "$(state)" refused
    assert_contains "$1: the status names the owner" "$(line1)" "acme:"
    assert_eq "$1: the repository says why" "$(repo_line acme/app)" "repo=acme/app missing=response"
}
for f in token expires_at permissions repositories repository_selection; do
    bad_response "no $f" "del r['$f']"
    assert_contains "no $f: the cause names it" "$(line1)" "$f"
done
bad_response "selection all" "r['repository_selection']='all'"
bad_response "a permission beyond the request" "r['permissions']['actions']='read'"
bad_response "write where read of contents was asked" "r['permissions']['contents']='write'"
bad_response "a level above the request" "r['permissions']['pull_requests']='write'"
bad_response "an unknown level" "r['permissions']['issues']='admin'"
bad_response "a repository beyond the request" "r['repositories'].append({'full_name':'acme/secret'})"
bad_response "a repository without full_name" "r['repositories'].append({'name':'app'})"
bad_response "an empty repository list" "r['repositories']=[]"
bad_response "a token that is two lines" "r['token']='ghs_stubtoken_a\npassword=x'"
bad_response "an expiry that is no UTC time" "r['expires_at']='soon'"
bad_response "an expiry in digits other than ASCII" "r['expires_at']='\u0662\u0660\u0662\u0666-12-23T10:00:00Z'"
ai_sandbox_tokens_forget
CURL_STUB_TOKEN_MUTATE="r['permissions']['issues']='read'; r['repositories']=[{'full_name':'ACME/App'}]" issue
assert_eq "a narrower token is delivered, for what it covers" "$(paths)" "acme/app.git other/tool.git"
assert_eq "the repository it leaves out says so" "$(repo_line acme/lib)" "repo=acme/lib missing=not-in-token"

# --- O7: a refused or failed owner keeps its held record until it expires
ai_sandbox_tokens_forget
unset CURL_STUB_TOKEN_OWNER
issue
first_acme=$(passwords | cut -d' ' -f1); first_other=$(passwords | cut -d' ' -f3)
first_line=$(repo_line acme/app)
export CURL_STUB_TOKEN_OWNER=acme
held_case() {   # <name> <code> <mutate> <state>
    CURL_STUB_TOKEN_CODE=$2 CURL_STUB_TOKEN_MUTATE=$3 issue
    assert_eq "$1: acme's previous records" "$(passwords | cut -d' ' -f1,2)" "$first_acme $first_acme"
    assert_ne "$1: the other owner's new record" "$(passwords | cut -d' ' -f3)" "$first_other"
    assert_eq "$1: the status keeps the held expiry" "$(repo_line acme/app)" "$first_line"
    assert_eq "$1: state" "$(state)" "$4"
    assert_contains "$1: owner named" "$(line1)" "acme:"
}
held_case "refused response" 201 "del r['permissions']" refused
held_case "GitHub refuses the request" 422 "" refused
held_case "no answer" unreachable "" offline
held_case "server error" 502 "" offline
listed "project|github|acme/app|.|$C" "extra|github|other/tool|tool|$C"
CURL_STUB_TOKEN_CODE=422 issue
assert_eq "a removed repository loses its held record" "$(paths)" "acme/app.git other/tool.git"
three
ai_sandbox_tokens_forget
unset CURL_STUB_TOKEN_OWNER
CURL_STUB_EXPIRES=2000-01-01T00:00:00Z issue
CURL_STUB_TOKEN_OWNER=acme CURL_STUB_TOKEN_CODE=422 issue
assert_eq "an expired held record is not sent" "$(paths)" "other/tool.git"
assert_eq "and the repository has no token" "$(repo_line acme/app)" "repo=acme/app missing=refused"
ai_sandbox_tokens_forget
CURL_STUB_TOKEN_OWNER=acme CURL_STUB_TOKEN_CODE=422 issue
assert_eq "a process holding no record sends none" "$(paths)" "other/tool.git"

# --- the failures that are not the response
three
issue
held=$(passwords)
SECRET_STUB_FAIL=1 issue
assert_eq "keyring unreadable: status 3" "$RC" 3
assert_eq "keyring unreadable: the held records stay" "$(passwords)" "$held"
ai_sandbox_tokens_forget
SECRET_STUB_FAIL=1 issue
assert_eq "keyring unreadable, nothing held: empty" "$STREAM" ""
assert_eq "and said" "$(repo_line acme/app)" "repo=acme/app missing=keyring"
CURL_STUB_UNREACHABLE=1 issue
assert_eq "GitHub unreachable: exit 0" "$RC" 0
assert_eq "GitHub unreachable: offline" "$(state)" offline
assert_eq "and nothing sent" "$STREAM" ""
CURL_STUB_DENY=401 issue
assert_eq "credentials refused: refused" "$(state)" refused
assert_contains "naming the setting" "$(line1)" "GITHUB_APP_CLIENT_ID"
assert_eq "in the repository's line" "$(repo_line acme/app)" "repo=acme/app missing=credentials"
CURL_STUB_INSTALLED="other/tool" issue
assert_eq "not installed for an owner" "$(repo_line acme/app)" "repo=acme/app missing=not-installed"
assert_eq "the other owner is served" "$(paths)" "other/tool.git"
mv "$AI_SANDBOX_ROOT/git-hosting" "$S/git-hosting"
issue
assert_eq "no app configured: no request" "$(cat "$CURL_STUB_LOG")" ""
assert_eq "and said" "$(repo_line acme/app)" "repo=acme/app missing=no-app"
mv "$S/git-hosting" "$AI_SANDBOX_ROOT/git-hosting"
for l in absent "project|none||.|"; do
    ai_sandbox_tokens_forget
    if [ "$l" = absent ]; then rm -f "$LIST"; else listed "$l"; fi
    issue
    assert_eq "$l list: no keyring read, no request" "$(cat "$SECRET_STUB_LOG" "$CURL_STUB_LOG")" ""
    assert_eq "$l list: empty stream, ok" "$STREAM$(state)" ok
done
listed "project|github|acme/app|.|$C" "nonsense"
issue 2>/dev/null
assert_eq "a broken list: status 1" "$RC" 1
assert_eq "a broken list: nothing sent" "$STREAM" ""
assert_eq "a broken list: said" "$(state)" warn

# --- O3, the token side
assert_contains "every pass's curl arguments are searched (known case)" "$(cat "$ARGS_ALL")" "/access_tokens"
assert_eq "no token in any program's arguments" \
    "$(cat "$ARGS_ALL" "$CURL_STUB_LOG" "$SECRET_STUB_LOG" "$OPENSSL_STUB_LOG" "$PYTHON_STUB_LOG" | grep -c ghs_stubtoken)" 0
assert_contains "the python3 log is not empty (known case)" "$(cat "$PYTHON_STUB_LOG")" "-I -c"
home_tokens() { grep -r -l ghs_stubtoken "$HOME" 2>/dev/null | head -3; }
echo ghs_stubtoken_planted > "$HOME/planted"
assert_eq "the search of HOME finds a planted token (known case)" "$(home_tokens)" "$HOME/planted"
rm -f "$HOME/planted"
assert_eq "no token in any file under HOME" "$(home_tokens)" ""

# --- T4: delivery, start paths, refresher, status --------------------------------------------
unset CURL_STUB_TOKEN_OWNER CURL_STUB_STATE_OWNER
P2="$T/work/two"; mkdir -p "$P2"
create() { bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$@" "$P2" >"$S/create.out" 2>&1; }
create --no-start || { echo "create failed:"; cat "$S/create.out"; }
D2=$(ai_sandbox_dir_for "$P2"); N2=$(basename "$D2")
CREDS="$DOCKER_STUB_LOG.creds-$N2"
IMAGE=$(sed -n 's/^    image: "\(.*\)"$/\1/p' "$D2/docker-compose.yml")
export DOCKER_STUB_IMAGES="$IMAGE" DOCKER_STUB_RUNNING_AFTER_UP=1
export CURL_STUB_INSTALLED="acme/app acme/lib other/tool"
export AI_SANDBOX_REFRESH_TICK=1
L2="$D2/repos"; ST="$D2/status/credentials"
list2() { printf '%s\n' "$@" > "$L2"; chmod 600 "$L2"; }
one() { list2 "project|github|acme/app|.|$C"; }
fresh() { rm -f "$CREDS" "$ST" "$DOCKER_STUB_LOG.up" "$DOCKER_STUB_LOG.stopped"; : > "$DOCKER_STUB_LOG"; : > "$CURL_STUB_LOG"; : > "$SECRET_STUB_LOG"; }
run() {   # <command> <args...>: in the project; OUT and RC
    OUT=$(cd "$P2" && bash "$AI_SANDBOX_ROOT/bin/$1" "${@:2}" 2>&1 </dev/null); RC=$?
}
logged() { grep -c -- "$1" "$DOCKER_STUB_LOG"; }
delivered() { sed -n 's/^path=//p' "$CREDS" 2>/dev/null | paste -sd' ' -; }
order() {   # 'up', then the delivery
    grep -n -e ' up -d$' -e "exec -i $N2 .*sandbox-git-credentials$" "$DOCKER_STUB_LOG" | sed 's/.* up -d$/up/; s/.*sandbox-git-credentials$/deliver/' | paste -sd' ' -
}

# --- I4: without a list nothing is read, asked or handed over
rm -f "$L2"
fresh; run ai-sandbox true
assert_eq "no list: the start works" "$RC" 0
assert_eq "no list: no keyring read, no request" "$(cat "$SECRET_STUB_LOG" "$CURL_STUB_LOG")" ""
assert_eq "no list: nothing handed over, nothing probed" "$(logged sandbox-git-credentials)" 0
assert_no_file "no list: no status" "$ST"
list2 "project|none||.|"
fresh; DOCKER_STUB_NO_CREDENTIALS_PROGRAM=1 run ai-sandbox true
assert_eq "no hosting repository: no keyring read, no request" "$(cat "$SECRET_STUB_LOG" "$CURL_STUB_LOG")" ""
assert_eq "and no word of re-creating" "$(printf '%s' "$OUT" | grep -c -i 'token')" 0

# --- O11, O14: every start path and every entry
one
fresh; run ai-sandbox true
assert_eq "ai-sandbox starts and delivers" "$RC" 0
assert_eq "after up, on docker exec -i" "$(order)" "up deliver"
assert_eq "the records" "$(delivered)" "acme/app.git"
assert_eq "the stream ends with its end line" "$(tail -n 1 "$CREDS")" end=ai-sandbox-credentials
assert_eq "O14: line 1" "$(head -1 "$ST" | grep -c -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8} ok .')" 1
assert_eq "O14: the repository's line" "$(sed -n 2p "$ST" | grep -c -E '^repo=acme/app expires=[0-9-]{10}T[0-9:]{8}Z$')" 1
assert_eq "O14: nothing else" "$(wc -l < "$ST")" 2
assert_eq "an ok delivery is silent" "$(printf '%s' "$OUT" | grep -c 'git tokens')" 0
assert_eq "no token in docker's arguments" "$(grep -c ghs_stubtoken "$DOCKER_STUB_LOG")" 0
fresh; DOCKER_STUB_RUNNING=true run ai-sandbox true
assert_eq "an entry into a running sandbox delivers" "$(order)$(delivered)" "deliveracme/app.git"
fresh; DOCKER_STUB_PS="$N2" run ai-sandbox-restart
assert_eq "ai-sandbox-restart delivers after up" "$RC $(order)" "0 up deliver"
fresh; create || cat "$S/create.out"
assert_eq "create's start delivers after up" "$(order) $(delivered)" "up deliver acme/app.git"
assert_eq "no process is left by any of them" "$(pgrep -f "ai-sandbox-repos --sandbox $N2 " | wc -l)" 0

# --- O11: add, remove, refresh
fresh; DOCKER_STUB_RUNNING=true run ai-sandbox-repos refresh
assert_eq "refresh delivers" "$RC $(delivered)" "0 acme/app.git"
fresh
OUT=$(cd "$P2" && printf 'y\n' | DOCKER_STUB_RUNNING=true "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" add github:other/tool --as tool 2>&1); RC=$?
assert_eq "add delivers to a running sandbox" "$RC $(delivered)" "0 acme/app.git other/tool.git"
fresh; DOCKER_STUB_RUNNING=true run ai-sandbox-repos remove tool
assert_eq "remove replaces the set" "$RC $(delivered)" "0 acme/app.git"
fresh; DOCKER_STUB_RUNNING=true run ai-sandbox-repos remove .
assert_eq "removing the last empties the set" "$RC $(delivered)$(cat "$CREDS")" "0 end=ai-sandbox-credentials"
one
fresh; OUT=$(cd "$P2" && printf 'y\n' | "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" add github:other/tool --as tool 2>&1); RC=$?
assert_contains "add to a stopped sandbox says when tokens come" "$OUT" "next start"
assert_eq "and hands over nothing" "$(logged sandbox-git-credentials)" 0
one
fresh; OUT=$(cd "$P2" && printf 'y\n' | DOCKER_STUB_RUNNING=true DOCKER_STUB_NO_CREDENTIALS_PROGRAM=1 "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" add github:other/tool --as tool 2>&1); RC=$?
assert_eq "a sandbox made before the milestone: add still writes" "$RC $(grep -c '^extra|github|other/tool' "$L2")" "0 1"
assert_contains "and says to re-create it" "$OUT" "create-ai-sandbox.sh $P2"
assert_no_file "nothing is handed over" "$CREDS"
cp "$D2/docker-compose.yml" "$S/compose.saved"
sed -i "s|\"$AI_SANDBOX_ROOT/installed/current/tools:|\"/old/checkout/tools:|" "$D2/docker-compose.yml"
one; fresh; DOCKER_STUB_RUNNING=true run ai-sandbox true
assert_eq "a stale running sandbox is entered and the host runs nothing in it" "$RC $(logged sandbox-git-credentials)" "0 0"
assert_contains "it says why there are no tokens" "$OUT" "git tokens"
cp "$S/compose.saved" "$D2/docker-compose.yml"
fresh; DOCKER_STUB_RUNNING=true DOCKER_STUB_DELIVERY_FAIL=1 run ai-sandbox-repos refresh
assert_eq "a delivery docker refuses is a failure" "$RC" 1
assert_contains "and the status says so" "$(head -1 "$ST")" "warn"

# --- O12: the keyring, the network
fresh; SECRET_STUB_FAIL=1 run ai-sandbox true
assert_eq "unreadable keyring: the start is refused with 3, before up" "$RC $(logged ' up -d$')" "3 0"
assert_contains "naming the keyring" "$OUT" "keyring"
fresh; SECRET_STUB_FAIL=1 DOCKER_STUB_PS="$N2" run ai-sandbox-restart
assert_eq "restart: refused before down and up" "$RC $(logged 'compose.* down') $(logged ' up -d$')" "3 0 0"
fresh; OUT=$(cd "$P2" && SECRET_STUB_FAIL=1 bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none "$P2" 2>&1); RC=$?
assert_eq "create: refused before up" "$RC $(logged ' up -d$')" "3 0"
fresh; SECRET_STUB_FAIL=1 DOCKER_STUB_RUNNING=true run ai-sandbox true
assert_eq "a running sandbox is entered" "$RC" 0
assert_contains "with a warning" "$OUT" "keyring"
fresh; CURL_STUB_UNREACHABLE=1 run ai-sandbox true
assert_eq "GitHub unreachable: the start proceeds" "$RC $(logged ' up -d$')" "0 1"
assert_eq "status offline" "$(head -1 "$ST" | cut -d' ' -f2)" offline
assert_contains "and said on the terminal" "$OUT" "git tokens"

# --- O13: the refresher
export CURL_STUB_EXPIRES_IN=600 CURL_STUB_DOWN_FILE="$S/down"   # inside the margin: due at every tick
procs() { pgrep -f "ai-sandbox-repos --sandbox $N2 " | wc -l; }
until_true() {   # <command>: up to 20 s
    local i
    for i in $(seq 200); do eval "$1" && return 0; sleep 0.1; done
    return 1
}
token_now() { sed -n 's/^password=//p' "$CREDS" 2>/dev/null | head -1; }
changes() { local t; t=$(token_now); until_true '[ -n "$(token_now)" ] && [ "$(token_now)" != "'"$t"'" ]' && echo yes || echo no; }
entry() {   # <wait file>: an entry that stays open while the file exists
    : > "$1"
    ( cd "$P2" && DOCKER_STUB_RUNNING=true DOCKER_STUB_ENTRY_WAIT=$1 exec bash "$AI_SANDBOX_ROOT/bin/ai-sandbox" true </dev/null >"$1.out" 2>&1 ) &
}
one; fresh
entry "$S/a"; A=$!
until_true '[ -s "$CREDS" ]'
assert_eq "the token is replaced before it expires" "$(changes)" yes
exec 8>"$D2/build-caches/.lock"; flock 8
assert_eq "it refreshes while the start lock is held" "$(changes)" yes
exec 8>&-
: > "$S/down"
until_true '[ "$(head -1 "$ST" | cut -d" " -f2)" = offline ]'
assert_eq "a failed refresh is written" "$(head -1 "$ST" | cut -d' ' -f2)" offline
held=$(token_now); sleep 2.5
assert_eq "the old set is kept" "$(token_now)" "$held"
rm -f "$S/down"
assert_eq "and the refresh is retried" "$(changes)" yes
entry "$S/b"; B=$!
until_true '[ "$(procs)" -ge 2 ]'
rm -f "$S/a"; wait "$A"
assert_eq "one entry closed: still refreshed" "$(changes)$(changes)" yesyes
entry "$S/a"; A=$!
sleep 2
rm -f "$S/a"; wait "$A"
assert_eq "the other one closed: still refreshed" "$(changes)$(changes)" yesyes
rm -f "$S/b"; wait "$B"
assert_eq "after the last entry no process is left" "$(until_true '[ "$(procs)" -eq 0 ]'; procs)" 0
last=$(token_now); sleep 2.5
assert_eq "and nothing is delivered any more" "$(token_now)" "$last"
# an entry killed outright: its refresher notices and ends
entry "$S/c"; C3=$!
until_true '[ "$(procs)" -ge 1 ]'; sleep 1
kill -KILL "$C3"; wait "$C3" 2>/dev/null
assert_eq "a killed entry leaves no refresher" "$(until_true '[ "$(procs)" -eq 0 ]'; procs)" 0
rm -f "$S/c"
# a closed entry ends its refresher at once, not at the refresher's next look (a long tick here)
export AI_SANDBOX_REFRESH_TICK=30
entry "$S/c"; C3=$!
until_true '[ "$(procs)" -ge 1 ] && [ -s "$CREDS" ]'; sleep 1
rm -f "$S/c"; wait "$C3"
gone=no; for _ in $(seq 30); do [ "$(procs)" -eq 0 ] && { gone=yes; break; }; sleep 0.1; done
assert_eq "a closed entry's refresher ends with it, well inside a tick" "$gone" yes
export AI_SANDBOX_REFRESH_TICK=1
# a token that is not near its expiry is left alone; a changed list is delivered without waiting
export CURL_STUB_EXPIRES_IN=3600
fresh
entry "$S/a"; A=$!
until_true '[ -s "$CREDS" ]'; kept=$(token_now); sleep 2.5
assert_eq "a fresh token is not replaced" "$(token_now)" "$kept"
# another process that holds no record replaces the set without the token: the working refresher
# puts one back long before its own token is due
( cd "$P2" && CURL_STUB_UNREACHABLE=1 DOCKER_STUB_RUNNING=true bash "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" refresh >/dev/null 2>&1 )
assert_eq "a set another process emptied is restored" "$(until_true '[ -n "$(token_now)" ]' && echo yes)" yes
list2 "project|github|acme/app|.|$C" "extra|github|other/tool|tool|$C"
assert_eq "a changed list is delivered" "$(until_true '[ "$(delivered)" = "acme/app.git other/tool.git" ]' && echo yes)" yes
rm -f "$S/a"; wait "$A"
unset CURL_STUB_EXPIRES_IN CURL_STUB_DOWN_FILE
# an owner taken off the list leaves no held record behind that would keep the refresher busy
requests() { grep -c "^$1 " "$CURL_STUB_STATE/bodies"; }
list2 "project|github|acme/app|.|$C" "extra|github|other/tool|tool|$C"
fresh; : > "$CURL_STUB_STATE/bodies"
# other's token comes within the margin of its expiry a few seconds after it is issued
export CURL_STUB_TOKEN_OWNER=other CURL_STUB_TOKEN_MUTATE="r['expires_at']=(datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(seconds=906)).strftime('%Y-%m-%dT%H:%M:%SZ')"
entry "$S/a"; A=$!
until_true '[ -s "$CREDS" ]'
one
assert_eq "the reduced list is delivered" "$(until_true '[ "$(delivered)" = acme/app.git ]' && echo yes)" yes
sleep 8
asked=$(requests acme) handed=$(logged sandbox-git-credentials); sleep 3
assert_eq "a removed owner: the remaining token is left alone" "$(requests acme)" "$asked"
assert_eq "and nothing more is delivered" "$(logged sandbox-git-credentials)" "$handed"
rm -f "$S/a"; wait "$A"
# a refused owner is retried alone
list2 "project|github|acme/app|.|$C" "extra|github|other/tool|tool|$C"
fresh; : > "$CURL_STUB_STATE/bodies"
export CURL_STUB_TOKEN_MUTATE= CURL_STUB_TOKEN_CODE=422
entry "$S/a"; A=$!
assert_eq "the refused owner is retried" "$(until_true '[ "$(requests other)" -ge 4 ]' && echo yes)" yes
assert_eq "the healthy owner is not renewed for it" "$(requests acme)" 1
assert_eq "and stays in the set" "$(delivered)" "acme/app.git"
rm -f "$S/a"; wait "$A"
unset CURL_STUB_TOKEN_OWNER CURL_STUB_TOKEN_MUTATE CURL_STUB_TOKEN_CODE
# two deliveries at once: one after the other
one; fresh
for i in 1 2; do ( cd "$P2" && DOCKER_STUB_RUNNING=true DOCKER_STUB_DELIVERY_DELAY=1 bash "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" refresh >/dev/null 2>&1 ) & done
wait
assert_eq "concurrent deliveries are serialised" "$(grep -o 'delivery-[a-z]*' "$DOCKER_STUB_LOG" | paste -sd' ' -)" \
    "delivery-begin delivery-end delivery-begin delivery-end"

# a hand-over that hangs is ended at its limit, and so is the wait for the delivery lock
export AI_SANDBOX_HANDOVER_TIMEOUT=1 AI_SANDBOX_DELIVERY_LOCK_WAIT=1
one; fresh
began=$SECONDS
DOCKER_STUB_RUNNING=true DOCKER_STUB_DELIVERY_DELAY=8 run ai-sandbox-repos refresh
assert_eq "a hung hand-over ends at its limit, a failure" "$RC $((SECONDS - began < 6))" "1 1"
assert_contains "and the status says so" "$(head -1 "$ST")" "warn the tokens could not be handed"
fresh; exec 8>>"$D2/delivery.lock"; flock 8
OUT=$(cd "$P2" && DOCKER_STUB_RUNNING=true timeout 15 bash "$AI_SANDBOX_ROOT/bin/ai-sandbox-repos" refresh 2>&1 </dev/null 8>&-); RC=$?
assert_eq "a delivery lock another process keeps is given up on" "$RC" 1
assert_contains "the status names it" "$(head -1 "$ST")" "warn the tokens could not be handed"
assert_no_file "and nothing is handed over without the lock" "$CREDS"
# the refresher tries such a pass again at its next tick
: > "$CURL_STUB_STATE/bodies"
entry "$S/a" 8>&-; A=$!
assert_eq "the pass that could not take the lock is said" "$(until_true '[ "$(head -1 "$ST" | cut -d" " -f2)" = warn ]' && echo yes)" yes
sleep 5   # a few ticks, each giving up on the lock
assert_eq "a failed hand-over asks GitHub for nothing more while the held token is valid" "$(requests acme)" 1
exec 8>&-
assert_eq "and made again once the lock is free" "$(until_true '[ -n "$(token_now)" ] && [ "$(head -1 "$ST" | cut -d" " -f2)" = ok ]' && echo yes)" yes
assert_eq "with the token it already held" "$(requests acme)" 1
rm -f "$S/a"; wait "$A"
unset AI_SANDBOX_HANDOVER_TIMEOUT AI_SANDBOX_DELIVERY_LOCK_WAIT

assert_eq "no token in docker's arguments, the refresher's too" "$(grep -c ghs_stubtoken "$DOCKER_STUB_LOG")" 0
assert_eq "no token in any file under HOME after deliveries" "$(home_tokens)" ""

rm -rf "$T" "$S"
finish
