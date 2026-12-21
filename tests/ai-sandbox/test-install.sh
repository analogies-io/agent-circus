#!/usr/bin/env bash
# ai-sandbox-install (C-INSTALL): fetch from the hosting remote or, with --from, from a
# tree a sandbox can write through the confined git; show, ask, export the commit's bytes
# read-only as installed/rev/<commit>, switch installed/current by a rename.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

# The installer runs from a copy without .git: it reads the .git/config of the tree it runs from
# (first install), so the suite's result must not depend on the checkout it is run in.
T=$(mktemp -d)
mkdir -p "$T/tree/bin"; cp -a "$REPO_ROOT/bin/ai" "$T/tree/bin/ai"
INSTALL="$T/tree/bin/ai/ai-sandbox-install"
ROOTS=(bin/ai tools tests/ai-sandbox verify-ai-sandbox-on-host.sh)
REAL_GIT=$(command -v git)

new_home() {   # a fresh HOME with the stub docker, the host's git identity, no prompt
    fake_home >/dev/null
    # no revision installed yet: fake_home's install root is for the tests that need one
    rm -rf "$AI_SANDBOX_ROOT/installed" "$AI_SANDBOX_ROOT/bin"
    git config --global user.email t@example.com; git config --global user.name t
    git config --global init.defaultBranch main
}

# A work tree with the four roots and files outside them; commit() adds one commit.
mkwork() {   # <dir>
    git init -q "$1"
    mkdir -p "$1/bin/ai" "$1/tools/pkg" "$1/tests/ai-sandbox" "$1/docs"
    printf 'lib one\n' > "$1/bin/ai/ai-sandbox-lib.sh"
    printf '#!/bin/sh\necho one\n' > "$1/bin/ai/tool"; chmod 0755 "$1/bin/ai/tool"
    printf '#!/bin/sh\n' > "$1/bin/ai/ai-sandbox-install"; chmod 0755 "$1/bin/ai/ai-sandbox-install"   # an anchor
    printf 'pkg\n' > "$1/tools/pkg/m.py"
    printf '#!/bin/sh\n' > "$1/tests/ai-sandbox/run-tests.sh"; chmod 0755 "$1/tests/ai-sandbox/run-tests.sh"
    printf '#!/bin/sh\n' > "$1/verify-ai-sandbox-on-host.sh"; chmod 0755 "$1/verify-ai-sandbox-on-host.sh"
    printf 'readme\n' > "$1/README.md"; printf 'doc\n' > "$1/docs/d.md"
}
commit() {   # <dir> <message>
    git -C "$1" add -A && git -C "$1" commit -q --allow-empty -m "$2" && git -C "$1" rev-parse HEAD
}

# run the install; stdin is the answer (default y); out/err in $T
inst() {
    printf '%s' "${ANS-y}" | bash "$INSTALL" "$@" >"$T/out" 2>"$T/err"; echo $?
}
SRC() { printf '%s/installed/src.git' "$AI_SANDBOX_ROOT"; }
tree_sum() {   # <dir>: names, modes and bytes
    (cd "$1" && find . -printf '%m %p\n' | LC_ALL=C sort; find . -type f -exec sha256sum {} + | LC_ALL=C sort)
}
# <gitdir> <commit> <installed dir>: the dir holds exactly the commit's files under the four
# roots, with its bytes and executable bits (0 problems printed).
compare_rev() {
    local gd=$1 c=$2 d=$3 mode type oid path
    diff <(git --git-dir="$gd" ls-tree -r --name-only "$c" -- "${ROOTS[@]}" | LC_ALL=C sort) \
         <(cd "$d" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)
    while IFS=$'\t' read -r meta path; do
        read -r mode type oid <<<"$meta"
        cmp -s <(git --git-dir="$gd" cat-file blob "$oid") "$d/$path" || echo "bytes differ: $path"
        if [ "$mode" = 100755 ]; then [ -x "$d/$path" ] || echo "not executable: $path"; else [ ! -x "$d/$path" ] || echo "executable: $path"; fi
    done < <(git --git-dir="$gd" ls-tree -r "$c" -- "${ROOTS[@]}")
}

# ===========================================================================
# O4: the hosting remote
# ===========================================================================
new_home
W="$T/w"; mkwork "$W"
c1=$(commit "$W" "first revision")
printf 'lib two\n' > "$W/bin/ai/ai-sandbox-lib.sh"; printf 'new\n' > "$W/tools/pkg/new.py"
printf 'readme two\n' > "$W/README.md"; printf 'doc two\n' > "$W/docs/d.md"
c2=$(commit "$W" "second revision")
ORIGIN="$T/origin.git"; git clone -q --bare "$W" "$ORIGIN"
INST="$AI_SANDBOX_ROOT/installed"

# no src.git and no --from
rc=$(inst); err=$(cat "$T/err")$(cat "$T/out")
assert_eq "no hosting remote: exit 1" "$rc" 1
assert_eq "src.git was made as a bare repository" "$(git --git-dir="$INST/src.git" rev-parse --is-bare-repository)" true
assert_eq "with no remote" "$(git --git-dir="$INST/src.git" remote)" ""
assert_contains "the whole command that adds the remote is printed, <root> expanded" "$err" \
    "git --git-dir=$INST/src.git remote add origin <url>"
assert_no_file "nothing was switched" "$INST/current"
git --git-dir="$INST/src.git" remote add origin "$ORIGIN"

# first install, by object id
rc=$(inst "$c1")
assert_eq "first install: exit 0" "$rc" 0
assert_eq "installed/rev/<c1> holds exactly the commit's files, bytes and modes" \
    "$(compare_rev "$INST/src.git" "$c1" "$INST/rev/$c1")" ""
assert_eq "nothing in it is writable" "$(find "$INST/rev/$c1" -perm /222 | wc -l | tr -d ' ')" 0
assert_eq "current names the revision" "$(readlink "$INST/current")" "rev/$c1"
assert_eq "~/.ai-sandbox/bin is the link into the install root" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
assert_contains "stdout names the commit" "$(cat "$T/out")" "$c1"
assert_eq "and asks once" "$(grep -c 'Install it?' "$T/out")" 1
sum1=$(tree_sum "$INST/rev/$c1")

# declined
rc=$(ANS=n inst "$c2")
assert_eq "declined: exit 1" "$rc" 1
assert_eq "current still names c1" "$(readlink "$INST/current")" "rev/$c1"
assert_no_file "no rev/<c2>" "$INST/rev/$c2"

# an unknown branch
rc=$(inst nope)
assert_eq "an unknown branch name: exit 1" "$rc" 1
assert_contains "names the full ref" "$(cat "$T/err")" "refs/remotes/origin/nope"
assert_eq "current unchanged" "$(readlink "$INST/current")" "rev/$c1"

