#!/usr/bin/env bash
# C-TOKEN inside the sandbox: sandbox-git-credentials (the delivered set) and sandbox-gh, the
# program in front of gh. The real gh is a stub that records what it was given; git is real.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

fake_home >/dev/null
T=$FAKE_HOME_DIR
W=$(mktemp -d)
CREDS="$W/run/git-credentials"
STORE="$REPO_ROOT/bin/ai/image/sandbox-git-credentials"
WRAP="$REPO_ROOT/bin/ai/image/sandbox-gh"
mkdir -p "$W/status" "$W/plain"
export SANDBOX_GIT_CREDENTIALS="$CREDS" SANDBOX_STATUS_DIR="$W/status" SANDBOX_GH_REAL="$W/gh-real"
unset GH_TOKEN GITHUB_TOKEN GH_REPO GH_HOST GH_CONFIG_DIR XDG_CONFIG_HOME

cat > "$W/gh-real" <<'STUB'
#!/usr/bin/env bash
printf '%s' "${GH_TOKEN-none}" > "$STUB_OUT/token"
printf '%s\n' "$@" > "$STUB_OUT/args"
cat > "$STUB_OUT/stdin"
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$W/gh-real"
export STUB_OUT="$W"

record() {   # <slug> <token>
    printf 'protocol=https\nhost=github.com\npath=%s.git\nusername=x-access-token\npassword=%s\n\n' "$1" "$2"
}
future=2999-01-01T00:00:00Z
# what the host sends: the records, then the line that says the stream is whole
send() { { cat; printf 'end=ai-sandbox-credentials\n'; } | bash "$STORE"; }
deliver() { { record acme/app tok-acme; record Other/Tool tok-other; } | send; }
status_file() { printf '%s\n' "2026-01-01T00:00:00 ok tokens" "$@" > "$W/status/credentials"; }

# --- O8: the delivered set
git config --global user.name keepme
config_before=$(cat "$HOME/.gitconfig")
deliver; RC=$?
assert_eq "a delivery: exit 0" "$RC" 0
assert_eq "the file is 0600" "$(stat -c %a "$CREDS")" 600
assert_eq "its directory is 0700" "$(stat -c %a "$(dirname "$CREDS")")" 700
assert_eq "a token by repository" "$(bash "$STORE" get acme/app)" tok-acme
assert_eq "whatever the letter case" "$(bash "$STORE" get other/tool)" tok-other
assert_eq "an unknown repository has none" "$(bash "$STORE" get acme/nothere; echo $?)" 1
record acme/app tok-2 | send
assert_eq "the next stream replaces the token" "$(bash "$STORE" get acme/app)" tok-2
assert_eq "a repository it lacks loses its entry" "$(bash "$STORE" get other/tool; echo $?)" 1
assert_eq "no temporary file is left" "$(ls -A "$(dirname "$CREDS")")" git-credentials
printf 'protocol=https\nhost=github.com\npath=acme/cut.git\npassword=tok-cut\n' | send
assert_eq "a record with no closing blank line is none" "$(bash "$STORE" get acme/cut; echo $?)" 1
printf 'protocol=https\nhost=bitbucket.org\npath=acme/app.git\npassword=tok-bb\n\n' | send
assert_eq "another host's record is not GitHub's" "$(bash "$STORE" get acme/app; echo $?)" 1
: | send
assert_eq "a set of no record empties the set" "$? $(grep -c password "$CREDS")" "0 0"
# a stream cut short installs nothing
record acme/app tok-kept | send
{ record acme/app tok-new; printf 'protocol=https\nhost=github.com\npa'; } | bash "$STORE" 2>/dev/null; RC=$?
assert_ne "a cut stream: a failure" "$RC" 0
assert_eq "and the set stands" "$(bash "$STORE" get acme/app)" tok-kept
{ record acme/app tok-new; printf 'end=ai-sandbox-cred'; } | bash "$STORE" 2>/dev/null
assert_eq "a cut end line counts as cut" "$(bash "$STORE" get acme/app)" tok-kept
: | bash "$STORE" 2>/dev/null
assert_eq "so does a stream of nothing" "$(bash "$STORE" get acme/app)" tok-kept
assert_eq "no temporary file is left by a refused stream" "$(ls -A "$(dirname "$CREDS")")" git-credentials
assert_eq "git's configuration is untouched" "$(cat "$HOME/.gitconfig")" "$config_before"
assert_contains "the default path is on tmpfs" "$(cat "$STORE")" ':-/dev/shm/'

