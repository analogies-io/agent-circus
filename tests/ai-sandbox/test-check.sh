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
cbytes() { head -c "$(($1 - 1))" /dev/zero | tr '\0' 'a'; echo; }   # N bytes, one line ending in a newline
repo="$tmp/repo"
mkrepo() {   # <core bytes> <lead bytes, 0 = no lead skill> <role file> <role bytes>
    rm -rf "$repo"; mkdir -p "$repo/rules" "$repo/roles"
    cbytes "$1" > "$repo/rules/global.md"
    if [ "$2" -gt 0 ]; then mkdir -p "$repo/skills/lead-rules"; bytes "$2" > "$repo/skills/lead-rules/SKILL.md"; fi
    if [ -n "${3:-}" ]; then cbytes "$4" > "$repo/roles/$3.md"; fi   # a role ends with a newline, as the render writes it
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
assert_eq "O21: naming layer, path, size, budget and agy" "$out" "breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, head file)"
mkrepo $((cc_core > agy_core ? agy_core + 1000 : 0)) 0 planner 1000; run
assert_eq "O21: a core between agy's budget and the others' names agy only" "$(printf '%s' "$out" | grep -c -e agy)/$(printf '%s' "$out" | grep -c -e 'Claude Code' -e codex)" "1/0"
mkrepo $((cx_core + 1)) 0 planner 1000; run
assert_eq "O21: a core over every budget gets one line per harness" "$(lines)" 3
assert_eq "O21: naming the three harnesses" "$(printf '%s\n' "$out" | sed 's/.*(\([^,]*\),.*/\1/' | tr '\n' ',')" "Claude Code,codex,agy,"

# the formula on literals: floor(0.9 x 16,000) = 14,400, less the pinned E of 5,300
mkrepo 20000 0 planner 1000; run
assert_eq "O21: known case, agy's core budget in bytes" "$out" "breach core rules/global.md 20000 > 9100 bytes (agy, head file)"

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

# P28: agy's core is a head file and rest files; the split is core_split's, shared with the render
mkcorefile() {   # <file> <preamble bytes> <items> <bytes per item>: preamble, a section heading, then top-level items
    { printf '# Rules\n\n'; bytes "$2"; printf '\n\n## 1. Permissions\n\n'
      for i in $(seq 1 "$3"); do printf -- '- **item %s.** ' "$i"; bytes "$4"; printf '\n  - a sub-item of %s\n' "$i"; done; } > "$1"
}
mkrepo 1000 0 planner 1000
mkcorefile "$repo/rules/global.md" 100 45 200; run
assert_eq "P28c: a core of about 10 KB in ordinary passages prints no agy core line and exits 0" "$rc/$out" "0/"
mkcorefile "$repo/rules/global.md" 9200 5 100; run
assert_eq "P28a: a first passage over the head budget is a head-file breach" "$rc/$(lines)/$(printf '%s' "$out" | grep -c -E '^breach core rules/global.md [0-9]+ > 9100 bytes \(agy, head file\)$')" "1/1/1"
mkcorefile "$repo/rules/global.md" 100 3 20; { printf -- '- **big.** '; bytes 14500; printf '\n'; } >> "$repo/rules/global.md"; run
assert_eq "P28b: one passage over 14,400 past the head is a rest-file breach" "$rc/$(lines)/$(printf '%s' "$out" | grep -c -E '^breach core rules/global.md 145[0-9]{2} > 14400 bytes \(agy, rest file 1\)$')" "1/1/1"
# I1: the head must hold the whole first item of section 1; a preamble that fits alone is not enough
mkrepo 1000 0 planner 1000
{ printf '# Rules\n\n'; bytes 8500; printf '\n\n## 1. Permissions\n\n- **first.** '; bytes 1000; printf '\n'; for i in 1 2 3 4 5; do printf -- '- **later %s.** ' "$i"; bytes 500; printf '\n'; done; } > "$repo/rules/global.md"; run
assert_eq "P28a: a preamble that fits but not with the first item of section 1 is a head-file breach" "$rc/$(lines)/$(printf '%s' "$out" | grep -c -E '^breach core rules/global.md [0-9]+ > 9100 bytes \(agy, head file\)$')" "1/1/1"
{ printf '# Rules\n\n'; bytes 7000; printf '\n\n## 1. Permissions\n\n- **first.** '; bytes 1000; printf '\n'; for i in 1 2 3 4 5; do printf -- '- **later %s.** ' "$i"; bytes 500; printf '\n'; done; } > "$repo/rules/global.md"; run
assert_eq "P28a: the same core with a smaller preamble passes, section 1's first item in the head" "$rc/$out" "0/"
# a title with no preamble text joins section 1's heading: the forced part ends at section 1's first item, not section 2's
{ printf '# Rules\n\n## 1. Permissions\n\n- **first.** '; bytes 100; printf '\n'; for i in 1 2 3 4 5 6 7 8; do printf -- '- **later %s.** ' "$i"; bytes 1000; printf '\n'; done
  printf '\n## 2. Next\n\n- **big.** '; bytes 9000; printf '\n'; } > "$repo/rules/global.md"; run
assert_eq "P28a: with no preamble text, section 2's first item is not forced into the head" "$rc/$out" "0/"
# M1: a core that cannot be split is reported, not passed
mkrepo 1000 0 planner 1000; { bytes 20000; printf '\377\n'; } > "$repo/rules/global.md"; run
assert_eq "P28: a core that is no UTF-8 is a breach naming that it cannot be split for agy" "$rc/$(printf '%s' "$out" | grep -c '^breach core rules/global.md cannot be split for agy')" "1/1"
mkrepo 1000 0 planner 1000; bytes 100 > "$tmp/target.md"; rm "$repo/rules/global.md"; ln -s "$tmp/target.md" "$repo/rules/global.md"; run
assert_eq "P28: a core that is a link is a breach too" "$rc/$(printf '%s' "$out" | grep -c '^breach core rules/global.md cannot be split for agy')" "1/1"
# a core over Claude Code's and codex's budgets is still measured whole against them
mkrepo 1000 0 planner 1000; mkcorefile "$repo/rules/global.md" 100 $((cx_core / 200 + 100)) 190; run
assert_eq "P28c: the same shape over codex's budget prints the codex and Claude Code global-file lines and no agy line" "$(printf '%s\n' "$out" | sed 's/.*(\([^,]*\), .*/\1/' | tr '\n' ',')" "Claude Code,codex,"
assert_eq "P28d: no line of check names agy with the old whole-file kind" "$(printf '%s' "$out" | grep -c 'agy, global')" 0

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

# P50: the reference check, on fixtures (roles planner and scout, a consistent selection table)
mkref() {   # <planner.md body> <scout.md body> [core body] [lead SKILL.md body]
    mksel "$table"
    printf '%s\n' "$1" > "$repo/roles/planner.md"; printf '%s\n' "$2" > "$repo/roles/scout.md"
    printf '%s\n' "${3:-- **Core item.** core text.}" > "$repo/rules/global.md"
    mkdir -p "$repo/skills/lead-rules"; printf '%s\n' "${4:-- **Lead item.** lead text.}" > "$repo/skills/lead-rules/SKILL.md"
}
refline() { printf 'breach reference %s names "%s", held by neither the file, rules/global.md nor a skill it declares' "$1" "$2"; }
skrefline() { printf 'breach reference %s names "%s", held by neither the file, rules/global.md nor every file that declares it' "$1" "$2"; }
scout_holds='- **Missing key.** scout text.'
mkref '- **Own.** see the rule Missing key for more.' "$scout_holds"; run
assert_eq "P50a: a reference to a key only another file holds is a breach line, exit 1" "$rc/$out" "1/$(refline roles/planner.md 'Missing key')"
mkref '- **Own.** see the rule Missing key, where your role holds it.' "$scout_holds"; run
assert_eq "P50b: the same reference qualified in its clause gives no line" "$rc/$out" "0/"
mkref '- **Own.** see the rule Missing key; where your role holds it.' "$scout_holds"; run
assert_eq "P50b: a qualifier after the clause's end (;) does not qualify it" "$rc/$out" "1/$(refline roles/planner.md 'Missing key')"
mkref '- **Own.** see the item Missing key. Where your role holds it, act.' "$scout_holds"; run
assert_eq "P50b: nor one after a full stop and a space" "$rc/$out" "1/$(refline roles/planner.md 'Missing key')"
mkref '- **Own.** see the items Missing key (not for you) and the rule Missing key, where your role holds it.' "$scout_holds"; run
assert_eq "P50b: one unqualified reference among several of the key is still a breach" "$rc/$out" "1/$(refline roles/planner.md 'Missing key')"
mkref '- **Own.** see the rule Missing key.
- **Missing key.** held here.' "$scout_holds"; run
assert_eq "P50c: a key the file holds itself gives no line" "$rc/$out" "0/"
mkref '- **Own.** see the rule Missing key.' "$scout_holds" '- **Missing key.** core text.'; run
assert_eq "P50c: a key the core holds gives no line" "$rc/$out" "0/"
mkref '- **Own.** x.' "$scout_holds" '- **Core item.** the rule Missing key.' '- **Lead item.** the rule Missing key.'; run
assert_eq "P50d: the same dangling reference in the lead layer and the core gives a line for each file" "$rc/$out" "1/$(refline rules/global.md 'Missing key')
$(refline skills/lead-rules/SKILL.md 'Missing key')"
mkref '- **Own.** x.' "$scout_holds"; printf 'the rule Missing key\n' > "$repo/roles/README.md"; run
assert_eq "P50e: roles/README.md is not read" "$rc/$out" "0/"
mkref '- **Own.** the rule Nothing at all.' "$scout_holds"; run
assert_eq "P50f: a reference to a key no file holds gives no line" "$rc/$out" "0/"
mkref '- **Plan review.** the rule Plan review and the rule Plan.' '- **Plan.** scout text.'; run
assert_eq "P50g: with keys Plan and Plan review, the reference to the longer one held by the file is no breach, the one to Plan is" "$rc/$out" "1/$(refline roles/planner.md 'Plan')"
mkref '- **Own.** the rule Plan review.' '- **Plan.** scout text.
- **Plan review.** scout text.'; run
assert_eq "P50g: the longest key wins: Plan review, held elsewhere, is named and Plan is not" "$rc/$out" "1/$(refline roles/planner.md 'Plan review')"
mkref '- **Own.** the rule Planner.' '- **Plan.** scout text.'; run
assert_eq "P50g: a key counts at a word boundary only: Planner is not Plan" "$rc/$out" "0/"
mkref '- **Own.** the rule Missing
  key here.' "$scout_holds"; run
assert_eq "P50h: a reference wrapped over a line break is read (whitespace collapsed)" "$rc/$out" "1/$(refline roles/planner.md 'Missing key')"
mkref '- **Own.** the rule Wrapped key.' '- **Wrapped
  key.** scout text.'; run
assert_eq "P50h: a key whose bold lead-in wraps over lines is held under its collapsed text" "$rc/$out" "1/$(refline roles/planner.md 'Wrapped key')"
mkref '- **Own.** the rule Sub item.' '- **Top.** scout text.
  - **Sub item.** nested.'; run
assert_eq "P50h: an indented sub-item's bold lead-in is no key" "$rc/$out" "0/"
mkref '- **Own.** the item Heading key.' '## Heading key
- **Top.** scout text.'; run
assert_eq "P50h: a ## heading is a key" "$rc/$out" "1/$(refline roles/planner.md 'Heading key')"
mkref '- **Own.** the rules Missing key.' "$scout_holds"; run
assert_eq "P50h: the plural 'the rules' is a reference too" "$rc/$out" "1/$(refline roles/planner.md 'Missing key')"
# P50h: the seeded repository
mkref '- **Own.** see the rule Missing key.' "$scout_holds"; rm "$repo/$sel"
run
assert_eq "P50h: a repository without role-selection.md gets no reference line" "$rc/$out" "0/"

# P25: the integrator's step 3 commands, taken from the skill's own text and run on fixtures
SKILL="$REPO_ROOT/.agents/skills/knowledge-integrate/SKILL.md"
keycmd=$(grep -F -- "grep -rlF -- '**<key>**'" "$SKILL" | head -1 | sed 's/^ *//')
sizecmd=$(grep -F 'bin/ai/ai-knowledge check --repo "$draft"' "$SKILL" | head -1 | sed 's/^ *//')
assert_ne "P25: the skill holds the key-search command" "$keycmd" ""
assert_ne "P25: the skill holds the check command" "$sizecmd" ""
kdir="$tmp/kclone"; rm -rf "$kdir"; mkdir -p "$kdir/rules" "$kdir/roles" "$kdir/skills"
printf -- '- **Key one.** text\n' > "$kdir/rules/global.md"; printf -- '- **Key one.** text\n' > "$kdir/roles/w.md"; printf -- '- **Other.** x\n' > "$kdir/roles/v.md"
kc=${keycmd//\~\/knowledge/$kdir}; kc=${kc//<key>/Key one.}
assert_eq "P25: the key search of the skill lists every holder of the key and no other file" "$(bash -c "$kc" | sort | tr '\n' ' ')" "roles/w.md rules/global.md "
sc=${sizecmd//bin\/ai\/ai-knowledge/$AIK}
draft="$tmp/draft"; mkrepo 1000 0 planner 1000; rm -rf "$draft"; cp -r "$repo" "$draft"
out=$(draft="$draft" bash -c "$sc" 2>&1); rc=$?
assert_eq "P25: the skill's check command on a clean drafted tree prints nothing and exits 0" "$rc/$out" "0/"
cbytes 20000 > "$draft/rules/global.md"
out=$(draft="$draft" bash -c "$sc" 2>&1); rc=$?
assert_eq "P25: and on a tree with a known breach prints the breach line and exits 1" "$rc/$out" "1/breach core rules/global.md 20000 > 9100 bytes (agy, head file)"
skill_text=$(cat "$SKILL")
assert_contains "P25: step 3 records the copies and the size check in the table" "$skill_text" "two checks whose results go into the table"
assert_contains "P25: step 3 says a breach means the render refuses, a seeded repository excepted" "$skill_text" "refuses such a \`main\`"
assert_contains "P25: step 4's task file asks for a check of every copy" "$skill_text" "asks it to check every copy"

# P26 / P30: the documents name `check`, the handover mark's trigger and the selection file's consumer
assert_eq "P26: no file names the old command" "$(cd "$REPO_ROOT" && grep -rln --binary-files=text -e "check-""sizes" bin tools tests .agents .claude docs/shared-knowledge.md PROJECT_MAP.md | wc -l | tr -d ' ')" 0
assert_eq "P26: the handover mark's row names the end of a work block and no idle timer" "$(grep 'handover-ready` after\|written by the lead through `bin/ai/handover-ready`' "$REPO_ROOT/PROJECT_MAP.md" | grep -c -e 'end of a work block')/$(grep -c -i 'idle timer' "$REPO_ROOT/PROJECT_MAP.md")" "1/0"
assert_eq "P26: the register names role-selection.md and its consumer" "$(grep -c 'skills/lead-rules/role-selection.md. of the knowledge repository' "$REPO_ROOT/PROJECT_MAP.md")" 1
assert_eq "P52: the register names the reference check and its consumers, and the program marks it" "$(grep -c 'the rule .| the rules .| the item .| the items <key>. in' "$REPO_ROOT/PROJECT_MAP.md")/$(grep -c 'breach reference. line' "$REPO_ROOT/docs/shared-knowledge.md")/$(grep -c '# reads-outside: the knowledge repository.s file structure' "$AIK")" "1/1/1"
assert_eq "P26: statusline code unchanged against the phase base" "$(git -C "$REPO_ROOT" diff --stat 390eaa8 -- bin/ai/handover-ready tools/context_statusline | wc -l | tr -d ' ')" 0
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
    cbytes "$1" > "$main/rules/global.md"
    printf -- '---\nname: planner\ndescription: d\n---\nbody\n' > "$main/roles/planner.md"
}
mkmain $((agy_core + 1)); render; rc=$?
assert_eq "O22: a main over budget renders with exit 0" "$rc" 0
assert_eq "O22: GLOBAL.md is written" "$(test -s "$AI_KNOWLEDGE_RENDER/GLOBAL.md" && echo yes)" yes
assert_contains "O22: stderr holds the breach line" "$(cat "$tmp/render.err")" "breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, head file)"
repo="$main"; run
assert_eq "O22: the render's breach lines are check's lines on the same main" "$(grep '^!! breach' "$tmp/render.err" | sed 's/^!! //')" "$out"
mkmain 1000; render; rc=$?
assert_eq "O22: a main within budget renders with exit 0" "$rc" 0
assert_eq "O22: and prints no breach line" "$(grep -c breach "$tmp/render.err")" 0

# P41: the render writes agy's head file and rest files with the split the check measured
AIK_ENVMARK="ENVBLOCK-MARK"; printf '%s\n' "$AIK_ENVMARK" > "$AI_KNOWLEDGE_ROOT/sandbox-environment.md"
mkmain 1000; mkcorefile "$main/rules/global.md" 300 150 190; render; rc=$?
agyhead="$AI_KNOWLEDGE_RENDER/agy/GEMINI.md"; restdir="$HOME/.agents/knowledge-core"
assert_eq "P41: the render of a 30 KB core exits 0" "$rc" 0
nrest=$(ls "$AI_KNOWLEDGE_RENDER/agy/rest" | wc -l | tr -d ' ')
assert_ne "P41: it has rest files" "$nrest" 0
named=$(sed -n 's/^- \(.*rest-[0-9]*\.md\)$/\1/p' "$agyhead")
assert_eq "P41a: the head's first lines name every rest file by an absolute path" "$(printf '%s\n' "$named" | sed -n 's/^\(\/.*\)$/x/p' | wc -l | tr -d ' ')" "$nrest"
assert_eq "P41a: the first line of the head is the read-the-rest text" "$(head -1 "$agyhead" | cut -c1-23)" "Rules continue in the f"
okpaths=0; for f in $named; do cmp -s "$f" "$AI_KNOWLEDGE_RENDER/agy/rest/$(basename "$f")" && okpaths=$((okpaths + 1)); done
assert_eq "P41a: each named path exists on the host with the render's bytes" "$okpaths" "$nrest"
assert_eq "P41a: the named paths are in the shared store every sandbox mounts at ~/.agents" "$(cmp -s "$AI_SANDBOX_ROOT/shared/agent-skills/knowledge-core/rest-1.md" "$restdir/rest-1.md" && echo same)" same
squeeze() { grep -v '^$'; }
rebuilt=$({ sed '1,/^$/d' "$agyhead" | grep -v "^$AIK_ENVMARK\$"; for i in $(seq 1 "$nrest"); do cat "$AI_KNOWLEDGE_RENDER/agy/rest/rest-$i.md"; done; } | squeeze | md5sum)
assert_eq "P41b: every passage occurs once across head and rest files, in file order" "$rebuilt" "$(squeeze < "$main/rules/global.md" | md5sum)"
bad=0; for f in "$agyhead" "$AI_KNOWLEDGE_RENDER"/agy/rest/rest-*.md; do
    last=$(grep -v '^$' "$f" | grep -v "^$AIK_ENVMARK\$" | tail -1); case "$last" in '#'*) bad=$((bad + 1)) ;; esac
done
for f in "$AI_KNOWLEDGE_RENDER"/agy/rest/rest-*.md; do case "$(head -1 "$f")" in '- '*|'#'*) ;; *) bad=$((bad + 1)) ;; esac; done
assert_eq "P41c: no file ends on a bare heading and each rest file starts at a passage" "$bad" 0
# a heading that would end the head alone travels with its first item into the rest file
mkmain 1000; { printf '# Rules\n\nintro\n\n## A\n\n'; for i in 1 2 3 4 5 6 7 8; do printf -- '- item %s ' "$i"; bytes 990; printf '\n'; done; printf '\n## B\n\n- big item '; bytes 5000; printf '\n'; } > "$main/rules/global.md"; render
assert_eq "P41c: a heading that fits alone but not with its item starts rest file 1, and the head ends on an item" "$(head -1 "$AI_KNOWLEDGE_RENDER/agy/rest/rest-1.md")/$(grep -v '^$' "$agyhead" | grep -v "^$AIK_ENVMARK\$" | tail -1 | cut -c1-8)" "## B/- item 8"
mkmain 1000; mkcorefile "$main/rules/global.md" 300 150 190; render
assert_eq "P41d: the head ends with the env block and no rest file holds it" "$(tail -1 "$agyhead")/$(grep -l "$AIK_ENVMARK" "$AI_KNOWLEDGE_RENDER"/agy/rest/* 2>/dev/null | wc -l | tr -d ' ')" "$AIK_ENVMARK/0"
hsize=$(grep -v "^$AIK_ENVMARK\$" "$agyhead" | wc -c | tr -d ' ')
assert_eq "P41: the head's rule text is within agy's budget and each rest file within its own" "$([ "$hsize" -le "$agy_core" ] && echo ok)/$(for f in "$AI_KNOWLEDGE_RENDER"/agy/rest/*; do [ "$(wc -c < "$f")" -le 14400 ] || echo big; done | wc -l | tr -d ' ')" "ok/0"
assert_eq "P41: GLOBAL.md still holds the whole core and the env block" "$(squeeze < "$AI_KNOWLEDGE_RENDER/GLOBAL.md" | grep -v "^$AIK_ENVMARK\$" | md5sum)" "$(squeeze < "$main/rules/global.md" | md5sum)"
mkmain 1000; printf '# Rules\n\n- one\n- two\n' > "$main/rules/global.md"; rm -rf "$AI_KNOWLEDGE_RENDER/agy"; render
assert_eq "P41e: a core that fits whole renders a head equal to GLOBAL.md and no rest file" "$(cmp -s "$agyhead" "$AI_KNOWLEDGE_RENDER/GLOBAL.md" && echo same)/$(ls "$AI_KNOWLEDGE_RENDER/agy/rest" 2>/dev/null | wc -l | tr -d ' ')/$(grep -c 'Rules continue' "$agyhead")" "same/0/0"
assert_eq "P41f: one function splits and the check and the render are its two callers" "$(grep -c '^core_split() {' "$AIK")/$(grep -c -E '(\$\(|if ! )core_split "' "$AIK")" "1/2"
assert_eq "O05: one source holds the skill block and the check and the render are its two callers" "$(grep -c '^skill_block_py() {' "$AIK")/$(grep -c -E 'SKILL_BLOCK_PY="\$\(skill_block_py\)"' "$AIK")" "1/2"
# P43b/c: the host links
mkmain 1000; mkcorefile "$main/rules/global.md" 300 150 190; mkdir -p "$HOME/.claude"; ln -sfn "$HOME/.gemini/GEMINI.md" "$HOME/.claude/CLAUDE.md"; render
assert_eq "P43b: the host's GEMINI.md is the rendered head file" "$(readlink "$HOME/.gemini/GEMINI.md")" "$agyhead"
assert_eq "P43c: a CLAUDE.md linked to GEMINI.md is repointed at GLOBAL.md by the render" "$(readlink "$HOME/.claude/CLAUDE.md")" "$AI_KNOWLEDGE_RENDER/GLOBAL.md"
rm -f "$HOME/.claude/CLAUDE.md"; echo mine > "$HOME/.claude/CLAUDE.md"; render
assert_eq "P43c: a CLAUDE.md of the user's own is left" "$(cat "$HOME/.claude/CLAUDE.md")" mine

