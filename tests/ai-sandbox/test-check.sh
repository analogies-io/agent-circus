#!/usr/bin/env bash
# ai-knowledge check and the render's size warning (O21, O22): the budgets are the constants of the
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
    out=$(bash "${1:-$AIK}" check --repo "$repo" 2>"$tmp/err"); rc=$?; err=$(cat "$tmp/err")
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
assert_eq "P24: one byte more is a warning for agy only, exit 0" "$rc/$(lines)/$(printf '%s' "$out" | grep -c -e '^warn lead skills/lead-rules/SKILL.md' )/$(printf '%s' "$out" | grep -c -e '(agy,')" "0/1/1/1"
assert_eq "P24: the warning names the layer's size and agy's budget" "$out" "warn lead skills/lead-rules/SKILL.md $((agy_lead + 1)) > $agy_lead bytes (agy, skill file read by path); Q3 for the lead layer is re-asked after phase 2"
mkrepo 1000 $((cx_lead + 1)) planner 1000; run
assert_eq "P24: a lead skill past codex's budget is a breach for codex and a warning for agy, not Claude Code" "$rc/$(lines)/$(printf '%s' "$out" | grep -c 'Claude Code')/$(printf '%s' "$out" | grep -c '^breach lead.*(codex,')/$(printf '%s' "$out" | grep -c '^warn lead.*(agy,')" "1/2/0/1/1"
mkrepo 1000 $((cc_lead + 1)) planner 1000; run
assert_eq "P24: a lead skill over every budget gets one line per harness, the agy one a warning" "$rc/$(lines)/$(printf '%s' "$out" | grep -c '^breach lead')/$(printf '%s' "$out" | grep -c '^warn lead')" "1/3/2/1"

# roles: one harness, one mechanism
mkrepo 1000 0 planner "$agy_role"; run
assert_eq "O21: a native role of exactly agy's budget exits 0" "$rc/$out" "0/"
mkrepo 1000 0 planner $((agy_role + 1)); run
assert_eq "P23: a role one byte over agy's budget only is unavailable there, exit 0" "$rc/$out" "0/unavailable role roles/planner.md $((agy_role + 1)) > $agy_role bytes (agy, agent file, --agent)"
mkrepo 1000 0 scout $((agy_role + 1)); run
assert_eq "P23: a delegate role over agy's budget is a breach by both agy mechanisms, not codex" "$rc/$(lines)/$(printf '%s' "$out" | grep -c '^breach role')/$(printf '%s' "$out" | grep -c -e codex -e 'Claude Code')" "1/2/2/0"
mkrepo 1000 0 second-reviewer $((agy_role + 1)); run
assert_eq "P23: second-reviewer is a delegate role" "$rc" 1
cc_role=$(( $(const SIZE_L_ROLE_CLAUDE_NATIVE) * 9 / 10 ))
mkrepo 1000 0 planner $((cc_role + 1)); run
assert_eq "P23: a role over every harness's budget has a breach line for Claude Code and codex and is unavailable on agy" "$rc/$(printf '%s' "$out" | grep -c '^breach role.*Claude Code')/$(printf '%s' "$out" | grep -c '^breach role.*codex')/$(printf '%s' "$out" | grep -c '^unavailable role.*agy')" "1/1/1/1"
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

# P21: the selection table
sel="skills/lead-rules/role-selection.md"
mksel() {   # <body of the file>; the repo has roles planner and scout
    mkrepo 1000 0 planner 1000; bytes 1000 > "$repo/roles/scout.md"
    mkdir -p "$repo/skills/lead-rules"; printf '%s\n' "$1" > "$repo/$sel"
}
table='Kinds:
- Planner: planner.
- Scout: scout.

| Situation | Role |
|---|---|
| plan a phase | planner |
| a scouting job | `scout` |'
mksel "$table"; run
assert_eq "P21: a consistent table exits 0 with no output" "$rc/$out" "0/"
mksel "$(printf '%s\n' "$table" | sed '/scouting job/d')"; run
assert_eq "P21: a role file absent from the table is a breach naming it" "$rc/$out" "1/breach selection roles/scout.md is in no row of $sel"
mksel "$table
| a ghost job | ghost |"; run
assert_eq "P21: a row naming no role file is a breach naming it" "$rc/$out" "1/breach selection $sel row names no role file: ghost"
mksel "| Situation | Role |
|---|---|
| plan a phase | planner |
| scout | scout |
| a role | planner |"; run
assert_eq "P21: a role in two rows is fine (one row at least)" "$rc/$out" "0/"
mksel "Kinds:
| Planner | planner |
| Scout | scout |
| Situation | Role |
|:---|---:|
| plan a phase | planner |"; run
assert_eq "P21: a table-shaped line above the Situation header is no row; scout is missing" "$rc/$out" "1/breach selection roles/scout.md is in no row of $sel"
mksel "$table"; bytes 1000 > "$repo/roles/README.md"; run
assert_eq "P21: roles/README.md needs no row" "$rc/$out" "0/"
sel_budget=$(( $(const SIZE_L_LEAD_AGY) * 9 / 10 ))
mksel "$table"; pad=$(( sel_budget - $(wc -c < "$repo/$sel") )); bytes "$pad" | tr 'a' ' ' >> "$repo/$sel"; run
assert_eq "P21: a table of exactly B_sel bytes exits 0" "$rc/$out" "0/"
printf " " >> "$repo/$sel"; run
assert_eq "P21: one byte over B_sel is a breach naming size, budget and agy" "$rc/$out" "1/breach selection $sel $((sel_budget + 1)) > $sel_budget bytes (agy, file read by path)"