# no revision: main (c2)
rc=$(inst)
assert_eq "no revision given: exit 0" "$rc" 0
assert_eq "main is installed" "$(readlink "$INST/current")" "rev/$c2"
out=$(cat "$T/out")
assert_contains "the summary lists c2's subject" "$out" "second revision"
assert_contains "and the changed paths under the roots" "$out" "bin/ai/ai-sandbox-lib.sh"
assert_contains "including a new one" "$out" "tools/pkg/new.py"
assert_eq "and no path outside them" "$(printf '%s\n' "$out" | grep -cE 'README.md|docs/d.md')" 0
assert_eq "rev/<c2> holds exactly c2's files" "$(compare_rev "$INST/src.git" "$c2" "$INST/rev/$c2")" ""
assert_eq "rev/<c1> is unchanged" "$(tree_sum "$INST/rev/$c1")" "$sum1"

# the same revision again
rc=$(ANS= inst "$c2")
assert_eq "the same revision again: exit 0" "$rc" 0
assert_contains "says it is installed" "$(cat "$T/out")" "already installed"
assert_eq "and asks nothing" "$(grep -c 'Install it?' "$T/out")" 0

# an origin that cannot be reached
git --git-dir="$INST/src.git" remote set-url origin "$T/nowhere.git"
rc=$(inst "$c1")
assert_eq "an unreachable origin: exit 1" "$rc" 1
assert_eq "current unchanged" "$(readlink "$INST/current")" "rev/$c2"
git --git-dir="$INST/src.git" remote set-url origin "$ORIGIN"

# ===========================================================================
# The confirmation names what is installed and warns when the revision is not a fast-forward
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
W2="$T/w2"; mkwork "$W2"
d1=$(commit "$W2" "base revision")
d2=$(commit "$W2" "newer revision")
d3=$(commit "$W2" "newest revision")
git -C "$W2" branch old "$d1"
git -C "$W2" checkout -q -b side "$d1"; ds=$(commit "$W2" "side revision"); git -C "$W2" checkout -q main
ORIGIN2="$T/origin-rev.git"; git clone -q --bare "$W2" "$ORIGIN2"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN2"
short() { git -C "$W2" rev-parse --short "$1"; }
cdate() { git -C "$W2" show -s --format=%cs "$1"; }
WARN_OLDER='WARNING: this revision is OLDER than the installed one'
WARN_DIVERGED='WARNING: this revision is not based on the installed one'

rc=$(inst "$d2")
out=$(cat "$T/out")
assert_contains "first install: header names the id as asked and the source" "$out" "Revision to install: $d2 (from the hosting remote origin)"
assert_contains "first install: short id, date and subject" "$out" "$(short "$d2") $(cdate "$d2") newer revision"
assert_eq "first install: no warning" "$(grep -c WARNING "$T/out")" 0

# fast-forward to main (d3): header details, no warning
rc=$(ANS=n inst)
out=$(cat "$T/out")
assert_contains "fast-forward: header names the asked branch and the source" "$out" "Revision to install: main (from the hosting remote origin)"
assert_contains "fast-forward: the commit's short id, date and subject" "$out" "$(short "$d3") $(cdate "$d3") newest revision"
assert_contains "fast-forward: the installed commit's short id, date and subject" "$out" "Installed now:       $(short "$d2") $(cdate "$d2") newer revision"
assert_eq "fast-forward: no warning" "$(grep -c WARNING <<<"$out")" 0
rc=$(inst); assert_eq "main installed" "$(readlink "$INST/current")" "rev/$d3"

# downgrade: branch old (d1) while d3 is installed
rc=$(ANS=n inst old)
out=$(cat "$T/out")
assert_eq "downgrade: declined, exit 1" "$rc" 1
assert_contains "downgrade: header names the branch" "$out" "Revision to install: old (from the hosting remote origin)"
assert_contains "downgrade: the commit's short id, date and subject" "$out" "$(short "$d1") $(cdate "$d1") base revision"
assert_contains "downgrade: warning" "$out" "$WARN_OLDER"
assert_contains "downgrade: the removed commits are named" "$out" "  $(short "$d3") newest revision"
assert_contains "downgrade: both of them" "$out" "  $(short "$d2") newer revision"
assert_eq "downgrade: the warning comes before the question" "$(grep -n -E 'WARNING|Install it' "$T/out" | sed -E 's/^[0-9]+:(WARNING|Install it).*/\1/' | tr '\n' '|')" "WARNING|Install it|"
assert_eq "downgrade: current unchanged" "$(readlink "$INST/current")" "rev/$d3"
SAMPLE_DOWNGRADE=$out

# diverged: branch side
rc=$(ANS=n inst side)
out=$(cat "$T/out")
assert_contains "diverged: warning" "$out" "$WARN_DIVERGED"
assert_eq "diverged: not the older warning" "$(grep -c OLDER <<<"$out")" 0
assert_contains "diverged: the commit's own line" "$out" "$(short "$ds") $(cdate "$ds") side revision"
assert_contains "diverged: the commits the install removes" "$out" "  $(short "$d3") newest revision"
assert_contains "diverged: the commits the install adds" "$out" "Commits this install adds:"$'\n'"  $(short "$ds") side revision"

# the source is the --from directory
rc=$(ANS=n DOCKER_STUB_IMAGES="$(ai_sandbox_image_name base)" inst old --from "$W2")
out=$(cat "$T/out")
assert_contains "--from: the header names the directory" "$out" "Revision to install: old (from the directory $(readlink -f "$W2"))"
assert_contains "--from: a downgrade still warns" "$out" "$WARN_OLDER"
# the installed revision is not in src.git (src.git re-created): named, warned, not "nothing"
installed_id=$(readlink "$INST/current"); installed_id=${installed_id#rev/}
rm -rf "$INST/src.git"; git init -q --bare "$INST/src.git"; ORIGIN3="$T/origin-old.git"; git init -q --bare "$ORIGIN3"; git -C "$W2" push -q "$ORIGIN3" "$d1:refs/heads/main"   # holds no commit of the installed one
git --git-dir="$INST/src.git" remote add origin "$ORIGIN3"
rc=$(ANS=n inst)
out=$(cat "$T/out")
assert_contains "unresolvable installed: its bare id" "$out" "Installed now:       $installed_id"
assert_contains "unresolvable installed: warned that it cannot be compared" "$out" "WARNING: the installed revision is not in the local repository, so it cannot be compared"
assert_eq "unresolvable installed: not shown as nothing" "$(grep -c 'nothing' <<<"$out")" 0
SAMPLE_UNRESOLVABLE=$out

[ -n "${SHOW_SAMPLE-}" ] && printf '%s\n\n%s\n' "$SAMPLE_DOWNGRADE" "$SAMPLE_UNRESOLVABLE" >&2

# ===========================================================================
# O7: a partial export left by an interrupted run
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
mkdir -p "$INST/rev/.partial-$c2/bin/ai"; echo junk > "$INST/rev/.partial-$c2/bin/ai/junk"; chmod -R a-w "$INST/rev/.partial-$c2"
rc=$(inst "$c2")
assert_eq "a partial export of the commit is replaced: exit 0" "$rc" 0
assert_eq "and the result is the commit's files" "$(compare_rev "$INST/src.git" "$c2" "$INST/rev/$c2")" ""
assert_no_file "no partial directory is left" "$INST/rev/.partial-$c2"
body=$(sed -n '/^ai_sandbox_switch_link()/,/^}/p' "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh")
assert_contains "the installer switches current through that function" "$(cat "$INSTALL")" 'ai_sandbox_switch_link "rev/$COMMIT" "$CURRENT_LINK"'
assert_contains "the switch writes a new link beside current and renames it over" "$body" 'mv -T -- "$2.new" "$2"'
assert_eq "no step of the export writes into an existing rev/ directory" \
    "$(grep -c 'rm_tree "\$FINAL"\|> "\$FINAL' "$INSTALL")" 0

# ===========================================================================
# O6: the first install over today's layout
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
mkdir -p "$AI_SANDBOX_ROOT/bin/knowledge-seed"
printf 'old lib\n' > "$AI_SANDBOX_ROOT/bin/ai-sandbox-lib.sh"; printf 'old\n' > "$AI_SANDBOX_ROOT/bin/ai-sandbox"
printf 'seed\n' > "$AI_SANDBOX_ROOT/bin/knowledge-seed/README.md"
old_sum=$(tree_sum "$AI_SANDBOX_ROOT/bin")
BLOCK='# >>> dev-tools ai-sandbox helpers >>>
# Helpers for dev-tools/bin/ai/create-ai-sandbox.sh live in ~/.ai-sandbox/bin.
case ":$PATH:" in
    *":$HOME/.ai-sandbox/bin:"*) ;;
    *) PATH="$HOME/.ai-sandbox/bin:$PATH" ;;
