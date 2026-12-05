#!/usr/bin/env bash
# The gitleaks hooks must refuse a secret at commit and at push, let clean work
# through, and fail closed when gitleaks is missing. Needs gitleaks on PATH.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../ai-sandbox/harness.sh"

command -v gitleaks >/dev/null || { echo "gitleaks is required on PATH to run this suite" >&2; exit 1; }

tmp=$(mktemp -d)
export HOME="$tmp/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# Composed at runtime so this file never contains a token-shaped literal.
secret="ghp_$(printf '%s' 'x7Kq9ZpL2mVb' 'R4tYw8NcD3sFh6JgA1eU')"
printf '# fixture\ntoken = "%s"\n' "$secret" > "$tmp/leaky"

git init -q --bare "$tmp/remote.git"
git init -q -b main "$tmp/work"
cd "$tmp/work" || exit 1
git config core.hooksPath "$REPO_ROOT/.githooks"
git remote add origin "$tmp/remote.git"

commit() { git commit -q -m "$1" >"$tmp/out" 2>&1; echo $?; }

# --- commit
echo clean > a.txt; git add a.txt
assert_eq "a clean file commits" "$(commit clean)" 0

cp "$tmp/leaky" leak.txt; git add leak.txt
rc=$(commit leak)
assert_ne "a staged secret is refused at commit" "$rc" 0
assert_contains "the file is named" "$(cat "$tmp/out")" "leak.txt"
assert_eq "the line is named" "$(grep -cE '^Line: +2$' "$tmp/out")" 1
assert_eq "the secret is redacted" "$(grep -c "$secret" "$tmp/out")" 0
git reset -q; rm leak.txt

# --- push
git push -q origin main >"$tmp/out" 2>&1
assert_eq "a clean push succeeds" "$?" 0

cp "$tmp/leaky" leak.txt; git add leak.txt
git commit -q --no-verify -m leak
git push origin main >"$tmp/out" 2>&1; rc=$?
assert_ne "a --no-verify commit with a secret is refused at push" "$rc" 0
assert_eq "the refused push left the remote untouched" \
    "$(git --git-dir="$tmp/remote.git" rev-parse main)" "$(git rev-parse main~1)"

# A new branch carries the leaking commit even though a later commit is clean.
git rm -q --cached leak.txt; rm leak.txt; git commit -q --no-verify -m "drop the leak"
git checkout -q -b feature
echo more > b.txt; git add b.txt
assert_eq "a clean commit on the new branch" "$(commit more)" 0
git push origin feature >"$tmp/out" 2>&1; rc=$?
assert_ne "a new branch with a secret in an earlier commit is refused" "$rc" 0
assert_eq "the new branch was not created on the remote" \
    "$(git --git-dir="$tmp/remote.git" branch --list feature | wc -l)" 0

# A ref deletion pushes no commits and must not be scanned or blocked.
git push -q --no-verify origin main:scratch >/dev/null 2>&1
git push origin --delete scratch >"$tmp/out" 2>&1
assert_eq "a ref deletion is not blocked" "$?" 0

# --- fail closed without gitleaks
nobin="$tmp/nobin"; mkdir -p "$nobin"
for t in git sh bash env dirname cat; do ln -s "$(command -v "$t")" "$nobin/$t"; done
git checkout -q main; echo c > c.txt; git add c.txt
PATH="$nobin" git commit -q -m nogl >"$tmp/out" 2>&1; rc=$?
assert_ne "commit is refused when gitleaks is missing" "$rc" 0
assert_contains "the message names the releases page" "$(cat "$tmp/out")" "github.com/gitleaks/gitleaks/releases"
assert_contains "the message names the sandbox rebuild" "$(cat "$tmp/out")" "create-ai-sandbox.sh"

# --- a gitleaks that errors is told apart from a finding, and still refuses
errbin="$tmp/errbin"; mkdir -p "$errbin"
printf '#!/bin/sh\necho "boom from stub" >&2\nexit 126\n' > "$errbin/gitleaks"; chmod +x "$errbin/gitleaks"
echo d > d.txt; git add d.txt
PATH="$errbin:$PATH" git commit -q -m err >"$tmp/out" 2>&1; rc=$?
assert_ne "commit is refused when gitleaks itself fails" "$rc" 0
assert_contains "the message says gitleaks failed" "$(cat "$tmp/out")" "gitleaks itself failed (exit 126)"
assert_contains "the tool's output is shown" "$(cat "$tmp/out")" "boom from stub"
assert_eq "a tool error is not reported as a secret" "$(grep -c 'secret found' "$tmp/out")" 0

