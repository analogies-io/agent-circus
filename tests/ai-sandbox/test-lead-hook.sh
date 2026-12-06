#!/usr/bin/env bash
# P46: the SessionStart hook program bin/ai/lead-rules-hook. With the skill file present it
# prints one short line naming the skill; with it absent, dangling or its directory missing
# it prints nothing; exit 0 in every case; no byte of the skill is copied.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

hook="$REPO_ROOT/bin/ai/lead-rules-hook"
# run <home>: the program's stdout in $out, its status in $rc; stdin is closed (it is never read)
run() { out=$(HOME="$1" bash "$hook" </dev/null 2>"$t/err"; echo "rc=$?"); rc=${out##*rc=}; out=${out%rc=*}; }

fake_home >/dev/null; t="$FAKE_HOME_DIR"
skill_dir() { mkdir -p "$1/.agents/skills/lead-rules"; }

# the skill is present: one line, at most 400 bytes, names the skill
h1="$t/h1"; skill_dir "$h1"; printf -- '---\nname: lead-rules\n---\nbody\n' > "$h1/.agents/skills/lead-rules/SKILL.md"
run "$h1"
assert_eq "with the skill the status is 0" "$rc" 0
assert_eq "with the skill the output is one line" "$(printf '%s' "$out" | wc -l)" 1
assert_eq "the line is at most 400 bytes" "$([ "$(printf '%s' "$out" | wc -c)" -le 400 ] && echo yes)" yes
assert_contains "the line names the skill lead-rules" "$out" 'lead-rules'
assert_eq "the line ends with a newline and nothing follows" "$(printf '%s' "$out" | tail -c1 | od -An -tx1 | tr -d " ")" "0a"

# a 20,000-byte skill body: the same line, no byte of the layer copied
h2="$t/h2"; skill_dir "$h2"
{ printf -- '---\nname: lead-rules\n---\n'; head -c 20000 /dev/zero | tr '\0' 'Q'; echo; } > "$h2/.agents/skills/lead-rules/SKILL.md"
run "$h2"; out2=$out
assert_eq "a large skill gives the same output" "$out2" "$out"
run "$h1"
assert_eq "the large skill's line equals the small one's" "$out2" "$out"
assert_eq "no body byte reaches the output" "$(printf '%s' "$out2" | grep -c Q)" 0

# stdin is not read: a closed or absent stdin changes nothing
out3=$(HOME="$h1" bash "$hook" <&- 2>/dev/null); assert_eq "with stdin closed the output is the same" "$out3" "${out%$'\n'}"

# empty states: nothing printed, status 0
h3="$t/h3"; mkdir -p "$h3/.agents/skills/lead-rules"                      # directory, no file
run "$h3"; assert_eq "no file: zero bytes" "$(printf '%s' "$out" | wc -c)" 0; assert_eq "no file: status 0" "$rc" 0
h4="$t/h4"; skill_dir "$h4"; ln -s "$t/nowhere" "$h4/.agents/skills/lead-rules/SKILL.md"
run "$h4"; assert_eq "dangling symlink: zero bytes" "$(printf '%s' "$out" | wc -c)" 0; assert_eq "dangling symlink: status 0" "$rc" 0
h5="$t/h5"; mkdir -p "$h5"
run "$h5"; assert_eq ".agents missing: zero bytes" "$(printf '%s' "$out" | wc -c)" 0; assert_eq ".agents missing: status 0" "$rc" 0
h6="$t/h6"; skill_dir "$h6"; mkdir "$h6/.agents/skills/lead-rules/SKILL.md"
run "$h6"; assert_eq "a directory in place of the file: zero bytes" "$(printf '%s' "$out" | wc -c)" 0; assert_eq "a directory in place of the file: status 0" "$rc" 0
h7="$t/h7"; skill_dir "$h7"; : > "$h7/.agents/skills/lead-rules/SKILL.md"; chmod 000 "$h7/.agents/skills/lead-rules/SKILL.md"
if [ "$(id -u)" -ne 0 ]; then run "$h7"; assert_eq "an unreadable file: zero bytes" "$(printf '%s' "$out" | wc -c)" 0; assert_eq "an unreadable file: status 0" "$rc" 0; fi
chmod 644 "$h7/.agents/skills/lead-rules/SKILL.md"

# the skill reached through a link (the render's wiring may link it) still counts
h8="$t/h8"; skill_dir "$h8"; mkdir -p "$t/real"; : > "$t/real/f.md"; ln -s "$t/real/f.md" "$h8/.agents/skills/lead-rules/SKILL.md"
run "$h8"; assert_contains "a link to a readable file counts as present" "$out" 'lead-rules'

finish