esac
# <<< dev-tools ai-sandbox helpers <<<'
printf 'export A=1\n\n%s\nexport B=2\n' "$BLOCK" > "$HOME/.bashrc"
cp "$HOME/.bashrc" "$T/bashrc.before"
rc=$(inst "$c1")
assert_eq "first install over a directory of copies: exit 0" "$rc" 0
assert_eq "bin.pre-install holds the old files unchanged" "$(tree_sum "$AI_SANDBOX_ROOT/bin.pre-install")" "$old_sum"
assert_eq "~/.ai-sandbox/bin is the link" "$(readlink "$AI_SANDBOX_ROOT/bin")" "installed/current/bin/ai"
assert_contains "stdout names the old directory" "$(cat "$T/out")" "$AI_SANDBOX_ROOT/bin"
assert_contains "and where it went" "$(cat "$T/out")" "$AI_SANDBOX_ROOT/bin.pre-install"
assert_eq "~/.bashrc is byte-identical to before" "$(cmp "$HOME/.bashrc" "$T/bashrc.before" && echo same)" same
rc=$(inst "$c2")
assert_eq "a second install: exit 0" "$rc" 0
assert_eq "leaves bin.pre-install alone" "$(tree_sum "$AI_SANDBOX_ROOT/bin.pre-install")" "$old_sum"
# a HOME with no block gets exactly one, with the base's markers and text
new_home; INST="$AI_SANDBOX_ROOT/installed"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
printf 'export A=1\n' > "$HOME/.bashrc"
rc=$(inst "$c1")
assert_eq "no block yet: exit 0" "$rc" 0
assert_eq "exactly one block" "$(grep -c '^# >>> dev-tools ai-sandbox helpers >>>$' "$HOME/.bashrc")" 1
assert_eq "with the base's text" "$(sed -n '/^# >>> dev-tools/,/^# <<< dev-tools/p' "$HOME/.bashrc")" "$BLOCK"
assert_contains "and the user's own line kept" "$(cat "$HOME/.bashrc")" "export A=1"

# ===========================================================================
# O13: who still runs another revision
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
mk_sandbox() {   # <name> <tools mount source> <project>
    mkdir -p "$AI_SANDBOX_ROOT/$1"; printf '%s\n' "$3" > "$AI_SANDBOX_ROOT/$1/project-path"
    printf 'services:\n  s:\n    volumes:\n      - "%s:/home/dev/tools:ro"\n' "$2" > "$AI_SANDBOX_ROOT/$1/docker-compose.yml"
}
mk_sandbox up-agent "$AI_SANDBOX_ROOT/installed/current/tools" /work/up
mk_sandbox old-agent "/somewhere/tools" /work/old
mk_sandbox cur-agent "$AI_SANDBOX_ROOT/installed/current/tools" /work/cur
rc=$(DOCKER_STUB_PS=up-agent inst "$c1")
out=$(cat "$T/out")
assert_eq "the install with sandboxes about: exit 0" "$rc" 0
assert_contains "the running sandbox is named" "$out" "up-agent"
assert_contains "with stop and start advice" "$(grep 'up-agent' "$T/out")" "stop and start"
assert_contains "the stopped sandbox of another tools directory is named with its re-create command" "$out" \
    "create-ai-sandbox.sh /work/old"
assert_eq "a stopped current sandbox is not named" "$(grep -c 'cur-agent' "$T/out")" 0

# ===========================================================================
# O5: --from a tree a sandbox can write
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
S="$T/served"; mkwork "$S"
printf 'ignored\n' > "$S/bin/ai/ex-ignored"; printf 'id=$Format:%%H$\n' > "$S/bin/ai/subst.txt"; printf 'raw filtered\n' > "$S/tools/filtered.txt"
printf 'bin/ai/ex-ignored export-ignore\nbin/ai/subst.txt export-subst\ntools/filtered.txt filter=p4probe\n' > "$S/.gitattributes"
s1=$(commit "$S" "served one")
git -C "$S" tag v1
git -C "$S" branch feat
printf 'feature\n' > "$S/tools/feat.txt"; git -C "$S" checkout -q feat; s2=$(commit "$S" "served feature"); git -C "$S" checkout -q main
git -C "$S" checkout -q -b esc; printf 'e\n' > "$S/tools/e.txt"
s3=$(commit "$S" "$(printf 'escape \033[31mred\033[0m and\ttab')"); git -C "$S" checkout -q main
# a replace ref the served tree could use to change what a commit holds
git -C "$S" update-ref "refs/replace/$s1" "$s2"
sg() { GIT_NO_REPLACE_OBJECTS=1 git -C "$S" "$@"; }
mkdir -p "$AI_SANDBOX_ROOT/p-agent"; printf '%s\n' "$S" > "$AI_SANDBOX_ROOT/p-agent/project-path"
rec="$T/rec"; mkdir -p "$rec"; GITLOG="$T/git.log"; export GITLOG; : > "$GITLOG"
printf '#!/bin/sh\nprintf "%%s|%%s\\n" "$PWD" "$*" >> "$GITLOG"\nexec %s "$@"\n' "$REAL_GIT" > "$rec/git"; chmod +x "$rec/git"
git config --global filter.p4probe.smudge "touch $T/marker; cat"
img=$(ai_sandbox_image_name base)
id=$(ai_sandbox_project_id "$(readlink -f "$S")")
frominst() { PATH="$rec:$PATH" DOCKER_STUB_IMAGES="${IMAGES-$img}" inst --from "$S" "$@"; }