# P22: the seeded-repository guard and the refusal (both keyed on role-selection.md)
mkmain 1000; render
assert_eq "P22: a main within budget renders" "$?" 0
sum_before=$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md")
mkmain $((agy_core + 1)); render; rc=$?
assert_eq "P22a: no role-selection.md and a core over agy's budget: the render still exits 0" "$rc" 0
assert_contains "P22a: and prints the breach with the !! prefix" "$(cat "$tmp/render.err")" "!! breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, head file)"
assert_ne "P22a: and renders the new core" "$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md")" "$sum_before"
mkmain 1000; render
sum_before=$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md"); ls -R "$AI_KNOWLEDGE_RENDER" > "$tmp/tree-before"
mkmain $((agy_core + 1)); mkdir -p "$main/skills/lead-rules"; printf '| Situation | Role |\n|---|---|\n| any | planner |\n' > "$main/$sel"
render; rc=$?
assert_eq "P22b: with role-selection.md the same core refuses the render, exit 1" "$rc" 1
assert_eq "P22b: the previous GLOBAL.md is byte-identical" "$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md")" "$sum_before"
assert_eq "P22b: and the render tree is unchanged" "$(ls -R "$AI_KNOWLEDGE_RENDER" | diff - "$tmp/tree-before" >/dev/null && echo same)" same
assert_contains "P22b: the output names the layer, its size, its budget and the harness" "$(cat "$tmp/render.err")" "breach core rules/global.md $((agy_core + 1)) > $agy_core bytes (agy, head file)"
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
mkmain 1000; printf -- '---\nname: edge\ndescription: d\n---\n' > "$main/roles/edge.md"; bytes $((agy_role - 1 - $(wc -c < "$main/roles/edge.md"))) >> "$main/roles/edge.md"; echo >> "$main/roles/edge.md"; render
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