# --- O9: gh
deliver
status_file "repo=acme/app expires=$future" "repo=Other/Tool expires=$future"
repo_dir() {   # <name> <remote> <url> [<remote> <url>...]
    local d="$W/$1"; shift
    git init -q "$d"
    while [ $# -gt 0 ]; do git -C "$d" remote add "$1" "$2"; shift 2; done
    printf '%s' "$d"
}
# gh <dir> <args...>: the program, run there; T_TOKEN is what the real gh saw
gh_in() {
    local d=$1; shift
    rm -f "$W/token" "$W/args" "$W/stdin"
    ERR=$(cd "$d" && bash "$WRAP" "$@" < "$W/input" 2>&1 >/dev/null); RC=$?
    T_TOKEN=$(cat "$W/token" 2>/dev/null)
}
printf 'body from stdin' > "$W/input"
https=$(repo_dir https origin https://github.com/acme/app.git)
scp=$(repo_dir scp origin git@github.com:other/tool.git)
ssh=$(repo_dir ssh origin ssh://git@github.com/other/tool)
port=$(repo_dir port origin ssh://git@ssh.github.com:443/other/tool.git)
user=$(repo_dir user origin https://someone@github.com/ACME/App/)
for pair in "$https:tok-acme" "$scp:tok-other" "$ssh:tok-other" "$port:tok-other" "$user:tok-acme"; do
    gh_in "${pair%:*}" issue list
    assert_eq "remote of $(basename "${pair%:*}"): its token" "$T_TOKEN" "${pair##*:}"
    assert_eq "remote of $(basename "${pair%:*}"): silent" "$ERR" ""
done
STUB_EXIT=7 gh_in "$https" issue create --body-file - --title 'a b'
assert_eq "the exit status passes through" "$RC" 7
assert_eq "stdin passes through" "$(cat "$W/stdin")" "body from stdin"
assert_eq "the arguments pass through" "$(cat "$W/args")" "$(printf '%s\n' issue create --body-file - --title 'a b')"
assert_eq "the token is in no argument" "$(grep -c tok- "$W/args")" 0

for flag in "-R other/tool" "--repo other/tool" "--repo=other/tool" "-Rother/tool" "--repo github.com/other/tool" \
    "-R https://github.com/other/tool" "-R git@github.com:other/tool.git"; do
    # shellcheck disable=SC2086
    gh_in "$https" issue list $flag
    assert_eq "$flag: that repository's token" "$T_TOKEN" tok-other
done
GH_REPO=other/tool gh_in "$https" issue list
assert_eq "GH_REPO" "$T_TOKEN" tok-other
GH_REPO=other/tool gh_in "$W/plain" issue list -R acme/app
assert_eq "-R over GH_REPO" "$T_TOKEN" tok-acme
gh_in "$https" issue view https://github.com/other/tool/issues/3
assert_eq "a repository URL argument" "$T_TOKEN" tok-other
gh_in "$https" issue comment 3 --body https://github.com/other/tool/issues/3
assert_eq "a URL that is a flag's text is not the repository" "$T_TOKEN" tok-acme
gh_in "$W/plain" api repos/other/tool/issues
assert_eq "gh api repos/<owner>/<repo>" "$T_TOKEN" tok-other
gh_in "$W/plain" api https://api.github.com/repos/acme/app
assert_eq "gh api with the full URL" "$T_TOKEN" tok-acme
gh_in "$scp" api 'repos/{owner}/{repo}/issues'
assert_eq "gh api placeholders: the remote" "$T_TOKEN" tok-other
gh_in "$W/plain" repo view other/tool
assert_eq "repo view <owner>/<repo>" "$T_TOKEN" tok-other
gh_in "$https" repo view --branch feature/x --json name other/tool
assert_eq "repo view: the repository after flags with values" "$T_TOKEN" tok-other
gh_in "$https" repo view --branch feature/x
assert_eq "repo view: a branch name is not a repository" "$T_TOKEN" tok-acme
gh_in "$https" repo view strange/repo
assert_eq "repo view of one outside the set: no token of the clone" "$T_TOKEN" "${GH_TOKEN-none}"

both=$(repo_dir both origin https://github.com/acme/app upstream https://github.com/other/tool)
gh_in "$both" issue list
assert_eq "upstream before origin" "$T_TOKEN" tok-other
git -C "$both" config remote.origin.gh-resolved base
gh_in "$both" issue list
assert_eq "the remote 'gh repo set-default' chose comes first" "$T_TOKEN" tok-acme
fork=$(repo_dir fork origin https://github.com/acme/app upstream https://github.com/strange/repo)
gh_in "$fork" issue list
assert_eq "a remote outside the set is passed over" "$T_TOKEN" tok-acme

# --- O9: as without the program
asis() {   # <name> <dir> <args...>
    local name=$1; shift
    gh_in "$@"
    assert_eq "$name: no token set" "$T_TOKEN" "${GH_TOKEN-none}"
    assert_eq "$name: silent" "$ERR" ""
}
asis "gh auth" "$https" auth status
GH_TOKEN=mine asis "GH_TOKEN set" "$https" issue list
GITHUB_TOKEN=mine asis "GITHUB_TOKEN set" "$https" issue list
GH_HOST=ghe.example.com asis "another host by GH_HOST" "$https" issue list
asis "a repository outside the set by -R, inside one of the set" "$https" issue list -R strange/repo
asis "a repository of another host" "$https" issue list -R ghe.example.com/acme/app
asis "no repository to be found" "$W/plain" issue list
other_host=$(repo_dir gitlab origin https://gitlab.com/acme/app.git)
asis "a remote of another host" "$other_host" issue list
mkdir -p "$HOME/.config/gh"
printf 'github.com:\n    user: me\n    oauth_token: hand\n' > "$HOME/.config/gh/hosts.yml"
asis "a login made by hand" "$https" issue list
printf 'ghe.example.com:\n    user: me\n' > "$HOME/.config/gh/hosts.yml"
gh_in "$https" issue list
assert_eq "a login to another host only: the token" "$T_TOKEN" tok-acme
mkdir -p "$W/ghconf"; printf 'github.com:\n    user: me\n' > "$W/ghconf/hosts.yml"
GH_CONFIG_DIR="$W/ghconf" asis "a login under GH_CONFIG_DIR" "$https" issue list
rm -f "$HOME/.config/gh/hosts.yml"
OUT=$(cd "$W/plain" && env -u HOME bash "$WRAP" issue list < /dev/null 2>&1); RC=$?
assert_eq "with no HOME it still runs gh" "$RC$OUT" 0

# --- O9: a listed repository without a usable token says why
status_file "repo=acme/app expires=2000-01-01T00:00:00Z" "repo=Other/Tool expires=$future" "repo=acme/unconfirmed missing=no-pipeline-confirmation"
gh_in "$https" issue list
assert_eq "an expired record: no token" "$T_TOKEN" none
assert_contains "it says it expired, and when" "$ERR" "expired at 2000-01-01T00:00:00Z"
assert_contains "and that an open entry renews it" "$ERR" "ai-sandbox"
assert_eq "gh still ran" "$RC" 0
gh_in "$W/plain" issue list -R acme/unconfirmed
assert_eq "a listed repository with no token" "$T_TOKEN" none
assert_contains "the reason is said" "$ERR" "no-pipeline-confirmation"
rm -f "$CREDS"
status_file "repo=acme/app missing=offline"
gh_in "$https" issue list
assert_contains "no delivery yet: the status says why" "$ERR" "offline"
rm -f "$W/status/credentials"
asis "no list, no set: gh as before" "$https" issue list

assert_eq "no status mount path of its own" "$(grep -c '/run/ai-sandbox' "$WRAP")" 0

# --- the two sides of one format: what the host's token issue writes is what the image reads
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"   # again: its paths follow the fake HOME
. "$REPO_ROOT/bin/ai/ai-sandbox-git.sh"
mkdir -p "$W/sdir" "$W/gh-state"
printf 'project|github|acme/app|.|prefix=agent/,default=merge,pipelines=issues:2026-01-02\nextra|github|acme/bare|bare|\n' > "$W/sdir/repos"
printf 'GITHUB_APP_CLIENT_ID=Iv1.stubclient\n' > "$AI_SANDBOX_ROOT/git-hosting"
openssl genrsa -out "$W/app-key.pem" 2048 >/dev/null 2>&1
export SECRET_STUB_KEY="$W/app-key.pem" CURL_STUB_STATE="$W/gh-state" CURL_STUB_INSTALLED="acme/app"
OLD_PATH=$PATH; export PATH="$REPO_ROOT/tests/ai-sandbox/stub-github:$PATH"
ai_sandbox_tokens_issue "$W/sdir"
PATH=$OLD_PATH
ai_sandbox_tokens_stream | bash "$STORE"
printf '%s' "$AI_SANDBOX_TOKEN_STATUS" > "$W/status/credentials"
assert_contains "the host's records are read" "$(bash "$STORE" get acme/app)" ghs_stubtoken_acme
gh_in "$https" issue list
assert_contains "and gh gets the token" "$T_TOKEN" ghs_stubtoken_acme
assert_eq "silently" "$ERR" ""
gh_in "$W/plain" issue list -R acme/bare
assert_eq "the host's line for a repository without one" "$T_TOKEN" none
assert_contains "is read as the reason" "$ERR" "missing=no-pipeline-confirmation"
rm -f "$CREDS" "$W/status/credentials" "$AI_SANDBOX_ROOT/git-hosting"

# --- O10: the image
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$W/plain" >"$T/create.log" 2>&1 || true
B="$AI_SANDBOX_ROOT/image/build"
for f in sandbox-gh sandbox-git-credentials; do
    assert_eq "the build context carries $f" "$(cmp -s "$B/$f" "$REPO_ROOT/bin/ai/image/$f" && echo same)" same
done
df=$(cat "$B/Dockerfile")
assert_contains "gh on PATH is the program" "$df" "COPY sandbox-gh /usr/local/bin/gh"
assert_contains "the store beside it" "$df" "COPY sandbox-git-credentials /usr/local/bin/sandbox-git-credentials"
assert_contains "gh is made executable, before the smoke test" "$df" "RUN chmod +x /usr/local/bin/gh"
assert_contains "and the store (in the chmod list)" "$df" "                /usr/local/bin/sandbox-git-credentials \\"
assert_contains "the build fails if another gh shadows it" "$df" '[ "$(command -v gh)" = /usr/local/bin/gh ]'

rm -rf "$T" "$W"
finish