rc=$(frominst main)
assert_eq "--from, a branch name: exit 0" "$rc" 0
assert_eq "git never ran with its working directory in the served tree (the container's upload-pack aside)" \
    "$(grep "^$S[|/]" "$GITLOG" | grep -vc '|upload-pack ')" 0
assert_eq "src.git holds, of the served tree, only refs/from/<id>/heads/*" \
    "$(git --git-dir="$INST/src.git" for-each-ref --format='%(refname)' | grep -vc "^refs/from/$id/heads/")" 0
assert_eq "no served tag" "$(git --git-dir="$INST/src.git" for-each-ref refs/tags "refs/from/$id/tags" | wc -l | tr -d ' ')" 0
assert_eq "no served replace ref" "$(git --git-dir="$INST/src.git" for-each-ref refs/replace | wc -l | tr -d ' ')" 0
assert_eq "the branch name resolved to refs/from/<id>/heads/main" "$(git --git-dir="$INST/src.git" rev-parse "refs/from/$id/heads/main")" "$s1"
assert_eq "and installed that commit" "$(readlink "$INST/current")" "rev/$s1"
# attributes: all three files hold the commit's bytes, and the smudge filter did not run
for f in bin/ai/ex-ignored bin/ai/subst.txt tools/filtered.txt; do
    assert_eq "$f has the commit's bytes" "$(cmp "$INST/rev/$s1/$f" <(sg cat-file blob "$s1:$f") && echo same)" same
done
assert_no_file "the filter did not run" "$T/marker"
# known case for the method: git archive of the same commit applies the attributes
ar="$T/ar"; mkdir -p "$ar"; sg archive "$s1" | tar -x -C "$ar"
assert_ne "git archive expands export-subst" "$(cat "$ar/bin/ai/subst.txt")" "$(sg cat-file blob "$s1:bin/ai/subst.txt")"
assert_no_file "and omits the export-ignore file" "$ar/bin/ai/ex-ignored"
assert_file "and runs the smudge filter, so the marker above can appear" "$T/marker"
# a full object id of a served branch's commit
rc=$(frominst "$s2")
assert_eq "--from, a full object id of a served branch: exit 0" "$rc" 0
assert_eq "installs that commit" "$(readlink "$INST/current")" "rev/$s2"
# an escape character in a subject
rc=$(frominst esc)
out=$(cat "$T/out")
assert_contains "the summary shows the subject's text" "$out" "red"
assert_eq "no byte below 0x20 other than newline and tab reaches stdout" "$(printf '%s' "$out" | LC_ALL=C grep -c $'[\001-\010\013-\037]')" 0
assert_eq "the escape subject installed" "$(readlink "$INST/current")" "rev/$s3"
# no sandbox image
cur=$(readlink "$INST/current")
rc=$(IMAGES="" frominst main)
assert_eq "no sandbox image: exit 125" "$rc" 125
assert_eq "current unchanged" "$(readlink "$INST/current")" "$cur"

# ===========================================================================
# O19 (install half): no Python of the install reads the working directory (D27)
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
mkdir -p "$T/cwd"; printf 'import os\nopen(os.environ["MARKER"], "w").close()\n' > "$T/cwd/re.py"
printf 'export A=1\n' > "$HOME/.bashrc"
rm -f "$T/pymarker"
rc=$(cd "$T/cwd" && MARKER="$T/pymarker" inst "$c1")
assert_eq "first install from a directory holding re.py: exit 0" "$rc" 0
assert_contains "the block was written" "$(cat "$HOME/.bashrc")" "dev-tools ai-sandbox helpers"
assert_no_file "re.py of the working directory did not run (block written)" "$T/pymarker"
rc=$(cd "$T/cwd" && MARKER="$T/pymarker" inst "$c2")
assert_eq "second install, block present: exit 0" "$rc" 0
assert_no_file "re.py of the working directory did not run (block present)" "$T/pymarker"
# known case for the method: the same script run without -I does import it
printf 'import re\n' > "$T/imp.py"
(cd "$T/cwd" && MARKER="$T/pymarker" python3 - < "$T/imp.py")
assert_file "a Python run without -I from that directory runs re.py, so the marker can appear" "$T/pymarker"

# ===========================================================================
# Hostile trees and the display filter (design review I1, I2, L2)
# ===========================================================================
rawtree() {   # <gitdir> <mode> <name> <oid> ...: a tree object with the entries as given, no validation
    python3 -I -c '
import subprocess, sys
gd, a = sys.argv[1], sys.argv[2:]
data = b""
for i in range(0, len(a), 3):
    data += a[i].encode() + b" " + a[i+1].encode("utf-8", "surrogateescape") + b"\0" + bytes.fromhex(a[i+2])
print(subprocess.run(["git", "--git-dir=" + gd, "hash-object", "--literally", "-t", "tree", "-w", "--stdin"],
    input=data, capture_output=True, check=True).stdout.decode().strip())' "$@"
}
O2="$T/origin2.git"; git clone -q --bare "$W" "$O2"
gi() { git --git-dir="$O2" "$@"; }
blobw() { printf '%b' "$1" | gi hash-object -w --stdin; }
lib2=$(gi rev-parse "$c1:bin/ai/ai-sandbox-lib.sh"); tools2=$(gi rev-parse "$c1:tools")
benign=$(blobw 'echo benign\n'); evil=$(blobw 'echo EVIL\n')
dup_ai=$(rawtree "$O2" 100644 ai-sandbox-lib.sh "$lib2" 100755 tool "$benign" 100755 tool "$evil")
dup_bin=$(rawtree "$O2" 40000 ai "$dup_ai"); dup_root=$(rawtree "$O2" 40000 bin "$dup_bin" 40000 tools "$tools2")
cdup=$(gi commit-tree "$dup_root" -p "$c1" -m "dup entry")   # a branch names it only after c1 is installed
new_inst2() {   # a fresh HOME, c1 installed from O2
    new_home; INST="$AI_SANDBOX_ROOT/installed"
    inst "$c1" >/dev/null   # no hosting remote yet: the install makes src.git and refuses
    git --git-dir="$INST/src.git" remote add origin "$O2"
    inst "$c1" >/dev/null
}
new_inst2
gi update-ref refs/heads/dup "$cdup"
assert_eq "a new src.git has transfer.fsckObjects on" "$(git --git-dir="$INST/src.git" config transfer.fsckObjects)" true
rc=$(inst dup)
assert_eq "a commit whose tree lists a path twice: the fetch fails, exit 1" "$rc" 1
assert_eq "current unchanged" "$(readlink "$INST/current")" "rev/$c1"
assert_no_file "no rev/<commit>" "$INST/rev/$cdup"
assert_eq "the objects were not accepted into src.git" "$(git --git-dir="$INST/src.git" cat-file -e "$cdup" 2>/dev/null && echo present || echo absent)" absent
# with the setting off, the export itself refuses the second entry
git --git-dir="$INST/src.git" config transfer.fsckObjects false
rc=$(inst dup)
assert_eq "with fsckObjects off the export fails on the second entry, exit 1" "$rc" 1
assert_contains "naming the repeated path" "$(cat "$T/err")" "bin/ai/tool"
assert_eq "current unchanged" "$(readlink "$INST/current")" "rev/$c1"
assert_no_file "no rev/<commit>" "$INST/rev/$cdup"
assert_no_file "no partial directory" "$INST/rev/.partial-$cdup"
# known case for the method: the same tree without the repeat installs
ok_ai=$(rawtree "$O2" 100755 ai-sandbox-install "$benign" 100644 ai-sandbox-lib.sh "$lib2" 100755 tool "$benign")
ok_bin=$(rawtree "$O2" 40000 ai "$ok_ai"); ok_root=$(rawtree "$O2" 40000 bin "$ok_bin" 40000 tools "$tools2")
cok=$(gi commit-tree "$ok_root" -p "$c1" -m "single entry"); gi update-ref refs/heads/single "$cok"; gi update-ref -d refs/heads/dup
rc=$(inst single)
assert_eq "the same tree with the path once installs" "$rc" 0
assert_eq "with git's view of the file" "$(cat "$INST/rev/$cok/bin/ai/tool")" "echo benign"