# --- the Task: trailer check (commit-msg): advisory, never blocks
git reset -q; git checkout -q -f main; git clean -qfd
warn_txt="no 'Task: <key>' trailer"
tcommit() {   # <message> [git commit options]: commits an empty change; prints the exit status, output in $tmp/out
    local m=$1; shift
    git commit -q --allow-empty "$@" -m "$m" >"$tmp/out" 2>&1; echo $?
}
assert_eq "a commit with Task: in its last block succeeds" "$(tcommit "$(printf 'subject\n\nbody\n\nTask: k1')")" 0
assert_eq "and prints no warning" "$(grep -c "$warn_txt" "$tmp/out")" 0
assert_eq "a commit with no trailer succeeds" "$(tcommit nottrailer)" 0
assert_contains "and warns, naming the trailer" "$(cat "$tmp/out")" "$warn_txt"
assert_contains "and names git commit --amend" "$(cat "$tmp/out")" "git commit --amend"
assert_contains "and says to ignore it for a task-less commit" "$(cat "$tmp/out")" "serves no task"
assert_eq "a Task: line in the middle counts as missing" "$(tcommit "$(printf 'subject\n\nTask: k1\n\nfooter without trailer')")" 0
assert_contains "so it warns" "$(cat "$tmp/out")" "$warn_txt"
assert_eq "a Task: trailer with a Co-Authored-By block after it is silent" "$(tcommit "$(printf 'subject\n\nTask: k1\nCo-Authored-By: A <a@a>')")" 0
assert_eq "silent" "$(grep -c "$warn_txt" "$tmp/out")" 0
assert_eq "a Task: trailer in its own block before the attribution block counts as missing" "$(tcommit "$(printf 'subject\n\nTask: k1\n\nCo-Authored-By: A <a@a>\nClaude-Session: s')")" 0
assert_contains "so it warns" "$(cat "$tmp/out")" "$warn_txt"
assert_eq "a Task: line in the attribution block, beside Co-Authored-By, succeeds" "$(tcommit "$(printf 'subject\n\nbody\n\nTask: k1\nCo-Authored-By: A <a@a>\nClaude-Session: s')")" 0
assert_eq "and prints no warning" "$(grep -c "$warn_txt" "$tmp/out")" 0
assert_eq "a fixup! commit succeeds" "$(tcommit 'fixup! subject')" 0
assert_eq "and prints no warning" "$(grep -c "$warn_txt" "$tmp/out")" 0
assert_eq "a squash! commit succeeds" "$(tcommit 'squash! subject')" 0
assert_eq "and prints no warning" "$(grep -c "$warn_txt" "$tmp/out")" 0
assert_eq "an amend! commit succeeds" "$(tcommit 'amend! subject')" 0
assert_eq "and prints no warning" "$(grep -c "$warn_txt" "$tmp/out")" 0
# a comment-only message is refused by git itself before the hook; run the hook on the file
printf '# only a comment\n# another\n' > "$tmp/comment-msg"
assert_eq "a comment-only message file exits 0" "$("$REPO_ROOT/.githooks/commit-msg" "$tmp/comment-msg" >"$tmp/out" 2>&1; echo $?)" 0
assert_eq "and prints nothing" "$(cat "$tmp/out")" ""
: > "$tmp/empty-msg"
assert_eq "an empty message file exits 0 with no output" "$("$REPO_ROOT/.githooks/commit-msg" "$tmp/empty-msg" 2>&1; echo $?)" 0
# git commit -v: the hook's message file holds the scissors line and the diff below the trailers
cat > "$tmp/ed-task" <<'ED'
#!/bin/sh
{ printf 'subject\n\nTask: k1\nCo-Authored-By: A <a@a>\n'; cat "$1"; } > "$1.t" && mv "$1.t" "$1"
ED
chmod +x "$tmp/ed-task"
echo verbose > v.txt; git add v.txt
assert_eq "a verbose commit with Task: in its attribution block succeeds" "$(GIT_EDITOR="$tmp/ed-task" git commit -q -v >"$tmp/out" 2>&1; echo $?)" 0
assert_eq "and prints no warning (the diff below the scissors line is not the last block)" "$(grep -c "$warn_txt" "$tmp/out")" 0
# a merge
git checkout -q -b side; git commit -q --allow-empty -m side-work; git checkout -q main; git commit -q --allow-empty -m main-work
git merge -q --no-ff --no-edit side >"$tmp/out" 2>&1; rc=$?
assert_eq "a merge commit succeeds" "$rc" 0
assert_eq "and prints no warning" "$(grep -c "$warn_txt" "$tmp/out")" 0
# merge with MERGE_HEAD pending: the hook skips it
git checkout -q -b side2; echo s2 > s2.txt; git add s2.txt; git commit -q -m s2; git checkout -q main
echo m2 > m2.txt; git add m2.txt; git commit -q -m m2
git merge -q --no-commit --no-ff side2 >/dev/null 2>&1
git commit -q -m "Merge side2" >"$tmp/out" 2>&1; rc=$?
assert_eq "a pending merge commits" "$rc" 0
assert_eq "and prints no warning" "$(grep -c "$warn_txt" "$tmp/out")" 0
# pre-commit still refuses a secret behind a valid trailer
cp "$tmp/leaky" leak.txt; git add leak.txt
assert_ne "a staged secret with a valid trailer is still refused" "$(git commit -q -m "$(printf 'x\n\nTask: k1')" >"$tmp/out" 2>&1; echo $?)" 0
assert_contains "by the secret scan" "$(cat "$tmp/out")" "leak.txt"
assert_eq "and no trailer warning is printed on a refusal" "$(grep -c "$warn_txt" "$tmp/out")" 0
git reset -q; rm -f leak.txt
# with gitleaks missing pre-commit refuses; the new hook is not what refuses
ln -sf "$(command -v grep)" "$nobin/grep"; ln -sf "$(command -v sed)" "$nobin/sed"
PATH="$nobin" git commit -q --allow-empty -m nogl2 >"$tmp/out" 2>&1; rc=$?
assert_ne "no gitleaks: the commit is refused" "$rc" 0
assert_contains "by the gitleaks hook" "$(cat "$tmp/out")" "github.com/gitleaks/gitleaks/releases"
assert_eq "not by the trailer check" "$(grep -c "$warn_txt" "$tmp/out")" 0

