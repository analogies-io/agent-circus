#!/usr/bin/env bash
# O-FIRST (C-BOOT "First install"): with no origin in installed/src.git, the installer reads the
# clone's .git/config, takes only https URLs without a user part and ssh URLs, stores the URL after
# the yes and before the export, and never changes an existing origin. The hosting remote is a local
# bare repository the host's git reaches through url.<base>.insteadOf, so no network is used.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

T=$(mktemp -d)
BASH_BIN=$(command -v bash)
fresh() {   # a fresh HOME with no installed revision, a git identity, no prompt
    fake_home >/dev/null
    rm -rf "$AI_SANDBOX_ROOT/installed" "$AI_SANDBOX_ROOT/bin"
    git config --global user.email t@example.com; git config --global user.name t
    git config --global init.defaultBranch main
    INST="$AI_SANDBOX_ROOT/installed"
}
# the hosting remote: one revision, plus a branch whose tree the export refuses (a symlink)
W="$T/w"; git init -q -b main "$W"; mkdir -p "$W/bin/ai" "$W/tools/pkg" "$W/tests/ai-sandbox"
printf '#!/bin/sh\n' > "$W/bin/ai/ai-sandbox-install"; chmod 0755 "$W/bin/ai/ai-sandbox-install"
printf 'lib\n' > "$W/bin/ai/ai-sandbox-lib.sh"; printf 'pkg\n' > "$W/tools/pkg/m.py"
printf '#!/bin/sh\n' > "$W/tests/ai-sandbox/run-tests.sh"; printf '#!/bin/sh\n' > "$W/verify-ai-sandbox-on-host.sh"
git -C "$W" add -A; git -C "$W" -c user.email=t@e -c user.name=t commit -q -m "first"
c1=$(git -C "$W" rev-parse HEAD)
git -C "$W" checkout -q -b bad; ln -s /etc/passwd "$W/bin/ai/link"; git -C "$W" add -A
git -C "$W" -c user.email=t@e -c user.name=t commit -q -m "a symlink"; git -C "$W" checkout -q main
ORIGIN="$T/origin.git"; git clone -q --bare "$W" "$ORIGIN"

# a clone: this tree's bin/ai (the installer under test) with a .git/config naming <url>
mkclone() {   # <dir> <url>
    mkdir -p "$1/bin"; cp -a "$REPO_ROOT/bin/ai" "$1/bin/ai"; cp -a "$REPO_ROOT/tools" "$1/tools"
    git init -q "$1"; [ -z "${2-}" ] || git -C "$1" config remote.origin.url "$2"
}
redirect() {   # <url> -> the local bare repository, for the host's git
    git config --global "url.$ORIGIN.insteadOf" "$1"
}
run() {   # <clone> [args...]: answer y (ANS), out/err in $T
    local c=$1; shift
    printf '%s' "${ANS-y}" | "$BASH_BIN" "$c/bin/ai/ai-sandbox-install" "$@" >"$T/out" 2>"$T/err"; echo $?
}
stored() { git --git-dir="$INST/src.git" config --get remote.origin.url 2>/dev/null || echo none; }
TODAY="no hosting remote is set"

# --- the forms that are taken: each installs and stores its URL -------------------------------
for url in https://example.test/o/r.git ssh://git@example.test/o/r.git git@example.test:o/r.git ssh://example.test:2222/o/r.git; do
    fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" "$url"; redirect "$url"
    rc=$(run "$C")
    assert_eq "$url: exit 0" "$rc" 0
    assert_eq "$url: the URL is stored as origin" "$(stored)" "$url"
    assert_eq "$url: the revision is installed" "$(readlink "$INST/current")" "rev/$c1"
    assert_contains "$url: the screen names the URL" "$(cat "$T/out")" "Hosting remote:      $url"
    assert_contains "$url: and the clone" "$(cat "$T/out")" "the clone $C"
    assert_eq "$url: the screen shows them above the revision" "$(grep -n -E 'Hosting remote|Revision to install' "$T/out" | sed -E 's/^[0-9]+:(Hosting remote|Revision to install).*/\1/' | tr '\n' '|')" "Hosting remote|Revision to install|"