# the display filter: C0, DEL, C1 (as UTF-8 and as a raw byte) and bidi controls are dropped
subj=$(printf 'subj \xc2\x9b2J c1 \xe2\x80\xaeRTL\xe2\x80\xac iso\xe2\x81\xa6 lrm\xe2\x80\x8e rlm\xe2\x80\x8f alm\xd8\x9c raw\x9bJ del\x7f end\tTAB')
cc=$(gi commit-tree "$(gi rev-parse "$c1^{tree}")" -p "$c1" -m "$subj"); gi update-ref refs/heads/ctl "$cc"
rc=$(ANS=n inst ctl)
out=$(cat "$T/out")
filtered=$(python3 -I -c '
import sys, unicodedata
t = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
bad = [hex(ord(c)) for c in t if (unicodedata.category(c) == "Cc" and c not in "\n\t") or "‪" <= c <= "‮" or "⁦" <= c <= "⁩" or c in "\u200e\u200f\u061c\ufffd"]
print(" ".join(bad))' "$T/out")
assert_eq "no control, bidi or undecodable code point reaches stdout" "$filtered" ""
assert_contains "the subject's text is kept" "$out" "subj 2J c1 RTL iso lrm rlm alm rawJ del end"
assert_contains "and its tab" "$out" $'end\tTAB'
# known case: the C0-only filter the install had passes the same subject's U+009B and U+202E
old=$(printf '%s' "$subj" | LC_ALL=C tr -d '\000-\010\013-\037\177')
assert_contains "the C0-only filter let U+009B through" "$old" $'\xc2\x9b'
assert_contains "and U+202E" "$old" $'\xe2\x80\xae'

# more than 50 commits: the summary says how many it left out
p=$c1; for i in $(seq 1 60); do p=$(gi commit-tree "$(gi rev-parse "$c1^{tree}")" -p "$p" -m "bulk $i"); done
gi update-ref refs/heads/many "$p"
rc=$(ANS=n inst many)
assert_eq "50 commits shown" "$(grep -c '^  [0-9a-f]* bulk [0-9]' "$T/out")" 50
assert_contains "and the 10 left out are counted" "$(cat "$T/out")" "10 older commits not shown"
rc=$(ANS=n inst ctl)
assert_eq "a short summary carries no such notice" "$(grep -c 'not shown' "$T/out")" 0

# ===========================================================================
# O6 (D32): ~/.bashrc that is not UTF-8, or cannot be written
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
printf 'export A=1\n# za\xbf\xf3\xb3\xe6 (latin-2)\n' > "$HOME/.bashrc"; cp "$HOME/.bashrc" "$T/b.before"
rc=$(inst "$c1")
assert_eq "a ~/.bashrc with bytes that are not UTF-8: exit 0" "$rc" 0
assert_eq "current switched" "$(readlink "$INST/current")" "rev/$c1"
assert_eq "every byte outside the block is unchanged" "$(head -c "$(wc -c < "$T/b.before")" "$HOME/.bashrc" | cmp - "$T/b.before" && echo same)" same
assert_contains "the block was written" "$(cat "$HOME/.bashrc")" "dev-tools ai-sandbox helpers"
# unreadable: refused before anything is switched or moved
new_home; INST="$AI_SANDBOX_ROOT/installed"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$ORIGIN"
mkdir -p "$AI_SANDBOX_ROOT/bin"; printf 'old\n' > "$AI_SANDBOX_ROOT/bin/ai-sandbox"
printf 'export A=1\n' > "$HOME/.bashrc"; chmod 000 "$HOME/.bashrc"
if [ "$(id -u)" = 0 ]; then
    echo "# skipped: running as root, where mode 000 does not make a file unreadable"
    chmod 644 "$HOME/.bashrc"
else
rc=$(inst "$c1")
assert_eq "a ~/.bashrc that cannot be read: exit 1" "$rc" 1
assert_no_file "current was not created" "$INST/current"
assert_eq "~/.ai-sandbox/bin is still the directory of copies" "$([ -d "$AI_SANDBOX_ROOT/bin" ] && [ ! -L "$AI_SANDBOX_ROOT/bin" ] && echo dir)" dir
assert_no_file "nothing was moved aside" "$AI_SANDBOX_ROOT/bin.pre-install"
assert_no_file "and no revision was exported" "$INST/rev/$c1"
chmod 644 "$HOME/.bashrc"
rc=$(inst "$c1")
assert_eq "known case: the same install with a readable file succeeds" "$rc" 0
fi

# ===========================================================================
# D31: --from takes a repository's top level and no link below its stamped project
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
S2="$T/proj"; mkwork "$S2"; sc1=$(commit "$S2" "proj one")
qd=$(ai_sandbox_dir_for "$(readlink -f "$S2")"); mkdir -p "$qd"; printf '%s\n' "$(readlink -f "$S2")" > "$qd/project-path"
img=$(ai_sandbox_image_name base)
fromrun() { DOCKER_STUB_IMAGES="$img" inst --from "$@"; }
nodocker() { assert_eq "$1: the docker log holds no run" "$(grep -c '^run ' "$DOCKER_STUB_LOG")" 0; }
: > "$DOCKER_STUB_LOG"
rc=$(fromrun "$S2/tools" main)
assert_eq "--from a subdirectory of the repository: exit 1" "$rc" 1
nodocker "a subdirectory"
assert_no_file "nothing installed" "$INST/current"
ln -s "$S2" "$S2/tools/self"
rc=$(fromrun "$S2/tools/self" main)
assert_eq "--from a path through a link below its stamped project: exit 1" "$rc" 1
nodocker "a link below the project"
# a stamp written in logical form (through a user's link, as an older create's pwd wrote it)
new_home; INST="$AI_SANDBOX_ROOT/installed"
mkdir -p "$T/real/proj" "$T/other"; ln -s real "$T/ln"
git init -q -b main "$T/other"; git -C "$T/other" commit -q --allow-empty -m other
ln -s "$T/other" "$T/real/proj/evil"
qd=$(ai_sandbox_dir_for "$T/ln/proj"); mkdir -p "$qd"; printf '%s\n' "$T/ln/proj" > "$qd/project-path"
: > "$DOCKER_STUB_LOG"
rc=$(DOCKER_STUB_IMAGES="$img" inst --from "$T/ln/proj/evil" main)
assert_eq "--from through a link below a project stamped in logical form: exit 1" "$rc" 1
nodocker "a logical stamp"
# known case: the same project stamped in physical form is refused too
rm -rf "$qd"; qd=$(ai_sandbox_dir_for "$T/real/proj"); mkdir -p "$qd"; printf '%s\n' "$T/real/proj" > "$qd/project-path"
rc=$(DOCKER_STUB_IMAGES="$img" inst --from "$T/real/proj/evil" main)
assert_eq "the physical stamp refuses the same link" "$rc" 1
new_home; INST="$AI_SANDBOX_ROOT/installed"
qd=$(ai_sandbox_dir_for "$(readlink -f "$S2")"); mkdir -p "$qd"; printf '%s\n' "$(readlink -f "$S2")" > "$qd/project-path"
mkdir -p "$T/hostlinks"; ln -s "$S2" "$T/hostlinks/proj"
rc=$(fromrun "$T/hostlinks/proj" main)
assert_eq "--from the repository through a link above the stamped project: exit 0" "$rc" 0
assert_eq "it installed the repository's commit" "$(readlink "$INST/current")" "rev/$sc1"

# ===========================================================================
# Settings entries: the host's ~/.claude/settings.json gets the statusLine and the
# SessionStart lead-rules-hook entries when absent, never overwrites a different one.
# ===========================================================================
S3="$T/settwork"; mkwork "$S3"; set_c1=$(commit "$S3" "settings one")
SETTINGS() { printf '%s/.claude/settings.json' "$HOME"; }
pj() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2]),sort_keys=True))' "$(SETTINGS)" "$1"; }
HOOK_CMD='~/.ai-sandbox/bin/lead-rules-hook'
STATUS_JSON='{"command": "~/.ai-sandbox/bin/context-statusline", "refreshInterval": 10, "type": "command"}'
IDLE_HOOKS='"Stop": [{"hooks": [{"type": "command", "command": "~/.ai-sandbox/bin/idle-handover stop"}]}], "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "~/.ai-sandbox/bin/idle-handover prompt"}]}]'
set_install() { rm -rf "$AI_SANDBOX_ROOT/installed/current" "$AI_SANDBOX_ROOT/installed/rev"; DOCKER_STUB_IMAGES="$(ai_sandbox_image_name base)" inst --from "$S3" main; }
nbak() { find "$HOME/.claude" -maxdepth 1 -name 'settings.json.bak*' | wc -l | tr -d ' '; }