# failure paths: through .githooks/commit-msg and through the shim, always exit 0
shim="$tmp/shim-commit-msg"
printf 'subject without trailer\n' > "$tmp/nt-msg"
tt_run() {   # <hook> <path-extra> <message file>: prints "<exit>|<output>"
    local o; o=$(PATH="${2:+$2:}$PATH" "$1" "$3" 2>&1); echo "$?|$o"
}
stubgit="$tmp/stubgit"; mkdir -p "$stubgit"
cat > "$stubgit/git" <<STUB
#!/bin/sh
[ "\$1" = interpret-trailers ] && { echo "stub: interpret-trailers broke" >&2; exit 2; }
exec $(command -v git) "\$@"
STUB
chmod +x "$stubgit/git"
r=$(tt_run "$REPO_ROOT/.githooks/commit-msg" "$stubgit" "$tmp/nt-msg")
assert_eq "hook: a failing trailer parser exits 0" "${r%%|*}" 0
assert_eq "hook: and prints no warning it cannot back" "$(printf '%s' "$r" | grep -c "$warn_txt")" 0
r=$(tt_run "$REPO_ROOT/.githooks/commit-msg" "" "$tmp/no-such-msg")
assert_eq "hook: a missing message file exits 0" "${r%%|*}" 0
chmod 000 "$tmp/nt-msg"
r=$(tt_run "$REPO_ROOT/.githooks/commit-msg" "" "$tmp/nt-msg")
if [ "$(id -u)" != 0 ]; then assert_eq "hook: an unreadable message file exits 0" "${r%%|*}" 0; fi
chmod 644 "$tmp/nt-msg"
r=$(tt_run "$REPO_ROOT/.githooks/commit-msg" "" "")
assert_eq "hook: no argument exits 0" "${r%%|*}" 0
# the script absent: a checkout without it must not block (dispatcher exits 0, no output)
nohooks="$tmp/nodir"; mkdir -p "$nohooks/.githooks"; cp "$REPO_ROOT/.githooks/commit-msg" "$nohooks/.githooks/"
r=$(tt_run "$nohooks/.githooks/commit-msg" "" "$tmp/nt-msg")
assert_eq "hook: the script absent exits 0" "$r" "0|"
mkdir -p "$nohooks/bin/ai/image"; printf '#!/bin/sh\necho ran\n' > "$nohooks/bin/ai/image/task-trailer-check"
r=$(tt_run "$nohooks/.githooks/commit-msg" "" "$tmp/nt-msg")
assert_eq "hook: the script present but not executable is not run" "$r" "0|"
chmod +x "$nohooks/bin/ai/image/task-trailer-check"
r=$(tt_run "$nohooks/.githooks/commit-msg" "" "$tmp/nt-msg")
assert_eq "hook: the script present and executable is run (control)" "$r" "0|ran"