# exit 2
rm -rf "$tmp/none"; mkdir "$tmp/empty"
out=$(bash "$AIK" check --repo "$tmp/none" 2>&1); rc=$?
assert_eq "O21: a missing directory exits 2" "$rc" 2
out=$(bash "$AIK" check --repo "$tmp/empty" 2>&1); rc=$?
assert_eq "O21: a directory that is no knowledge checkout exits 2" "$rc" 2
out=$(bash "$AIK" check --bogus 2>&1); rc=$?
assert_eq "O21: an unknown argument exits 2" "$rc" 2

# the agy native agent-file check is switched by SIZE_AGY_NATIVE_ROLES (a copy of the tool with the other state)
cp -r "$REPO_ROOT/bin/ai" "$tmp/aicopy"
sed -i 's/^SIZE_AGY_NATIVE_ROLES=yes$/SIZE_AGY_NATIVE_ROLES=no/' "$tmp/aicopy/ai-knowledge"
mkrepo 1000 0 planner $((agy_role + 1)); run "$tmp/aicopy/ai-knowledge"
assert_eq "O21: with the agy native check off a big non-delegate role is no finding" "$rc/$out" "0/"
sed -i 's/^SIZE_AGY_NATIVE_ROLES=no$/SIZE_AGY_NATIVE_ROLES=yes/' "$tmp/aicopy/ai-knowledge"
run "$tmp/aicopy/ai-knowledge"
assert_eq "O21: with it on the same role is unavailable on agy" "$rc/$(printf '%s' "$out" | grep -c '^unavailable role')" "0/1"

# O22: the render warns and never blocks, with the verdict of check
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
assert_eq "O22: the render's breach lines are check's lines on the same main" "$(grep '^!! breach' "$tmp/render.err" | sed 's/^!! //')" "$out"
mkmain 1000; render; rc=$?
assert_eq "O22: a main within budget renders with exit 0" "$rc" 0
assert_eq "O22: and prints no breach line" "$(grep -c breach "$tmp/render.err")" 0

# P22: the seeded-repository guard and the refusal (both keyed on role-selection.md)
mkmain 1000; render
assert_eq "P22: a main within budget renders" "$?" 0
sum_before=$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md")
mkmain $((agy_core + 1)); render; rc=$?
assert_eq "P22a: no role-selection.md and a core over agy's budget: the render still exits 0" "$rc" 0
assert_contains "P22a: and prints the breach with the !! prefix" "$(cat "$tmp/render.err")" "!! breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, global file)"
assert_ne "P22a: and renders the new core" "$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md")" "$sum_before"
mkmain 1000; render
sum_before=$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md"); ls -R "$AI_KNOWLEDGE_RENDER" > "$tmp/tree-before"
mkmain $((agy_core + 1)); mkdir -p "$main/skills/lead-rules"; printf '| Situation | Role |\n|---|---|\n| any | planner |\n' > "$main/$sel"
render; rc=$?
assert_eq "P22b: with role-selection.md the same core refuses the render, exit 1" "$rc" 1
assert_eq "P22b: the previous GLOBAL.md is byte-identical" "$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md")" "$sum_before"
assert_eq "P22b: and the render tree is unchanged" "$(ls -R "$AI_KNOWLEDGE_RENDER" | diff - "$tmp/tree-before" >/dev/null && echo same)" same
assert_contains "P22b: the output names the layer, its size, its budget and the harness" "$(cat "$tmp/render.err")" "breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, global file)"
assert_contains "P22b: and says the render is refused" "$(cat "$tmp/render.err")" "refus"
assert_eq "P22b: no temporary render directory is left" "$(ls -d "$AI_SANDBOX_ROOT"/shared/.knowledge-render.* 2>/dev/null | wc -l | tr -d ' ')" 0
mkmain 1000; mkdir -p "$main/skills/lead-rules"; printf '| Situation | Role |\n|---|---|\n| any | planner |\n' > "$main/$sel"
bytes $((agy_lead + 1)) > "$main/skills/lead-rules/SKILL.md"; render; rc=$?
printf '| Situation | Role |\n|---|---|\n| any | planner |\n' > "$main/$sel"
assert_eq "P24: the lead layer over agy only is no refusal" "$rc" 0
assert_contains "P24: the render prints the warning" "$(cat "$tmp/render.err")" "!! warn lead skills/lead-rules/SKILL.md"
bash "$AIK" render >/dev/null 2>"$tmp/render.err"
mkmain 1000; mkdir -p "$main/skills/lead-rules"; printf '| Situation | Role |\n|---|---|\n| any | planner |\n' > "$main/$sel"
bytes $((cx_lead + 1)) > "$main/skills/lead-rules/SKILL.md"; render; rc=$?
assert_eq "P24: the lead layer over codex's budget refuses" "$rc" 1