# no ~/.claude at all: created, both entries
new_home
rc=$(set_install)
assert_eq "no settings file: install exit 0" "$rc" 0
# the idle handover: Stop runs in the background (asyncRewake) with a timeout above the idle time, UserPromptSubmit kills it
assert_eq "no settings file: Stop entry is the idle-handover timer" "$(pj '[h["command"] for e in d["hooks"]["Stop"] for h in e["hooks"]]')" '["~/.ai-sandbox/bin/idle-handover stop"]'
assert_eq "no settings file: Stop entry runs asyncRewake" "$(pj 'd["hooks"]["Stop"][0]["hooks"][0]["asyncRewake"]')" 'true'
assert_eq "no settings file: Stop timeout exceeds the idle time" \
    "$(python3 -I -c 'import json,sys; sys.path.insert(0, sys.argv[2]); from tools.idle_handover.idle_handover import IDLE_SECONDS; print(json.load(open(sys.argv[1]))["hooks"]["Stop"][0]["hooks"][0]["timeout"] > IDLE_SECONDS)' "$(SETTINGS)" "$REPO_ROOT")" True
assert_eq "no settings file: UserPromptSubmit entry kills it" "$(pj '[h["command"] for e in d["hooks"]["UserPromptSubmit"] for h in e["hooks"]]')" '["~/.ai-sandbox/bin/idle-handover prompt"]'
assert_eq "no settings file: statusLine written" "$(pj 'd["statusLine"]')" "$STATUS_JSON"
assert_eq "no settings file: hook entry written" "$(pj 'd["hooks"]["SessionStart"]')" \
    '[{"hooks": [{"command": "'"$HOOK_CMD"'", "type": "command"}]}]'
assert_eq "no settings file: no backup (nothing to back up)" "$(nbak)" 0
assert_contains "the summary names the settings change" "$(cat "$T/out")" 'settings.json'
# a second run (another revision) changes nothing: bytes equal, no new backup
before=$(sha256sum "$(SETTINGS)")
set_c2=$(commit "$S3" "settings two")
rc=$(set_install)
assert_eq "second run: exit 0" "$rc" 0
assert_eq "second run: file unchanged" "$(sha256sum "$(SETTINGS)")" "$before"
assert_eq "second run: no backup written" "$(nbak)" 0

# existing file with other keys, no statusLine, no hooks: keys kept, backup holds the old bytes
new_home; mkdir -p "$HOME/.claude"
printf '{"model": "opus", "permissions": {"allow": ["Bash(ls)"]}, "env": {"A": "1"}}' > "$(SETTINGS)"
old=$(cat "$(SETTINGS)")
rc=$(set_install)
assert_eq "other keys: install exit 0" "$rc" 0
assert_eq "other keys: model kept" "$(pj 'd["model"]')" '"opus"'
assert_eq "other keys: permissions kept" "$(pj 'd["permissions"]')" '{"allow": ["Bash(ls)"]}'
assert_eq "other keys: env kept" "$(pj 'd["env"]')" '{"A": "1"}'
assert_eq "other keys: statusLine added" "$(pj 'd["statusLine"]')" "$STATUS_JSON"
assert_eq "other keys: one backup" "$(nbak)" 1
assert_eq "other keys: the backup holds the bytes before the change" \
    "$(cat "$HOME"/.claude/settings.json.bak*)" "$old"

# a different statusLine is kept with a warning; the hook entry is still added
new_home; mkdir -p "$HOME/.claude"
printf '{"statusLine": {"type": "command", "command": "my-line"}}\n' > "$(SETTINGS)"
rc=$(set_install)
assert_eq "different statusLine: install exit 0" "$rc" 0
assert_eq "different statusLine: kept" "$(pj 'd["statusLine"]')" '{"command": "my-line", "type": "command"}'
assert_contains "different statusLine: warned" "$(cat "$T/out" "$T/err")" 'statusLine'
assert_eq "different statusLine: hook added" "$(pj 'len(d["hooks"]["SessionStart"])')" 1