done

# --- the classifier's edges (Q-2) ----------------------------------------------------------------------
kind() { ai_sandbox_origin_url_kind "$1"; }
assert_eq "an @ in an https path is a path character" "$(kind https://example.test/o/r@v.git)" https
assert_eq "https with a port and user-looking host:port@ is a user part" "$(kind https://host:443@evil/x)" userinfo
assert_eq "scp-like host:path@x reads as a user part (fails closed)" "$(kind github.com:o/r@v.git)" userinfo
assert_eq "an IPv6 literal is not taken" "$(kind 'https://[::1]/o/r')" other
assert_eq "a non-ASCII host is not taken" "$(kind 'https://exämple.test/o/r')" other
assert_eq "a host that starts with a dash is not taken (ssh://)" "$(kind ssh://-oProxyCommand/x)" other
assert_eq "a host that starts with a dash is not taken (scp-like)" "$(kind user@-host:x)" other
assert_eq "known case: a plain ssh URL" "$(kind ssh://host/x)" ssh
assert_eq "known case: a plain scp-like URL" "$(kind git@host:o/r.git)" ssh

# --- a decline stores nothing -------------------------------------------------------------------
fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" https://example.test/o/r.git; redirect https://example.test/o/r.git
rc=$(ANS=n run "$C")
assert_eq "declined: exit 1" "$rc" 1
assert_eq "declined: no origin stored" "$(stored)" none
rc=$(run "$C"); assert_eq "the next run reads the clone again and installs" "$rc/$(stored)" "0/https://example.test/o/r.git"

# --- the forms that are refused: nothing stored, nothing installed, the URL never printed -----------
refused() {   # <label> <url> <secret to look for> <expected text>
    fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" "$2"
    rc=$(run "$C")
    assert_eq "$1: exit 1" "$rc" 1
    assert_eq "$1: no origin stored" "$(stored)" none
    assert_no_file "$1: nothing installed" "$INST/current"
    assert_contains "$1: today's message with its git remote add line" "$(cat "$T/err")" "$TODAY"
    assert_contains "$1: the add line" "$(cat "$T/err")" "remote add origin <url>"
    assert_eq "$1: the URL is not printed" "$(cat "$T/out" "$T/err" | grep -c -F -e "$3")" 0
    [ -z "${4-}" ] || assert_contains "$1: says why" "$(cat "$T/err")" "$4"
}
refused "https token user" "https://TOKEN123@example.test/o/r.git" TOKEN123 "user part"
refused "https user and password" "https://user:secret456@example.test/o/r.git" secret456 "user part"
refused "ssh user part with a colon" "ssh://user:secret789@example.test/o/r.git" secret789 "user part"
refused "scp-like user part with a colon" "user:secret012@example.test:o/r.git" secret012 "user part"
refused "git://" "git://example.test/o/r.git" example.test ""
refused "ext transport" "ext::sh" "ext::sh" ""
refused "a space in the URL" "https://example.test/o r.git" "o r.git" ""
# local path and file://: today's message plus --from <top>
for url in "$ORIGIN" "file://$ORIGIN"; do
    refused "local $url" "$url" "$ORIGIN" "--from $T/c"
done