# P23: a role over agy's budget only is not shipped there; a role over every budget refuses
mkmain 1000; printf -- '---\nname: bigworker\ndescription: d\n---\n' > "$main/roles/bigworker.md"; bytes $((agy_role + 1)) >> "$main/roles/bigworker.md"
printf -- '---\nname: scout\ndescription: d\n---\nbody\n' > "$main/roles/scout.md"
render; rc=$?
assert_eq "P23: the render of a role over agy only exits 0" "$rc" 0
assert_contains "P23: and prints the unavailable line" "$(cat "$tmp/render.err")" "!! unavailable role roles/bigworker.md"
assert_eq "P23: claude, codex and antigravity files are shipped" "$(ls "$AI_KNOWLEDGE_RENDER/claude/agents/bigworker.md" "$AI_KNOWLEDGE_RENDER/codex/agents/bigworker.toml" 2>&1 | grep -c -v 'No such')" 2
assert_eq "P23: the agy agent file is omitted" "$(test -e "$AI_KNOWLEDGE_RENDER/gemini/agents/bigworker.md" && echo present || echo omitted)" omitted
assert_eq "P23: a small role and a delegate role are shipped for agy" "$(test -e "$AI_KNOWLEDGE_RENDER/gemini/agents/planner.md" && test -e "$AI_KNOWLEDGE_RENDER/gemini/agents/scout.md" && echo yes)" yes
# (the test rsync stub keeps files of an earlier render, so this case uses a role name no render had)
mkmain 1000; printf -- '---\nname: edge\ndescription: d\n---\n' > "$main/roles/edge.md"; bytes $((agy_role - $(wc -c < "$main/roles/edge.md"))) >> "$main/roles/edge.md"; render
assert_eq "P23: a role of exactly agy's budget is shipped on agy" "$(wc -c < "$main/roles/edge.md" | tr -d ' ')/$(test -e "$AI_KNOWLEDGE_RENDER/gemini/agents/edge.md" && echo present || echo omitted)" "$agy_role/present"
printf -- '---\nname: edge2\ndescription: d\n---\n' > "$main/roles/edge2.md"; bytes $((agy_role + 1 - $(wc -c < "$main/roles/edge2.md"))) >> "$main/roles/edge2.md"; render
assert_eq "P23: one byte over is omitted on agy" "$(wc -c < "$main/roles/edge2.md" | tr -d ' ')/$(test -e "$AI_KNOWLEDGE_RENDER/gemini/agents/edge2.md" && echo present || echo omitted)" "$((agy_role + 1))/omitted"
mkmain 1000; mkdir -p "$main/skills/lead-rules"; printf '| Situation | Role |\n|---|---|\n| any | planner |\n' > "$main/$sel"
bytes $((cc_role + 1)) >> "$main/roles/planner.md"; render; rc=$?
assert_eq "P23: a role over every harness's budget refuses the render" "$rc" 1
mkmain 1000; mkdir -p "$main/skills/lead-rules"; printf '| Situation | Role |\n|---|---|\n| any | planner |\n' > "$main/$sel"
bytes $((agy_role + 1)) >> "$main/roles/planner.md"; printf -- '---\nname: scout\ndescription: d\n---\n' > "$main/roles/scout.md"; bytes $((agy_role + 1)) >> "$main/roles/scout.md"
printf '| any | scout |\n' >> "$main/$sel"
render; rc=$?
assert_eq "P23: a delegate role over agy's budget refuses the render" "$rc" 1
assert_contains "P23: naming the role and agy" "$(cat "$tmp/render.err")" "breach role roles/scout.md"

# P22c: the seed of ai-knowledge init carries no selection file, so a seeded repository is never refused
assert_eq "P22c: the knowledge seed has no role-selection.md" "$(test -e "$REPO_ROOT/bin/ai/knowledge-seed/$sel" && echo present || echo absent)" absent

rm -rf "$tmp"
finish