# P50h/i: the render, seeded and with role-selection.md
mkmain 1000; printf '%s\n' '- **Own.** see the rule Missing key.' > "$main/roles/planner.md"; printf '%s\n' "$scout_holds" > "$main/roles/scout.md"
render; rc=$?
assert_eq "P50h: the render of that seeded main exits 0" "$rc" 0
mkmain 1000; render
mkdir -p "$main/skills/lead-rules"; printf '| Situation | Role |\n|---|---|\n| any | planner |\n| other | scout |\n' > "$main/$sel"
printf '%s\n' '- **Own.** see the rule Missing key.' > "$main/roles/planner.md"; printf -- '---\nname: scout\ndescription: d\n---\n%s\n' "$scout_holds" > "$main/roles/scout.md"
sum_before=$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md"); ls -R "$AI_KNOWLEDGE_RENDER" > "$tmp/tree-before"
render; rc=$?
assert_eq "P50i: with role-selection.md the dangling reference refuses the render, exit 1" "$rc" 1
assert_contains "P50i: printing the line with the !! prefix" "$(cat "$tmp/render.err")" "!! $(refline roles/planner.md 'Missing key')"
assert_eq "P50i: the previous GLOBAL.md is byte-identical and the render tree unchanged" "$(md5sum < "$AI_KNOWLEDGE_RENDER/GLOBAL.md")/$(ls -R "$AI_KNOWLEDGE_RENDER" | diff - "$tmp/tree-before" >/dev/null && echo same)" "$sum_before/same"

