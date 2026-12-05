#!/usr/bin/env bash
# ai-knowledge check-sizes and the render's size warning (O21, O22): the budgets are the constants of the
# SIZE_ block in bin/ai/ai-knowledge, read from there so the boundaries follow the code.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
AIK="$REPO_ROOT/bin/ai/ai-knowledge"
const() { sed -n "s/^$1=//p" "$AIK" | head -1 | tr -d '"'; }
E=$(const SIZE_E); EL=$(const SIZE_E_LEAD)
agy_core=$(( $(const SIZE_L_GLOBAL_AGY) * 9 / 10 - E - $(const SIZE_P_AGY) ))
cc_core=$(( $(const SIZE_L_GLOBAL_CLAUDE) * 9 / 10 - E - $(const SIZE_P_CLAUDE) ))
cx_core=$(( $(const SIZE_L_GLOBAL_CODEX) * 9 / 10 - E - $(const SIZE_P_CODEX) ))
agy_lead=$(( $(const SIZE_L_LEAD_AGY) * 9 / 10 - EL ))
cx_lead=$(( $(const SIZE_L_LEAD_CODEX) * 9 / 10 - EL ))
cc_lead=$(( $(const SIZE_L_LEAD_CLAUDE) * 9 / 10 - EL ))
agy_role=$(( $(const SIZE_L_ROLE_AGY_NATIVE) * 9 / 10 ))
cx_paste=$(( $(const SIZE_L_ROLE_CODEX_PASTE) * 9 / 10 ))

bytes() { head -c "$1" /dev/zero | tr '\0' 'a'; }
repo="$tmp/repo"
mkrepo() {   # <core bytes> <lead bytes, 0 = no lead skill> <role file> <role bytes>
    rm -rf "$repo"; mkdir -p "$repo/rules" "$repo/roles"
    bytes "$1" > "$repo/rules/global.md"
    if [ "$2" -gt 0 ]; then mkdir -p "$repo/skills/lead-rules"; bytes "$2" > "$repo/skills/lead-rules/SKILL.md"; fi
    if [ -n "${3:-}" ]; then bytes "$4" > "$repo/roles/$3.md"; fi
}
run() {   # [AIK override]: sets rc, out, err
    out=$(bash "${1:-$AIK}" check-sizes --repo "$repo" 2>"$tmp/err"); rc=$?; err=$(cat "$tmp/err")
}
lines() { [ -n "$out" ] && printf '%s\n' "$out" | wc -l | tr -d ' ' || echo 0; }

mkrepo 1000 1000 planner 1000; run
assert_eq "O21: a repo within every budget exits 0" "$rc" 0
assert_eq "O21: and prints nothing" "$out" ""

# core
mkrepo "$agy_core" 0 planner 1000; run
assert_eq "O21: a core of exactly agy's budget exits 0" "$rc" 0
assert_eq "O21: with no output" "$out" ""
mkrepo $((agy_core + 1)) 0 planner 1000; run
assert_eq "O21: one byte more exits 1" "$rc" 1
assert_eq "O21: with one line" "$(lines)" 1
assert_eq "O21: naming layer, path, size, budget and agy" "$out" "breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, global file)"
mkrepo $((cc_core > agy_core ? agy_core + 1000 : 0)) 0 planner 1000; run
assert_eq "O21: a core between agy's budget and the others' names agy only" "$(printf '%s' "$out" | grep -c -e agy)/$(printf '%s' "$out" | grep -c -e 'Claude Code' -e codex)" "1/0"
mkrepo $((cx_core + 1)) 0 planner 1000; run
assert_eq "O21: a core over every budget gets one line per harness" "$(lines)" 3
assert_eq "O21: naming the three harnesses" "$(printf '%s\n' "$out" | sed 's/.*(\(.*\), global file)/\1/' | tr '\n' ',')" "Claude Code,codex,agy,"

# the formula on literals: floor(0.9 x 16,000) = 14,400, less the pinned E of 5,300
mkrepo 20000 0 planner 1000; run
assert_eq "O21: known case, agy's core budget in bytes" "$out" "breach core rules/global.md 20000 > 9100 bytes (agy, global file)"

# lead
mkrepo 1000 "$agy_lead" planner 1000; run
assert_eq "O21: a lead skill of exactly agy's budget exits 0" "$rc/$out" "0/"
mkrepo 1000 $((agy_lead + 1)) planner 1000; run
assert_eq "O21: one byte more names the lead layer and agy only" "$rc/$(lines)/$(printf '%s' "$out" | grep -c -e 'breach lead skills/lead-rules/SKILL.md' )/$(printf '%s' "$out" | grep -c -e '(agy,')" "1/1/1/1"
mkrepo 1000 $((cx_lead + 1)) planner 1000; run
assert_eq "O21: a lead skill past codex's budget names agy and codex, not Claude Code" "$(lines)/$(printf '%s' "$out" | grep -c 'Claude Code')" "2/0"
mkrepo 1000 $((cc_lead + 1)) planner 1000; run
assert_eq "O21: a lead skill over every budget gets one line per harness" "$(lines)" 3