# the same failure paths through the shim the entrypoint installs (its text, with the script's path pointed at a fixture)
shim_src() { sed -n "/<<'TT_SHIM'/,/^TT_SHIM\$/p" "$REPO_ROOT/bin/ai/image/entrypoint.sh" | sed '1d;$d'; }
mkdir -p "$tmp/ttc-bin"
shim_src | sed "s#/usr/local/bin/task-trailer-check#$tmp/ttc-bin/task-trailer-check#" > "$shim"; chmod +x "$shim"
assert_contains "shim: the extracted shim carries the marker" "$(cat "$shim")" "ai-sandbox-task-trailer-shim"
r=$(tt_run "$shim" "" "$tmp/nt-msg")
assert_eq "shim: the script absent exits 0 with no output" "$r" "0|"
ln -s "$REPO_ROOT/bin/ai/image/task-trailer-check" "$tmp/ttc-bin/task-trailer-check"
r=$(tt_run "$shim" "" "$tmp/nt-msg")
assert_eq "shim: with the script it exits 0" "${r%%|*}" 0
assert_contains "shim: and warns" "$r" "$warn_txt"
printf 'subject\n\nTask: k\n' > "$tmp/t-msg"
assert_eq "shim: a trailer is silent" "$(tt_run "$shim" "" "$tmp/t-msg")" "0|"
r=$(tt_run "$shim" "$stubgit" "$tmp/nt-msg")
assert_eq "shim: a failing trailer parser exits 0" "${r%%|*}" 0
assert_eq "shim: with no warning it cannot back" "$(printf '%s' "$r" | grep -c "$warn_txt")" 0
assert_eq "shim: a missing message file exits 0" "$(tt_run "$shim" "" "$tmp/no-such-msg" | cut -d'|' -f1)" 0
chmod 000 "$tmp/nt-msg"
if [ "$(id -u)" != 0 ]; then assert_eq "shim: an unreadable message file exits 0" "$(tt_run "$shim" "" "$tmp/nt-msg" | cut -d'|' -f1)" 0; fi
chmod 644 "$tmp/nt-msg"
rm "$tmp/ttc-bin/task-trailer-check"; printf '#!/bin/sh\necho ran\n' > "$tmp/ttc-bin/task-trailer-check"
assert_eq "shim: a non-executable script is not run" "$(tt_run "$shim" "" "$tmp/nt-msg")" "0|"

# --- the gitleaks version the hooks and README name is the one the image installs
# Every copy of the version outside the generator must equal GITLEAKS_VERSION.
gl_ver=$(sed -n "s/^readonly GITLEAKS_VERSION='\(.*\)'$/\1/p" "$REPO_ROOT/bin/ai/create.d/image.sh")
gl_copies=$(grep -ohE 'v?[0-9]+\.[0-9]+\.[0-9]+' "$REPO_ROOT"/.githooks/* "$REPO_ROOT/README.md" | sed 's/^v//' | sort -u | tr '\n' ' ')
assert_eq "gitleaks version copies in .githooks and README.md equal GITLEAKS_VERSION" "$gl_copies" "$gl_ver "

cd /; rm -rf "$tmp"
finish