# P22c: the seed of ai-knowledge init carries no selection file, so a seeded repository is never refused
assert_eq "P22c: the knowledge seed has no role-selection.md" "$(test -e "$REPO_ROOT/bin/ai/knowledge-seed/$sel" && echo present || echo absent)" absent

# --- T05: the reference check reads declared skills (O08, O24)
mkskref() {   # roles a, b, c with a selection table; a skill fam; a core; the lead layer: bodies are the arguments
    mkrepo 1000 0; mkdir -p "$repo/skills/lead-rules" "$repo/skills/fam" "$repo/skills/ghost"
    printf '%s\n' '| Situation | Role |
|---|---|
| a | `a` |
| b | `b` |
| c | `c` |' > "$repo/$sel"
    printf '%s\n' '- **Core item.** core text.' > "$repo/rules/global.md"; printf '%s\n' '- **Lead item.** lead text.' > "$repo/skills/lead-rules/SKILL.md"
    printf -- '---\nname: a\ndescription: d\n%s\n---\n%s\n' "$1" "$2" > "$repo/roles/a.md"
    printf -- '---\nname: b\ndescription: d\n%s\n---\n%s\n' "$3" "$4" > "$repo/roles/b.md"
    printf -- '---\nname: c\ndescription: d\n---\n%s\n' "${6:-- **C item.** c text.}" > "$repo/roles/c.md"
    printf -- '---\nname: fam\ndescription: about to X.\n---\n# T\n%s\n' "$5" > "$repo/skills/fam/SKILL.md"
}
mkskref 'on-demand-skills: fam' '- **Own.** the rule Moved key.' '' '- **B item.** b text.' '- **Moved key.** skill text.'; run
assert_eq "O08: a role refers to a key only a skill it declares holds: no line" "$rc/$out" "0/"
mkskref '' '- **A item.** a text.' 'on-demand-skills: fam' '- **B item.** b text.' '- **Moved key.** skill text.'
printf -- '---\nname: a\ndescription: d\n---\n- **Own.** the rule Moved key.\n' > "$repo/roles/a.md"; run
assert_eq "O08: a role refers to a key held only by a skill it does not declare, another role does: a line" "$rc/$out" "1/$(refline roles/a.md 'Moved key')"
mkskref 'on-demand-skills: fam' '- **Shared key.** a text.' 'on-demand-skills: fam' '- **Shared key.** b text.' '- **Skill item.** see the rule Shared key.'; run
assert_eq "O08: a skill refers to a key that every file declaring it holds: no line" "$rc/$out" "0/"
mkskref 'on-demand-skills: fam' '- **Shared key.** a text.' 'on-demand-skills: fam' '- **B item.** b text.' '- **Skill item.** see the rule Shared key.'; run
assert_eq "O08: one of the two declaring files lacks the key: a line, in the skill wording" "$rc/$out" "1/$(skrefline skills/fam/SKILL.md 'Shared key')"
mkskref 'on-demand-skills: fam' '- **A item.** a text.' 'on-demand-skills: fam' '- **B item.** b text.' '- **Skill item.** see the rule Elsewhere key.' '- **Elsewhere key.** c text.'; run
assert_eq "O08: a skill refers to a key held only by an undeclared role: a line" "$rc/$out" "1/$(skrefline skills/fam/SKILL.md 'Elsewhere key')"
mkskref 'on-demand-skills: fam' '- **A item.** a text.' '' '- **B item.** b text.' '- **Skill item.** x.'; printf -- '---\nname: ghost\ndescription: g\n---\n- **Ghost item.** see the rule Elsewhere key and the rule Ghost only.\n' > "$repo/skills/ghost/SKILL.md"; printf -- '---\nname: c\ndescription: d\n---\n- **Elsewhere key.** c.\n' > "$repo/roles/c.md"; run
assert_eq "O08: an undeclared skill is not read: its dangling reference gives no line" "$rc/$out" "0/"
mkskref 'on-demand-skills: fam' '- **A item.** a text.' '' '- **B item.** the rule Ghost only.' '- **Skill item.** x.'; printf -- '---\nname: ghost\ndescription: g\n---\n- **Ghost only.** held by an undeclared skill.\n' > "$repo/skills/ghost/SKILL.md"; run
assert_eq "O08: nor does an undeclared skill's key count as known" "$rc/$out" "0/"
mkskref 'on-demand-skills: fam' '- **A item.** the rule Skill key; a text.' '' '- **B item.** b text.' '- **Skill key.** skill text.'; printf -- '---\nname: lead-rules\ndescription: l\non-demand-skills: fam\n---\n- **Lead item.** the rule Skill key.\n' > "$repo/skills/lead-rules/SKILL.md"; run
assert_eq "O08: the lead layer is a referrer that resolves in a skill it declares" "$rc/$out" "0/"
# O24: trees between steps pass
mkskref 'on-demand-skills: fam' '- **Held key.** a text.' '' '- **Held key.** b text.' '- **Skill item.** the rule Held key.'; run
assert_eq "O24: a skill declared by one of two roles that hold its key's body copy: no line" "$rc/$out" "0/"
mkskref 'on-demand-skills: fam' '- **Held key.** a text.' '' '- **B item.** the rule Held key.
- **Held key.** b text.' '- **Held key.** skill text.'; run
assert_eq "O24: a key held by a declared skill and by the bodies of undeclaring roles: no line" "$rc/$out" "0/"
mkskref 'on-demand-skills: fam' '- **Own.** the rule Held key.' '' '- **Held key.** b text.' '- **Held key.** skill text.'; run
assert_eq "O24: a role that declares a skill whose key an undeclaring role still holds: no line" "$rc/$out" "0/"