# roles: one harness, one mechanism
mkrepo 1000 0 planner "$agy_role"; run
assert_eq "O21: a native role of exactly agy's budget exits 0" "$rc/$out" "0/"
mkrepo 1000 0 planner $((agy_role + 1)); run
assert_eq "O21: a role one byte over names agy's agent file only" "$out" "breach role roles/planner.md $((agy_role + 1)) > $agy_role bytes (agy, agent file, --agent)"
mkrepo 1000 0 scout $((agy_role + 1)); run
assert_eq "O21: a delegate role over agy's budget is checked by both agy mechanisms, not codex" "$(lines)/$(printf '%s' "$out" | grep -c -e codex -e 'Claude Code')" "2/0"
mkrepo 1000 0 scout $((cx_paste + 1)); run
assert_eq "O21: a delegate role over codex's paste budget names codex's -c mechanism" "$(printf '%s\n' "$out" | grep -c 'codex, role through -c, ai-delegate')" 1
mkrepo 1000 0 planner $((cx_paste + 1)); run
assert_eq "O21: a non-delegate role is not checked against codex's paste budget" "$(printf '%s' "$out" | grep -c codex)" 0
mkrepo 1000 0 README 900000; run
assert_eq "O21: roles/README.md is not a role" "$rc/$out" "0/"

# antigravity/rules is never checked; a missing lead skill is no breach
mkrepo 1000 0 planner 1000; mkdir -p "$repo/antigravity/rules"; bytes 2000000 > "$repo/antigravity/rules/planner.md"; run
assert_eq "O21: antigravity/rules is never checked" "$rc/$out" "0/"

# the delegate roles agree with ai-delegate's case line
dl=$(sed -n 's/^case "\$role" in \(.*\)) ;; \*) usage ;; esac$/\1/p' "$REPO_ROOT/bin/ai/image/ai-delegate" | tr '|' '\n' | sort | tr '\n' ' ')
assert_eq "O21: SIZE_DELEGATE_ROLES equals the roles of ai-delegate's case line" "$(const SIZE_DELEGATE_ROLES | tr ' ' '\n' | sort | tr '\n' ' ')" "$dl"
assert_ne "O21: that case line was found" "$dl" ""

# exit 2
rm -rf "$tmp/none"; mkdir "$tmp/empty"
out=$(bash "$AIK" check-sizes --repo "$tmp/none" 2>&1); rc=$?
assert_eq "O21: a missing directory exits 2" "$rc" 2
out=$(bash "$AIK" check-sizes --repo "$tmp/empty" 2>&1); rc=$?
assert_eq "O21: a directory that is no knowledge checkout exits 2" "$rc" 2
out=$(bash "$AIK" check-sizes --bogus 2>&1); rc=$?
assert_eq "O21: an unknown argument exits 2" "$rc" 2

# the agy native agent-file check is switched by SIZE_AGY_NATIVE_ROLES (a copy of the tool with the other state)
cp -r "$REPO_ROOT/bin/ai" "$tmp/aicopy"
sed -i 's/^SIZE_AGY_NATIVE_ROLES=yes$/SIZE_AGY_NATIVE_ROLES=no/' "$tmp/aicopy/ai-knowledge"
mkrepo 1000 0 planner $((agy_role + 1)); run "$tmp/aicopy/ai-knowledge"
assert_eq "O21: with the agy native check off a big non-delegate role is no breach" "$rc/$out" "0/"
sed -i 's/^SIZE_AGY_NATIVE_ROLES=no$/SIZE_AGY_NATIVE_ROLES=yes/' "$tmp/aicopy/ai-knowledge"
run "$tmp/aicopy/ai-knowledge"
assert_eq "O21: with it on the same role is a breach" "$rc" 1

# O22: the render warns and never blocks, with the verdict of check-sizes
main="$AI_KNOWLEDGE_ROOT/main"
render() { bash "$AIK" render >"$tmp/render.out" 2>"$tmp/render.err"; }
mkmain() {   # <core bytes>
    rm -rf "$main"; mkdir -p "$main/rules" "$main/roles"
    bytes "$1" > "$main/rules/global.md"
    printf -- '---\nname: planner\ndescription: d\n---\nbody\n' > "$main/roles/planner.md"
}
mkmain $((agy_core + 1)); render; rc=$?
assert_eq "O22: a main over budget renders with exit 0" "$rc" 0
assert_eq "O22: GLOBAL.md is written" "$(test -s "$AI_KNOWLEDGE_RENDER/GLOBAL.md" && echo yes)" yes
assert_contains "O22: stderr holds the breach line" "$(cat "$tmp/render.err")" "breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, global file)"
repo="$main"; run
assert_eq "O22: the render's breach lines are check-sizes' lines on the same main" "$(grep '^!! breach' "$tmp/render.err" | sed 's/^!! //')" "$out"
mkmain 1000; render; rc=$?
assert_eq "O22: a main within budget renders with exit 0" "$rc" 0
assert_eq "O22: and prints no breach line" "$(grep -c breach "$tmp/render.err")" 0

rm -rf "$tmp"
finish
