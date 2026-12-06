#!/usr/bin/env bash
# The render takes only regular files below rules/, roles/ and skills/, and role names of a fixed
# alphabet (O3, O4): a refusal keeps the previous render and writes nothing outside its temporary directory.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
main="$AI_KNOWLEDGE_ROOT/main"
render() { bash "$REPO_ROOT/bin/ai/ai-knowledge" render >"$tmp/render.out" 2>"$tmp/render.err"; }

mkmain() {   # a fresh checkout of regular files
    rm -rf "$main"; mkdir -p "$main/rules" "$main/roles" "$main/skills/s/sub"
    printf '# Rules\n\n- be brief\n' > "$main/rules/global.md"
    printf -- '---\nname: planner\ndescription: d\n---\nbody\n' > "$main/roles/planner.md"
    printf -- '---\nname: s\ndescription: d\n---\nskill\n' > "$main/skills/s/SKILL.md"
    printf 'sub\n' > "$main/skills/s/sub/f.md"
}
snap() { ( cd "$1" && find . -type f -o -type l | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(sha256sum < "$f" 2>/dev/null)"; done ); }
marker=MARKER-OUTSIDE-THE-CHECKOUT
mkdir -p "$tmp/outside/dir"; printf '%s\n' "$marker" > "$tmp/outside/file.md"; printf '%s\n' "$marker" > "$tmp/outside/dir/global.md"
printf '%s\n' "$marker" > "$tmp/outside/dir/SKILL.md"
mkdir -p "$tmp/outside/dir/sub"; printf '%s\n' "$marker" > "$tmp/outside/dir/sub/f.md"
home_files() { find "$HOME" "$tmp/outside" -type f 2>/dev/null | LC_ALL=C sort | xargs cat 2>/dev/null | grep -c "$marker"; }

mkmain; render; rc=$?
assert_eq "baseline: the clean checkout renders" "$rc" 0
before=$(snap "$AI_KNOWLEDGE_RENDER")

# --- O3: a link at any level refuses the whole render
refuse_case() {   # <label> <path under main> <link target> <is dir: dir|file>
    mkmain; rm -rf "$main/$2"; ln -s "$3" "$main/$2"
    render; rc=$?
    assert_eq "O3 $1: refused" "$([ "$rc" -ne 0 ] && echo yes)" yes
    assert_eq "O3 $1: the previous render is byte-identical" "$(snap "$AI_KNOWLEDGE_RENDER")" "$before"
    assert_eq "O3 $1: the marker is in no rendered or linked place" \
        "$( { grep -rl "$marker" "$AI_KNOWLEDGE_RENDER" "$HOME/.agents/skills" "$HOME/.claude/agents" "$AI_SANDBOX_ROOT/shared/agent-skills" 2>/dev/null; } | wc -l | tr -d ' ')" 0
    assert_contains "O3 $1: standard error names the path" "$(cat "$tmp/render.err")" "$2"
}
refuse_case "rules" rules "$tmp/outside/dir"
refuse_case "rules/global.md" rules/global.md "$tmp/outside/file.md"
refuse_case "roles" roles "$tmp/outside/dir"
refuse_case "roles/planner.md" roles/planner.md "$tmp/outside/file.md"
refuse_case "skills" skills "$tmp/outside/dir"
refuse_case "skills/s" skills/s "$tmp/outside/dir"
refuse_case "skills/s/SKILL.md" skills/s/SKILL.md "$tmp/outside/file.md"
refuse_case "skills/s/sub/f.md" skills/s/sub/f.md "$tmp/outside/file.md"
mkmain; render; assert_eq "O3: the same checkout without a link renders" "$?" 0

# --- O4: role names come from [a-z0-9][a-z0-9-]{0,63}
mkdir -p "$tmp/abs"
name_case() {   # <label> <front-matter name, or empty for none> <file name>
    mkmain; rm -f "$main/roles/planner.md"
    if [ -n "$2" ]; then printf -- '---\nname: %s\ndescription: d\n---\nbody\n' "$2" > "$main/roles/$3"
    else printf 'body\n' > "$main/roles/$3"; fi
    local files; files=$(find "$tmp" -type f | LC_ALL=C sort)
    render; rc=$?
    assert_eq "O4 $1: refused" "$([ "$rc" -ne 0 ] && echo yes)" yes
    assert_eq "O4 $1: the previous render is byte-identical" "$(snap "$AI_KNOWLEDGE_RENDER")" "$before"
    assert_eq "O4 $1: no new file anywhere under the test's home" "$(find "$tmp" -type f | LC_ALL=C sort | diff - <(printf '%s\n' "$files") | grep -c '^<' | tr -d ' ')" 0
    assert_contains "O4 $1: standard error names the role file" "$(cat "$tmp/render.err")" "roles/$3"
}
name_case "dotdot" "../evil" x.md
name_case "absolute" "$tmp/abs/evil" x.md
name_case "space" "a b" x.md
name_case "slash" "a/b" x.md
name_case "file name without front matter" "" "Bad Name.md"
name_case "leading dash" "-a" x.md
name_case "65 characters" "$(printf 'a%.0s' $(seq 1 65))" x.md
assert_eq "O4: nothing was written to the absolute name" "$(ls "$tmp/abs" | wc -l | tr -d ' ')" 0
mkmain; rm -f "$main/roles/planner.md"; printf -- '---\nname: good-name1\ndescription: d\n---\nbody\n' > "$main/roles/x.md"
render; assert_eq "O4: a name of the alphabet renders" "$?" 0
assert_file "O4: its role is rendered" "$AI_KNOWLEDGE_RENDER/claude/agents/good-name1.md"
mkmain; rm -f "$main/roles/planner.md"; printf -- '---\nname: %s\ndescription: d\n---\nbody\n' "$(printf 'a%.0s' $(seq 1 64))" > "$main/roles/x.md"
render; assert_eq "O4: 64 characters render" "$?" 0


# --- T06 O14/O17: the lead env block goes to the rendered lead skill only
envf="$AI_KNOWLEDGE_ROOT/sandbox-environment.md"; leadf="$AI_KNOWLEDGE_ROOT/sandbox-environment-lead.md"
printf '<!-- BEGIN dev-tools:ai-sandbox-environment -->\nall-agents note\n<!-- END dev-tools:ai-sandbox-environment -->\n' > "$envf"
printf '<!-- BEGIN dev-tools:ai-sandbox-environment-lead -->\nOnly the lead runs the lead notes.\n<!-- END dev-tools:ai-sandbox-environment-lead -->\n' > "$leadf"
# O17 runs first: the test rsync stub keeps a skill that main dropped, so no lead skill may have been rendered before it.
# No skill, a lead file: exit 0, the warning names lead-rules, the block is nowhere
mkmain
render; rc=$?
assert_eq "O17: a main without the lead skill renders with exit 0" "$rc" 0
assert_contains "O17: the warning names lead-rules" "$(cat "$tmp/render.err")" 'lead-rules'
assert_eq "O17: the lead block is in no rendered file" "$(grep -rl -F 'Only the lead runs' "$AI_KNOWLEDGE_RENDER" | wc -l | tr -d ' ')" 0
assert_eq "O17: GLOBAL.md still renders" "$(grep -c 'all-agents note' "$AI_KNOWLEDGE_RENDER/GLOBAL.md")" 1
mkmain; mkdir -p "$main/skills/lead-rules"
printf -- '---\nname: lead-rules\ndescription: d\n---\nlead skill body\n' > "$main/skills/lead-rules/SKILL.md"
render; rc=$?
assert_eq "O14: a main with the lead skill and a lead env file renders" "$rc" 0
skill="$AI_KNOWLEDGE_RENDER/skills/lead-rules/SKILL.md"
assert_eq "O14: the rendered skill ends with the lead block's end marker" "$(tail -n 1 "$skill")" '<!-- END dev-tools:ai-sandbox-environment-lead -->'
assert_contains "O14: the rendered skill holds the lead block's begin marker" "$(cat "$skill")" '<!-- BEGIN dev-tools:ai-sandbox-environment-lead -->'
assert_contains "O14: the skill's own text is kept before the block" "$(head -n 5 "$skill" | tr '\n' ' ')" 'lead skill body'
assert_eq "O14: GLOBAL.md holds the all-agents marker once" "$(grep -c -F '<!-- BEGIN dev-tools:ai-sandbox-environment -->' "$AI_KNOWLEDGE_RENDER/GLOBAL.md")" 1
assert_eq "O14: GLOBAL.md holds no lead marker" "$(grep -c -F 'environment-lead' "$AI_KNOWLEDGE_RENDER/GLOBAL.md")" 0
assert_contains "O14: the phrase is in the rendered skill" "$(cat "$skill")" 'Only the lead runs'
assert_eq "O14: the phrase is in no other rendered file" \
    "$(grep -rl -F 'Only the lead runs' "$AI_KNOWLEDGE_RENDER" | grep -v -x -F "$skill" | wc -l | tr -d ' ')" 0
assert_eq "O14: no stderr warning when the skill is there" "$(grep -c 'lead-rules' "$tmp/render.err")" 0
rm -f "$envf" "$leadf"

# --- O01 (T02): the skill block implementation, one Python source held by bin/ai/ai-knowledge as the bash
# function skill_block_py. Driven here by taking that function out of the script, so the test runs the very
# source the render and the check load. The block's text is the contract's, typed out below.
AIK_SRC="$REPO_ROOT/bin/ai/ai-knowledge"
skill_py() { eval "$(sed -n '/^skill_block_py() {/,/^}/p' "$AIK_SRC")"; skill_block_py; }
SKILL_PY="$(skill_py)"
skill_run() {   # <checkout> <role file> <function>: prints function(root, text) for the file
    SKILL_BLOCK_PY="$SKILL_PY" python3 -I - "$1" "$2" "$3" <<'PYEOF'
import os, sys
exec(os.environ["SKILL_BLOCK_PY"])
root, path, fn = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
try:
    r = globals()[fn](root, text)
except ValueError as e:
    print("ValueError: %s" % e); sys.exit(0)
sys.stdout.write(r if isinstance(r, str) else str(r))
PYEOF
}
HEADING_SENTENCE='Each skill below holds rules you apply only at the moment its description names. When that moment comes, load the skill before you act: through your tool'"'"'s skill mechanism where it lists the skill, otherwise by reading the file at its path.'
skill_item() { printf -- '- `%s`: %s Path: `~/.agents/skills/%s/SKILL.md`\n' "$1" "$2" "$1"; }
skill_expect() {   # <item lines...>: the whole block
    printf '## Skills you can load\n\n%s\n\n' "$HEADING_SENTENCE"; printf '%s\n' "$@"
}
sk="$tmp/skillfix"; rm -rf "$sk"; mkdir -p "$sk/skills/a" "$sk/skills/b-2" "$sk/skills/q" "$sk/skills/dq" "$sk/skills/colon" "$sk/roles"
printf -- '---\nname: a\ndescription: Moment one, or moment two.\n---\n# A\n' > "$sk/skills/a/SKILL.md"
printf -- '---\nname: b-2\ndescription: Moment three.\n---\n# B\n' > "$sk/skills/b-2/SKILL.md"
printf -- "---\nname: q\ndescription: 'about to X: or Y'\n---\n# Q\n" > "$sk/skills/q/SKILL.md"
printf -- '---\nname: dq\ndescription: "it'"'"'s a \\"quoted\\" one"\n---\n# D\n' > "$sk/skills/dq/SKILL.md"
printf -- '---\nname: colon\ndescription: about to run: a, b, or c\n---\n# C\n' > "$sk/skills/colon/SKILL.md"
role() {   # <declaration line or empty> -> the file path
    { printf -- '---\nname: r\ndescription: d\n'; [ -z "$1" ] || printf '%s\n' "$1"; printf -- 'tools: Read\n---\nbody line\n'; } > "$sk/roles/r.md"; printf '%s' "$sk/roles/r.md"
}
r=$(role 'on-demand-skills: a')
assert_eq "O01: one name: the block is the contract text" "$(skill_run "$sk" "$r" skill_block)" "$(skill_expect "$(skill_item a 'Moment one, or moment two.')")"
r=$(role 'on-demand-skills: b-2,a')
assert_eq "O01: two names, with and without a space: declaration order kept" "$(skill_run "$sk" "$r" skill_block)" "$(skill_expect "$(skill_item b-2 'Moment three.')" "$(skill_item a 'Moment one, or moment two.')")"
r=$(role 'on-demand-skills: q, dq')
assert_eq "O01: one pair of quotes removed (single, double), nothing else interpreted" "$(skill_run "$sk" "$r" skill_block)" "$(skill_expect "$(skill_item q 'about to X: or Y')" "$(skill_item dq 'it'"'"'s a \"quoted\" one')")"
r=$(role 'on-demand-skills: colon')
assert_eq "O01: a description holding a colon and commas is kept whole" "$(skill_run "$sk" "$r" skill_block)" "$(skill_expect "$(skill_item colon 'about to run: a, b, or c')")"
r=$(role 'on-demand-skills:')
assert_eq "O01: an empty value gives no block and no heading" "$(skill_run "$sk" "$r" skill_block | wc -c | tr -d ' ')" 0
r=$(role '')
assert_eq "O01: no key gives no block and no heading" "$(skill_run "$sk" "$r" skill_block | wc -c | tr -d ' ')" 0
# O03 (T02 part): the rendered text is the source minus the key line plus the block; no key: the source itself
r=$(role 'on-demand-skills: a, b-2')
want="$(printf -- '---\nname: r\ndescription: d\ntools: Read\n---\nbody line\n\n'; skill_expect "$(skill_item a 'Moment one, or moment two.')" "$(skill_item b-2 'Moment three.')")"
assert_eq "O03: a declaring role renders to the source minus the key line plus the block after one blank line" "$(skill_run "$sk" "$r" skill_render)" "$want"
r=$(role 'on-demand-skills:')
assert_eq "O03: an empty value renders to the source minus the key line, no block" "$(skill_run "$sk" "$r" skill_render)" "$(printf -- '---\nname: r\ndescription: d\ntools: Read\n---\nbody line')"
r=$(role '')
assert_eq "O03: a role with no key renders byte-equal to its source" "$(skill_run "$sk" "$r" skill_render | md5sum)" "$(md5sum < "$r")"
r=$(role 'on-demand-skills: a')
assert_eq "O05: the size is the byte length of the rendered text" "$(skill_run "$sk" "$r" skill_size)" "$(skill_run "$sk" "$r" skill_render | wc -c | tr -d ' ')"
assert_eq "O05: the size counts bytes, not characters" "$(printf -- '---\nname: a\ndescription: Zażółć gęślą.\n---\n# A\n' > "$sk/skills/a/SKILL.md"; skill_run "$sk" "$r" skill_size)" "$(skill_run "$sk" "$r" skill_render | wc -c | tr -d ' ')"
printf -- '---\nname: a\ndescription: Moment one, or moment two.\n---\n# A\n' > "$sk/skills/a/SKILL.md"
# a front-matter key of the same text in the body is no declaration
printf -- '---\nname: r\ndescription: d\n---\non-demand-skills: a\n' > "$sk/roles/r.md"
assert_eq "O01: the key in a body is no declaration" "$(skill_run "$sk" "$sk/roles/r.md" skill_block | wc -c | tr -d ' ')/$(skill_run "$sk" "$sk/roles/r.md" skill_render | md5sum)" "0/$(md5sum < "$sk/roles/r.md")"
# names outside the alphabet and a name twice are refused (the render keeps its previous output)
for bad in 'on-demand-skills: ../a' 'on-demand-skills: A' 'on-demand-skills: a, a' 'on-demand-skills: a,,b-2'; do
    r=$(role "$bad")
    assert_contains "O01: '$bad' is refused" "$(skill_run "$sk" "$r" skill_block)" "ValueError"
done
assert_eq "O05: the implementation is defined once" "$(grep -c '^skill_block_py() {' "$AIK_SRC")" 1

# --- T03: the render drops the key from every copy and appends the block (O02, O03, O06)
render_fixture() {   # a role and a lead skill that declare skills, a role that declares none
    mkmain; mkdir -p "$main/skills/lead-rules" "$main/skills/fam"
    printf -- '---\nname: fam\ndescription: about to X, or Y.\n---\n# Fam\n' > "$main/skills/fam/SKILL.md"
    printf -- '---\nname: declaring\ndescription: a role\ntools: Read\non-demand-skills: fam, s\n---\nrole body\n' > "$main/roles/declaring.md"
    printf -- '---\nname: lead-rules\ndescription: lead\non-demand-skills: fam\n---\nlead body\n' > "$main/skills/lead-rules/SKILL.md"
    printf -- '---\nname: emptykey\ndescription: e\non-demand-skills:\n---\nempty body\n' > "$main/roles/emptykey.md"
    printf 'ENV-LEAD-NOTES\n' > "$leadf"; printf 'ENV-ALL\n' > "$envf"
}
render_fixture; render; rc=$?
assert_eq "O02: the fixture renders" "$rc" 0
assert_eq "O02: no rendered file carries the key" "$(grep -rn 'on-demand-skills' "$AI_KNOWLEDGE_RENDER" | wc -l | tr -d ' ')" 0
for f in claude/agents/declaring.md gemini/agents/declaring.md antigravity/rules/declaring.md codex/agents/declaring.toml skills/lead-rules/SKILL.md claude/agents/emptykey.md; do
    assert_eq "O02: $f has no key" "$(grep -c 'on-demand-skills' "$AI_KNOWLEDGE_RENDER/$f")" 0
done
block_fam_s_head='## Skills you can load'
for f in claude/agents/declaring.md gemini/agents/declaring.md antigravity/rules/declaring.md codex/agents/declaring.toml; do
    assert_eq "T03: $f holds the block once" "$(grep -c -x -F "$block_fam_s_head" "$AI_KNOWLEDGE_RENDER/$f")" 1
done
src_decl="$main/roles/declaring.md"
want="$(grep -v '^on-demand-skills:' "$src_decl" | sed '$d' ; printf 'role body\n\n## Skills you can load\n\n%s\n\n- `fam`: about to X, or Y. Path: `~/.agents/skills/fam/SKILL.md`\n- `s`: d Path: `~/.agents/skills/s/SKILL.md`\n' "$HEADING_SENTENCE")"
assert_eq "O03: the Claude copy of a declaring role is the source minus the key line plus the block" "$(cat "$AI_KNOWLEDGE_RENDER/claude/agents/declaring.md")" "$want"
assert_eq "O03: its agy copy is the Claude copy minus the pinned keys" "$(cat "$AI_KNOWLEDGE_RENDER/gemini/agents/declaring.md")" "$(grep -v '^tools: Read$' "$AI_KNOWLEDGE_RENDER/claude/agents/declaring.md")"
assert_contains "T03: the Antigravity rule body ends with the block" "$(tail -n 3 "$AI_KNOWLEDGE_RENDER/antigravity/rules/declaring.md")" '- `s`: d Path:'
assert_eq "T03: the codex toml body ends with the block's last item, then the closing quotes" "$(tail -n 2 "$AI_KNOWLEDGE_RENDER/codex/agents/declaring.toml" | cut -c1-11 | tr '\n' '|')" "- \`s\`: d Pa|'''|"
assert_eq "O03: an empty key renders to the source minus the key line, no block" "$(cat "$AI_KNOWLEDGE_RENDER/claude/agents/emptykey.md")" "$(printf -- '---\nname: emptykey\ndescription: e\n---\nempty body')"
assert_same_bytes() { TESTS_RUN=$((TESTS_RUN + 1)); if cmp -s "$2" "$3"; then _pass "$1"; else _fail "$1" "$2 and $3 differ"; fi; }
assert_same_bytes "O03: a role with no key is byte-equal to its source" "$main/roles/planner.md" "$AI_KNOWLEDGE_RENDER/claude/agents/planner.md"
lead="$AI_KNOWLEDGE_RENDER/skills/lead-rules/SKILL.md"
assert_eq "O06: the lead skill is body, then the block, then the lead env block" "$(grep -n -x -e 'lead body' -e '## Skills you can load' -e 'ENV-LEAD-NOTES' "$lead" | cut -d: -f2 | tr '\n' '|')" 'lead body|## Skills you can load|ENV-LEAD-NOTES|'
assert_eq "O06: the lead skill's front matter has no key" "$(sed -n '1,5p' "$lead" | tr '\n' '|')" '---|name: lead-rules|description: lead|---|lead body|'
rm -f "$leadf"; render
assert_eq "O06: with no lead env file the lead skill still has the block and no key" "$(grep -c 'on-demand-skills' "$lead")/$(grep -c -x '## Skills you can load' "$lead")" '0/1'
printf -- '---\nname: lead-rules\ndescription: lead\n---\nlead body\n' > "$main/skills/lead-rules/SKILL.md"; render
assert_same_bytes "O06: a lead skill with no key and no env file is copied as it is" "$main/skills/lead-rules/SKILL.md" "$lead"
# a failing declaration keeps the previous render
render_fixture; render; before=$(snap "$AI_KNOWLEDGE_RENDER")
printf -- '---\nname: declaring\ndescription: a role\non-demand-skills: nosuch\n---\nrole body\n' > "$main/roles/declaring.md"
render; rc=$?
assert_eq "T03: a declared skill that is missing refuses the render, exit 1" "$rc" 1
assert_eq "T03: and the previous render is unchanged" "$(snap "$AI_KNOWLEDGE_RENDER")" "$before"
rm -f "$envf" "$leadf"

finish