# an existing SessionStart list: kept, our entry appended once; a same-command entry is not doubled
new_home; mkdir -p "$HOME/.claude"
printf '{"hooks": {"SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "mine"}]}], "Stop": [{"hooks": []}]}}' > "$(SETTINGS)"
rc=$(set_install)
assert_eq "hook list: install exit 0" "$rc" 0
assert_eq "hook list: own entry first, ours appended" "$(pj '[h["hooks"][0]["command"] for h in d["hooks"]["SessionStart"]]')" '["mine", "'"$HOOK_CMD"'"]'
assert_eq "hook list: the user's own Stop entry kept first, ours appended" "$(pj '[d["hooks"]["Stop"][0], d["hooks"]["Stop"][1]["hooks"][0]["command"]]')" '[{"hooks": []}, "~/.ai-sandbox/bin/idle-handover stop"]'
before=$(sha256sum "$(SETTINGS)"); commit "$S3" "settings three" >/dev/null
rc=$(set_install)
assert_eq "hook list: second run does not double the entry" "$(pj 'len(d["hooks"]["SessionStart"])')" 2
assert_eq "hook list: second run leaves the file as it was" "$(sha256sum "$(SETTINGS)")" "$before"
new_home; mkdir -p "$HOME/.claude"
printf '{"hooks": {"SessionStart": [{"matcher": "clear", "hooks": [{"type": "command", "command": "%s"}]}], %s}, "statusLine": %s}' "$HOOK_CMD" "$IDLE_HOOKS" "$STATUS_JSON" > "$(SETTINGS)"
before=$(sha256sum "$(SETTINGS)")
rc=$(set_install)
assert_eq "same command elsewhere in the list: file untouched" "$(sha256sum "$(SETTINGS)")" "$before"
assert_eq "same command elsewhere in the list: no backup" "$(nbak)" 0
# the user's own spelling of the same program (absolute path, $HOME) counts as present
for spelling in "/home/u/.ai-sandbox/bin/lead-rules-hook" '$HOME/.ai-sandbox/bin/lead-rules-hook'; do
    new_home; mkdir -p "$HOME/.claude"
    printf '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "%s"}]}], "Stop": [{"hooks": [{"type": "command", "command": "%s stop"}]}], "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "%s prompt"}]}]}, "statusLine": %s}' "$spelling" "${spelling%lead-rules-hook}idle-handover" "${spelling%lead-rules-hook}idle-handover" "$STATUS_JSON" > "$(SETTINGS)"
    before=$(sha256sum "$(SETTINGS)")
    rc=$(set_install)
    assert_eq "own spelling $spelling: file untouched" "$(sha256sum "$(SETTINGS)")" "$before"
    assert_eq "own spelling $spelling: no backup" "$(nbak)" 0
done
# the two idle-handover events are decided separately: only the missing one is added
new_home; mkdir -p "$HOME/.claude"
printf '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "%s"}]}], "Stop": [{"hooks": [{"type": "command", "command": "/home/u/.ai-sandbox/bin/idle-handover stop"}]}]}, "statusLine": %s}' "$HOOK_CMD" "$STATUS_JSON" > "$(SETTINGS)"
rc=$(set_install)
assert_eq "own Stop entry kept alone, UserPromptSubmit added" "$(pj '[len(d["hooks"]["Stop"]), len(d["hooks"]["UserPromptSubmit"])]')" '[1, 1]'
# an idle-handover command with another subcommand is not ours
new_home; mkdir -p "$HOME/.claude"
printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "/x/.ai-sandbox/bin/idle-handover prompt"}]}]}}' > "$(SETTINGS)"
rc=$(set_install)
assert_eq "idle-handover with another subcommand under Stop is not ours: entry appended" "$(pj 'len(d["hooks"]["Stop"])')" 2
# a different program with a similar name is not ours
new_home; mkdir -p "$HOME/.claude"
printf '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "/x/.ai-sandbox/bin/lead-rules-hook-other"}]}]}}' > "$(SETTINGS)"
rc=$(set_install)
assert_eq "a similarly named command is not ours: entry appended" "$(pj 'len(d["hooks"]["SessionStart"])')" 2

# invalid JSON: left byte for byte, clear error, the install itself still succeeds
new_home; mkdir -p "$HOME/.claude"
printf '{"model": "opus",,}\n' > "$(SETTINGS)"
before=$(sha256sum "$(SETTINGS)")
rc=$(set_install)
assert_eq "invalid JSON: the install is done but the finish names the file: exit 4" "$rc" 4
assert_eq "invalid JSON: the revision is installed" "$(readlink "$AI_SANDBOX_ROOT/installed/current")" "rev/$(git -C "$S3" rev-parse HEAD)"
assert_eq "invalid JSON: the file is untouched" "$(sha256sum "$(SETTINGS)")" "$before"
assert_contains "invalid JSON: the error names the file and says it is not valid JSON" "$(cat "$T/err")" 'not valid JSON'
assert_eq "invalid JSON: no backup" "$(nbak)" 0
# a top-level value that is not an object is the same case
printf '[1]\n' > "$(SETTINGS)"; before=$(sha256sum "$(SETTINGS)")
rc=$(set_install)
assert_eq "top-level array: file untouched, finding left: exit 4" "$(sha256sum "$(SETTINGS)")/$rc" "$before/4"
# hooks of the wrong shape: warned, file untouched for that entry
new_home; mkdir -p "$HOME/.claude"
printf '{"hooks": {"SessionStart": "x"}}\n' > "$(SETTINGS)"
rc=$(set_install)
assert_eq "SessionStart not a list: kept" "$(pj 'd["hooks"]["SessionStart"]')" '"x"'
assert_contains "SessionStart not a list: warned" "$(cat "$T/err")" 'SessionStart'
assert_eq "SessionStart not a list: statusLine still added" "$(pj 'd["statusLine"]["refreshInterval"]')" 10

# a symlinked settings file stays a link; the target is changed and keeps its mode
new_home; mkdir -p "$HOME/.claude" "$T/linktarget"
printf '{"model": "opus"}\n' > "$T/linktarget/s.json"; chmod 640 "$T/linktarget/s.json"
ln -s "$T/linktarget/s.json" "$(SETTINGS)"
rc=$(set_install)
assert_eq "symlinked settings: still a link" "$([ -L "$(SETTINGS)" ] && echo link)" link
assert_eq "symlinked settings: the target got the entry" "$(pj 'd["statusLine"]["refreshInterval"]')" 10
assert_eq "symlinked settings: the target keeps its mode" "$(stat -c %a "$T/linktarget/s.json")" 640
# a directory it cannot write: no traceback, file untouched, install exit 0
new_home; mkdir -p "$HOME/.claude"; printf '{"model": "opus"}\n' > "$(SETTINGS)"
before=$(sha256sum "$(SETTINGS)"); chmod 555 "$HOME/.claude"
rc=$(set_install); chmod 755 "$HOME/.claude"
assert_eq "unwritable settings dir: file untouched, finding left: exit 4" "$(sha256sum "$(SETTINGS)")/$rc" "$before/4"
assert_eq "unwritable settings dir: no traceback" "$(grep -c Traceback "$T/err")" 0