# --- T04: the check measures what the render writes (O05, O06, O07, O24)
repo="$tmp/repo"   # the earlier section pointed repo at the render's main
skill_role_max=$(( $(const SIZE_L_REST_AGY) * 9 / 10 )); skill_lead_max=$(( $(const SIZE_L_LEAD_CODEX) * 9 / 10 ))
mkrepo 1000 0 planner $((agy_role + 1)); bytes $((agy_role + 1)) | head -c $((agy_role)) > "$repo/roles/planner.md"   # agy_role bytes, no final newline
run
assert_eq "O05: a role file with no final newline is measured as the render writes it, one byte more" "$rc/$out" "0/unavailable role roles/planner.md $((agy_role + 1)) > $agy_role bytes (agy, agent file, --agent)"
write_skill() {   # <name> <total bytes>: front matter, then padding to exactly that size
    mkdir -p "$repo/skills/$1"; printf -- '---\nname: %s\ndescription: about to X, or Y.\n---\n# T\n' "$1" > "$repo/skills/$1/SKILL.md"
    local have; have=$(wc -c < "$repo/skills/$1/SKILL.md"); head -c $(( $2 - have )) /dev/zero | tr '\0' 'a' >> "$repo/skills/$1/SKILL.md"
}
rendered_size() {   # <repo> <relative file in the render>: the render's own bytes of that file
    rm -rf "$main"; mkdir -p "$(dirname "$main")"; cp -r "$1" "$main"; render >/dev/null 2>&1; wc -c < "$AI_KNOWLEDGE_RENDER/$2" | tr -d ' '
}
mkdecl() {   # <pad>: role r declaring fam, padded by <pad> bytes of body
    mkrepo 1000 0; write_skill fam 200
    { printf -- '---\nname: r\ndescription: d\non-demand-skills: fam\n---\n'; bytes "$1"; printf '\n'; } > "$repo/roles/r.md"
}
mkdecl 1; s1=$(rendered_size "$repo" claude/agents/r.md)
mkdecl $((agy_role - s1 + 1)); run
assert_eq "O05: a declaring role whose rendered size is exactly its budget passes, though the source is smaller" "$rc/$out/$(rendered_size "$repo" claude/agents/r.md)/$([ "$(wc -c < "$repo/roles/r.md")" -lt "$agy_role" ] && echo under)" "0//$agy_role/under"
mkdecl $((agy_role - s1 + 2)); run
assert_eq "O05: one byte more is reported at the size the render writes (wc -c of the Claude Code agent file)" "$out" "unavailable role roles/r.md $((agy_role + 1)) > $agy_role bytes (agy, agent file, --agent)"
assert_eq "O05: and that size is the rendered file's" "$(rendered_size "$repo" claude/agents/r.md)" "$((agy_role + 1))"
# the lead layer: rendered size (key gone, block in) plus E_LEAD
mkdecl_lead() {   # <pad>
    mkrepo 1000 0; write_skill fam 200; mkdir -p "$repo/skills/lead-rules"
    { printf -- '---\nname: lead-rules\ndescription: l\non-demand-skills: fam\n---\n'; bytes "$1"; printf '\n'; } > "$repo/skills/lead-rules/SKILL.md"
}
mkdecl_lead 1; l1=$(rendered_size "$repo" skills/lead-rules/SKILL.md)
mkdecl_lead $((cx_lead - l1 + 1)); run
assert_eq "O06: a lead layer whose rendered size is exactly codex's budget less E_LEAD: no breach, agy warns" "$rc/$(printf '%s' "$out" | grep -c '^warn lead')/$(printf '%s' "$out" | grep -c '^breach')/$(rendered_size "$repo" skills/lead-rules/SKILL.md)" "0/1/0/$cx_lead"
mkdecl_lead $((cx_lead - l1 + 2)); run
assert_eq "O06: one byte more: a breach for codex at the rendered size, Claude Code clean" "$rc/$(printf '%s' "$out" | grep -c "^breach lead skills/lead-rules/SKILL.md $((cx_lead + 1)) > $cx_lead bytes (codex,")/$(printf '%s' "$out" | grep -c 'Claude Code')" "1/1/0"
assert_eq "O06: the source alone was under the budget" "$([ "$(wc -c < "$repo/skills/lead-rules/SKILL.md")" -lt "$cx_lead" ] && echo under)" under
# skill budgets
seltable='| Situation | Role |
|---|---|
| any | `r` |'
mkskills() {   # <role skill bytes> <lead skill bytes> <undeclared skill bytes> [yes: with the selection table]
    mkrepo 1000 0; mkdir -p "$repo/skills/lead-rules"
    write_skill rs "$1"; write_skill ls "$2"; write_skill un "$3"
    printf -- '---\nname: r\ndescription: d\non-demand-skills: rs\n---\nbody\n' > "$repo/roles/r.md"
    printf -- '---\nname: lead-rules\ndescription: l\non-demand-skills: ls\n---\nbody\n' > "$repo/skills/lead-rules/SKILL.md"
    if [ "${4:-}" = yes ]; then printf '%s\n' "$seltable" > "$repo/$sel"; fi
}
mkskills $skill_role_max $skill_role_max 60000 yes; run
assert_eq "O07: a skill a role declares is clean at floor(0.9 x SIZE_L_REST_AGY); the lead's skill too; an undeclared one of any size gives no line" "$rc/$out" "0/"
mkskills $((skill_role_max + 1)) 100 60000 yes; run
assert_eq "O07: a role-declared skill one byte over breaches, exit 1" "$rc/$out" "1/breach skill skills/rs/SKILL.md $((skill_role_max + 1)) > $skill_role_max bytes (agy, skill file read by path)"
mkskills $((skill_role_max + 1)) 100 60000; run
assert_eq "O07: in a seeded repository (no role-selection.md) the same is a warning, exit 0" "$rc/$out" "0/warn skill skills/rs/SKILL.md $((skill_role_max + 1)) > $skill_role_max bytes (agy, skill file read by path)"
mkskills 100 $((skill_role_max + 1)) 100 yes; run
assert_eq "O07: a lead-only skill above 14,400 warns for agy, exit 0" "$rc/$out" "0/warn skill skills/ls/SKILL.md $((skill_role_max + 1)) > $skill_role_max bytes (agy, skill file read by path)"
mkskills 100 $skill_lead_max 100 yes; run
assert_eq "O07: a lead-only skill at 36,000 is a warning only" "$rc/$(lines)" "0/1"
mkskills 100 $((skill_lead_max + 1)) 100 yes; run
assert_eq "O07: a lead-only skill at 36,001 breaches (codex) and warns (agy)" "$rc/$(printf '%s' "$out" | grep -c "^breach skill skills/ls/SKILL.md $((skill_lead_max + 1)) > $skill_lead_max bytes (codex, skill file read by path)")/$(printf '%s' "$out" | grep -c '^warn skill skills/ls')" "1/1/1"
mkskills 100 $((skill_lead_max + 1)) 100; run
assert_eq "O07: in a seeded repository the 36,001 breach is a warning too, exit 0" "$rc/$(printf '%s' "$out" | grep -c '^breach')" "0/0"
# a skill both a role and the lead declare takes the role's limit
mkskills 100 100 100 yes; printf -- '---\nname: lead-rules\ndescription: l\non-demand-skills: ls, rs\n---\nbody\n' > "$repo/skills/lead-rules/SKILL.md"; write_skill rs $((skill_role_max + 1)); run
assert_eq "O07: a skill declared by a role and by the lead is held to the role's limit" "$rc/$(printf '%s' "$out" | grep -c '^breach skill skills/rs')" "1/1"
# O24: a tree between steps
mkrepo 1000 0; write_skill fam 300; mkdir -p "$repo/skills/lead-rules"; printf '%s\n' '| Situation | Role |
|---|---|
| a | `a` |
| b | `b` |' > "$repo/$sel"
printf -- '---\nname: a\ndescription: d\non-demand-skills: fam\n---\n- **Held key.** text\n' > "$repo/roles/a.md"
printf -- '---\nname: b\ndescription: d\n---\n- **Held key.** text\n- **Other.** see the rule Held key.\n' > "$repo/roles/b.md"
printf -- '---\nname: fam\ndescription: x\n---\n# T\n- **Held key.** text\n' > "$repo/skills/fam/SKILL.md"; run
assert_eq "O24: a key held by a declared skill and by an undeclaring role's body, one of two roles declaring: no line" "$rc/$out" "0/"

# M1 (phase review): a bad declaration or a declared skill with no file is a line naming the role and the skill, not a traceback
for case in "bad name|Nosuch|nosuch|a skill outside the name pattern" "twice|fam, fam||a name twice" "missing file|ghostskill||a declared skill with no file" "no description|nodesc||a skill with no description"; do
    IFS='|' read -r label decl _ what <<<"$case"
    mkskref "on-demand-skills: $decl" '- **A item.** a text.' '' '- **B item.** b text.' '- **Skill item.** x.'
    mkdir -p "$repo/skills/nodesc"; printf -- '---\nname: nodesc\n---\n# T\n' > "$repo/skills/nodesc/SKILL.md"
    run
    assert_eq "M1 $label: check exits 1 with a breach line naming the role" "$rc/$(printf '%s\n' "$out" | grep -c '^breach declaration roles/a.md: ')" "1/1"
    assert_contains "M1 $label: the line names the skill" "$out" "${decl%%,*}"
    assert_eq "M1 $label: no traceback on standard error" "$(printf '%s' "$err" | grep -c Traceback)" 0
    rm -rf "$main"; mkdir -p "$(dirname "$main")"; cp -r "$repo" "$main"; render; rrc=$?
    assert_eq "M1 $label: the render refuses with the line above its refusal" "$rrc/$(grep -c '^!! breach declaration roles/a.md: ' "$tmp/render.err")" "1/1"
done
mkskref '' '- **A item.** a text.' '' '- **B item.** b text.' '- **Skill item.** x.'; printf -- '---\nname: lead-rules\ndescription: l\non-demand-skills: lead-ghost\n---\nbody\n' > "$repo/skills/lead-rules/SKILL.md"; run
assert_eq "M1 the lead layer's declaration of a missing skill: a line naming it" "$rc/$(printf '%s\n' "$out" | grep -c '^breach declaration skills/lead-rules/SKILL.md: .*lead-ghost')" "1/1"

# L4 (phase review): a seeded repository (no role-selection.md) skips the check's refusal, so the render's own
# ValueError branches are the only guard against a traceback
mkskref "on-demand-skills: ghostskill" '- **A item.** a text.' '' '- **B item.** b text.' '- **Skill item.** x.'; rm -f "$repo/$sel"
rm -rf "$main"; mkdir -p "$(dirname "$main")"; cp -r "$repo" "$main"; render; rrc=$?
assert_eq "L4 seeded: a role declaring a missing skill: the render exits 1" "$rrc" 1
assert_contains "L4 seeded: the refusal names the role and the skill" "$(cat "$tmp/render.err")" "refused: roles/a.md declares a skill wrongly"
assert_eq "L4 seeded: no traceback on standard error" "$(grep -c Traceback "$tmp/render.err")" 0

rm -rf "$tmp"
finish