# --- a tree that is not a plain clone ---------------------------------------------------------------
fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" ""; rm -rf "$C/.git"
rc=$(run "$C"); assert_eq "no .git at all: today's message, exit 1" "$rc" 1
assert_contains "no .git: the message" "$(cat "$T/err")" "$TODAY"
# a linked worktree's .git file
fresh; M="$T/main"; rm -rf "$M" "$T/wt"; mkclone "$M" https://example.test/o/r.git; git -C "$M" add -A >/dev/null 2>&1
git -C "$M" -c user.email=t@e -c user.name=t commit -q -m x; git -C "$M" worktree add -q "$T/wt" -b wtb
cp -a "$M/bin" "$T/wt/" 2>/dev/null; [ -f "$T/wt/.git" ] && redirect https://example.test/o/r.git
rc=$(run "$T/wt"); assert_eq "a linked worktree (.git is a file): exit 1" "$rc" 1
assert_contains "and today's message" "$(cat "$T/err")" "$TODAY"
assert_eq "no origin stored" "$(stored)" none
# .git/config a link into a place a sandbox writes
fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" ""; proj="$T/proj"; mkdir -p "$proj" "$AI_SANDBOX_ROOT/p-agent"
printf '%s\n' "$proj" > "$AI_SANDBOX_ROOT/p-agent/project-path"
printf '[remote "origin"]\n\turl = https://example.test/o/r.git\n' > "$proj/config"
rm -f "$C/.git/config"; ln -s "$proj/config" "$C/.git/config"; redirect https://example.test/o/r.git
rc=$(run "$C"); assert_eq ".git/config is a link into a sandbox-writable place: exit 1" "$rc" 1
assert_contains "today's message" "$(cat "$T/err")" "$TODAY"
assert_eq "no origin stored" "$(stored)" none
# the same file, not a link, in a clone inside nothing writable: read (known case for the check above)
rm -f "$C/.git/config"; cp "$proj/config" "$C/.git/config"
rc=$(run "$C"); assert_eq "known case: the same config as a plain file is read: exit 0" "$rc" 0

# --- an existing origin is never changed ------------------------------------------------------------
fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" https://example.test/other/r.git
mkdir -p "$INST"; git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
rc=$(run "$C")
assert_eq "an existing origin: used, exit 0" "$rc" 0
assert_eq "and unchanged" "$(stored)" "$ORIGIN"
assert_eq "the screen does not name the clone's URL" "$(grep -c 'Hosting remote:' "$T/out")" 0

# --- the fetch fails: no origin stored ----------------------------------------------------------------
fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" https://unreachable.test/o/r.git; redirect https://unreachable.test/o/r.git
git config --global "url.$T/nowhere.git.insteadOf" https://unreachable.test/o/r.git
git config --global --unset "url.$ORIGIN.insteadOf"
rc=$(run "$C")
assert_eq "an https fetch that fails: exit 1" "$rc" 1
assert_contains "the fetch failed" "$(cat "$T/err")" "the fetch failed"
assert_eq "no origin stored" "$(stored)" none
assert_no_file "nothing installed" "$INST/current"
assert_eq "no ssh advice for https" "$(grep -c 'ssh-agent' "$T/err")" 0
fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" git@unreachable.test:o/r.git
git config --global "url.$T/nowhere.git.insteadOf" git@unreachable.test:o/r.git
rc=$(run "$C")
assert_eq "an ssh fetch that fails: exit 1" "$rc" 1
assert_contains "names the ssh-agent way out" "$(cat "$T/err")" "ssh-agent"
assert_contains "and the clone's set-url" "$(cat "$T/err")" "git -C $C remote set-url origin <url>"
assert_eq "no origin stored" "$(stored)" none

# --- interrupted after the yes: the origin is present ------------------------------------------------------
fresh; C="$T/c"; rm -rf "$C"; mkclone "$C" https://example.test/o/r.git; redirect https://example.test/o/r.git
rc=$(run "$C" bad)
assert_eq "an export that fails after the yes: exit 1" "$rc" 1
assert_contains "it failed in the export" "$(cat "$T/err")" "not a plain file"
assert_eq "the origin the user confirmed is stored" "$(stored)" https://example.test/o/r.git
assert_no_file "and nothing was switched" "$INST/current"

chmod -R u+w "$AI_SANDBOX_ROOT" 2>/dev/null; rm -rf "$T"
finish