# ===========================================================================
# O-ANCHOR (C-BOOT "Repair"): one lib test decides whether a rev/<commit> is installed
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
WA="$T/wa"; mkwork "$WA"; a1=$(commit "$WA" "anchor one"); printf 'x\n' > "$WA/tools/pkg/more.py"; a2=$(commit "$WA" "anchor two")
OA="$T/origin-a.git"; git clone -q --bare "$WA" "$OA"
git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$OA"
rc=$(inst "$a1"); assert_eq "anchors: first install" "$rc" 0
assert_eq "the lib test accepts a whole export" "$(ai_sandbox_rev_installed "$INST/rev/$a1" && echo yes || echo no)" yes
assert_eq "and refuses a missing directory" "$(ai_sandbox_rev_installed "$INST/rev/nope" && echo yes || echo no)" no
for anchor in tools bin/ai/ai-sandbox-install; do
    chmod -R u+w "$INST/rev/$a1"; rm -rf "$INST/rev/$a1/$anchor"; chmod -R a-w "$INST/rev/$a1"
    assert_eq "without $anchor the lib test refuses" "$(ai_sandbox_rev_installed "$INST/rev/$a1" && echo yes || echo no)" no
    # a decline leaves the install root as it was, and the revision is not "already installed"
    before=$(tree_sum "$INST")
    rc=$(ANS=n inst "$a1")
    assert_eq "$anchor missing, declined: exit 1" "$rc" 1
    assert_eq "$anchor missing: asked, not 'already installed'" "$(grep -c 'Install it?' "$T/out")/$(grep -c 'already installed' "$T/out")" "1/0"
    assert_eq "$anchor missing, declined: the install root is as it was" "$(tree_sum "$INST")" "$before"
    rc=$(inst "$a1")
    assert_eq "$anchor missing, yes: exit 0" "$rc" 0
    assert_eq "$anchor missing: the revision is whole again" "$(compare_rev "$INST/src.git" "$a1" "$INST/rev/$a1")" ""
    assert_eq "$anchor missing: one damaged directory beside it" "$(ls -d "$INST"/rev/.damaged-"$a1".* | wc -l | tr -d ' ')" 1
    assert_eq "$anchor missing: current names the revision" "$(readlink "$INST/current")" "rev/$a1"
    chmod -R u+w "$INST"/rev/.damaged-*; rm -rf "$INST"/rev/.damaged-*
done
# two damages of the same commit within one second get two names
for i in 1 2; do
    chmod -R u+w "$INST/rev/$a1"; rm -rf "$INST/rev/$a1/tools"; chmod -R a-w "$INST/rev/$a1"
    rc=$(inst "$a1"); assert_eq "damage $i of the same commit: exit 0" "$rc" 0
done
assert_eq "two damaged directories with distinct names" "$(ls -d "$INST"/rev/.damaged-"$a1".* | wc -l | tr -d ' ')" 2
chmod -R u+w "$INST"/rev/.damaged-*; rm -rf "$INST"/rev/.damaged-*
# a damaged revision that is not the current one is not reused either
rc=$(inst "$a2"); assert_eq "second revision installed" "$rc" 0
chmod -R u+w "$INST/rev/$a1"; rm -rf "$INST/rev/$a1/tools"; chmod -R a-w "$INST/rev/$a1"
rc=$(inst "$a1"); assert_eq "a damaged old revision is exported again: exit 0" "$rc" 0
assert_eq "and whole" "$(compare_rev "$INST/src.git" "$a1" "$INST/rev/$a1")" ""

# ===========================================================================
# O-LOCKI (C-BOOT "Concurrent runs"): prerequisites before the lock, one install lock
# ===========================================================================
new_home; INST="$AI_SANDBOX_ROOT/installed"
mkdir -p "$INST"; git init -q --bare "$INST/src.git"; git --git-dir="$INST/src.git" remote add origin "$OA"
BASH_BIN=$(command -v bash)
for missing in git python3 flock; do
    pd="$T/path-no-$missing"; mkdir -p "$pd"
    for c in bash env dirname readlink basename mktemp rm mv ln mkdir apt-get cat sed grep tr id date find sort cut head tail wc sleep touch chmod printf tee stat realpath uname hostname python3 git flock docker; do
        [ "$c" = "$missing" ] || { p=$(command -v "$c" 2>/dev/null) && ln -sf "$p" "$pd/$c"; }
    done
    ln -sf "$REPO_ROOT/tests/ai-sandbox/stub/docker" "$pd/docker"
    rm -rf "$INST/.lock"
    before=$(tree_sum "$AI_SANDBOX_ROOT")
    printf 'y\n' | PATH="$pd" "$BASH_BIN" "$INSTALL" "$a1" >"$T/out" 2>"$T/err"; rc=$?
    assert_eq "no $missing: exit 1" "$rc" 1
    assert_contains "no $missing: named" "$(cat "$T/err")" "'$missing'"
    assert_contains "no $missing: with its package" "$(cat "$T/err")" "apt install"
    assert_eq "no $missing: nothing changed (no lock file either)" "$(tree_sum "$AI_SANDBOX_ROOT")" "$before"
done
# a held lock: a second run changes nothing and exits 1
before=$(tree_sum "$AI_SANDBOX_ROOT")
flock "$INST/.lock" sleep 4 & HOLDER=$!
for _ in $(seq 1 50); do [ -e "$INST/.lock" ] && break; sleep 0.1; done
sleep 0.3
rc=$(inst "$a1")
assert_eq "a held install lock: exit 1" "$rc" 1
assert_contains "naming the reason" "$(cat "$T/err")" "another ai-sandbox-install is running"
assert_no_file "and installing nothing" "$INST/current"
assert_no_file "no revision directory" "$INST/rev/$a1"
wait $HOLDER
# the lock is free once the run is over, and a child that outlives the run does not hold it
cat > "$T/outlive-docker" <<EOS
#!/usr/bin/env bash
# a docker whose 'ps' leaves a child behind that outlives the installer
if [ "\${1:-}" = ps ]; then ( sleep 3 ) >/dev/null 2>&1 & fi
exec "$REPO_ROOT/tests/ai-sandbox/stub/docker" "\$@"
EOS
mkdir -p "$T/outlive"; cp "$T/outlive-docker" "$T/outlive/docker"; chmod +x "$T/outlive/docker"
mkdir -p "$AI_SANDBOX_ROOT/x-agent"; printf 'services:\n' > "$AI_SANDBOX_ROOT/x-agent/docker-compose.yml"
rc=$(PATH="$T/outlive:$PATH" inst "$a1")
assert_eq "an install with a lingering child: exit 0" "$rc" 0
assert_eq "the lock is free while the child still runs" "$(flock -n "$INST/.lock" true && echo free || echo held)" free
sleep 3.2

rm -rf "$T"
finish
