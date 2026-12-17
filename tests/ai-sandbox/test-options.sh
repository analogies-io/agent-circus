#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
proj="$tmp/work/p"; mkdir -p "$proj"

run() { bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" "$@" >"$tmp/out" 2>&1 || true; }
envfile() { cat "$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$proj")-agent/.env"; }

run --display=none --no-start --with-docker "$proj"
assert_contains "docker recorded" "$(envfile)" 'SANDBOX_WITH_DOCKER=1'

# The bug this fixes: a bare re-run used to silently turn Docker back off.
run --display=none --no-start "$proj"
assert_contains "docker is sticky" "$(envfile)" 'SANDBOX_WITH_DOCKER=1'

run --display=none --no-start --no-docker "$proj"
assert_contains "--no-docker turns it off" "$(envfile)" 'SANDBOX_WITH_DOCKER=0'
run --display=none --no-start "$proj"
assert_contains "off is sticky too" "$(envfile)" 'SANDBOX_WITH_DOCKER=0'

# The memory size is remembered the same way, and a bare re-run says so.
run --display=none --no-start --memory=8 "$proj"
assert_contains "memory recorded" "$(envfile)" 'SANDBOX_MEMORY_GB=8'
run --display=none --no-start "$proj"
assert_contains "memory is sticky"               "$(envfile)" 'SANDBOX_MEMORY_GB=8'
assert_contains "a bare re-run says what it kept" "$(cat "$tmp/out")" 'keeping 8 GB of memory (pass --memory=... to change it)'
run --display=none --no-start --memory=6 "$proj"
assert_contains "--memory=6 changes it" "$(envfile)" 'SANDBOX_MEMORY_GB=6'
# A hand-edited size that is not a whole number of GB is replaced by the
# default, with the same one-line warning the start scripts print, not kept.
sed -i 's/^SANDBOX_MEMORY_GB=.*/SANDBOX_MEMORY_GB=abc/' "$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$proj")-agent/.env"
run --display=none --no-start "$proj"
assert_contains "an invalid remembered size falls back to 6" "$(envfile)" 'SANDBOX_MEMORY_GB=6'
assert_contains "and is named with its file"                 "$(cat "$tmp/out")" "SANDBOX_MEMORY_GB is 'abc' in $AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$proj")-agent/.env, not a whole number of GB; counting 6 GB."
TESTS_RUN=$((TESTS_RUN + 1))
case "$(cat "$tmp/out")" in
    *'keeping abc'*) _fail "an invalid size is not reported as kept" "$(cat "$tmp/out")" ;;
    *)               _pass "an invalid size is not reported as kept" ;;
esac
for bad in 0 '' 6g; do
    bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start --memory="$bad" "$proj" \
        >"$tmp/bad" 2>&1 && rc=0 || rc=$?
    assert_eq       "--memory=$bad exits 2"      "$rc" '2'
    assert_contains "--memory=$bad is explained" "$(cat "$tmp/bad")" "Invalid --memory=$bad: a whole number of GB"
done

# The user's language: the host's locale unless --language says otherwise, remembered per sandbox.
# SANDBOX_LANGUAGE is recorded in .env (an empty value is the remembered "no language"); the three
# locale variables are set explicitly so the test does not depend on the machine's own.
lang_proj() { local d="$tmp/work/$1"; mkdir -p "$d"; printf '%s' "$d"; }
lang_env() { cat "$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$1")-agent/.env"; }
lang_run() {   # <project> <LC_ALL> <LC_MESSAGES> <LANG> [create options]
    local p="$1" a="$2" m="$3" l="$4"; shift 4
    LC_ALL="$a" LC_MESSAGES="$m" LANG="$l" bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$@" "$p" >"$tmp/out" 2>&1 || true
}
p=$(lang_proj l1); lang_run "$p" de_DE.UTF-8 '' pl_PL.UTF-8
assert_contains "LC_ALL beats LANG, the encoding is stripped" "$(lang_env "$p")" 'SANDBOX_LANGUAGE=de_DE'
p=$(lang_proj l2); lang_run "$p" '' '' en_US.UTF-8@euro
assert_contains "LANG alone, encoding and modifier stripped" "$(lang_env "$p")" 'SANDBOX_LANGUAGE=en_US'
p=$(lang_proj l3); lang_run "$p" '' fr_FR.UTF-8 pl_PL.UTF-8
assert_contains "LC_MESSAGES beats LANG" "$(lang_env "$p")" 'SANDBOX_LANGUAGE=fr_FR'
p=$(lang_proj l4); lang_run "$p" C '' pl_PL.UTF-8
assert_eq "LC_ALL=C gives no language, LANG is not consulted" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=.\+')/$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '0/1'
p=$(lang_proj l5); lang_run "$p" '' '' POSIX
assert_eq "LANG=POSIX gives no language" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
p=$(lang_proj l6); lang_run "$p" '' '' C.UTF-8
assert_eq "LANG=C.UTF-8 gives no language" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
p=$(lang_proj l7); lang_run "$p" '' '' ''
assert_eq "no locale variable gives no language" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
# remembered: the host's locale at first creation stays, until an option changes it
p=$(lang_proj l8); lang_run "$p" '' '' pl_PL.UTF-8
lang_run "$p" '' '' en_US.UTF-8
assert_contains "the first derived value is remembered" "$(lang_env "$p")" 'SANDBOX_LANGUAGE=pl_PL'
lang_run "$p" '' '' en_US.UTF-8 --language=de-DE
assert_contains "--language overrides the remembered value" "$(lang_env "$p")" 'SANDBOX_LANGUAGE=de-DE'
lang_run "$p" '' '' pl_PL.UTF-8
assert_contains "the option's value is remembered from then on" "$(lang_env "$p")" 'SANDBOX_LANGUAGE=de-DE'
assert_eq "and the key is written once" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=')" '1'
lang_run "$p" '' '' pl_PL.UTF-8 --language=POSIX
assert_eq "--language=POSIX turns it off" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
lang_run "$p" '' '' pl_PL.UTF-8
assert_eq "off is remembered too, the host locale does not return" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
# the final value is checked, whatever its source: a bad locale or remembered value is no language, with a warning
l35=$(printf 'a%.0s' $(seq 1 35)); l36=${l35}a
p=$(lang_proj l9); lang_run "$p" '' '' '/opt/my locale'
assert_eq "a locale with a space is no language" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
assert_contains "and the warning names it" "$(cat "$tmp/out")" "/opt/my locale"
p=$(lang_proj l10); lang_run "$p" '' '' "$(printf 'pl_PL\nSANDBOX_MEMORY_GB=64')"
assert_eq "a newline in the locale never reaches .env" "$(lang_env "$p" | grep -c 'SANDBOX_MEMORY_GB=64')" '0'
assert_eq "and is no language" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
p=$(lang_proj l11); lang_run "$p" '' '' "$l36"
assert_eq "a derived value over 35 characters is no language" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
p=$(lang_proj l12); lang_run "$p" '' '' pl_PL.UTF-8 --language="$l35"
assert_contains "35 characters are accepted" "$(lang_env "$p")" "SANDBOX_LANGUAGE=$l35"
sed -i 's/^SANDBOX_LANGUAGE=.*/SANDBOX_LANGUAGE=bad value/' "$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$p")-agent/.env"
lang_run "$p" '' '' pl_PL.UTF-8
assert_eq "a bad remembered value is no language" "$(lang_env "$p" | grep -c '^SANDBOX_LANGUAGE=$')" '1'
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start --language="$l36" "$proj" >"$tmp/bad" 2>&1 && rc=0 || rc=$?
assert_eq       "--language over 35 characters exits 2" "$rc" '2'
assert_contains "and is explained" "$(cat "$tmp/bad")" "Invalid --language=$l36: at most 35 characters"
p=$(lang_proj l13); lang_run "$p" '' '' pl_PL.UTF-8
lang_run "$p" '' '' en_US.UTF-8
assert_contains "a bare re-run says what it kept" "$(cat "$tmp/out")" 'keeping language pl_PL (pass --language=... to change it)'
for bad in 'pl.UTF-8' 'pl PL' 'pl/PL' 'pl;x' 'pl@euro'; do
    LANG=pl_PL.UTF-8 bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start --language="$bad" "$proj" \
        >"$tmp/bad" 2>&1 && rc=0 || rc=$?
    assert_eq       "--language=$bad exits 2"      "$rc" '2'
    assert_contains "--language=$bad is explained" "$(cat "$tmp/bad")" "Invalid --language=$bad: letters, digits, _ and - only"
done

# Contradictory flags are a usage error, not last-one-wins.
bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --with-docker --no-docker "$proj" \
    >"$tmp/both" 2>&1 && rc=0 || rc=$?
assert_eq       "both flags exit 2"    "$rc" '2'
assert_contains "both flags explained" "$(cat "$tmp/both")" 'not both'

help=$(bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --help 2>&1)
assert_contains "help documents xpra in auto"   "$help" 'else xpra'
assert_contains "help documents --no-docker"    "$help" '--no-docker'
assert_contains "help says rebuild is shared"   "$help" 'shared by every project'
assert_contains "help lists ai-sandbox-account" "$help" 'ai-sandbox-account'
assert_contains "help lists ai-sandbox-gc"      "$help" 'ai-sandbox-gc'
assert_contains "help lists sandbox-doctor"     "$help" 'sandbox-doctor'
assert_contains "help explains the layout"      "$help" '~/.ai-sandbox'
assert_contains "help notes stickiness"         "$help" 'Remembered'
assert_contains "help documents --memory"       "$help" '--memory=GB'
assert_contains "help names the budget key"     "$help" 'AI_SANDBOX_MEMORY_BUDGET_GB'
assert_contains "help documents --language"     "$help" '--language=TAG'

# The Dockerfile must not append a subuid range unconditionally: useradd on
# Ubuntu 22.04 already allocates one, leaving a duplicate line in each file.
df="$AI_SANDBOX_ROOT/image/build/Dockerfile"
[ -f "$df" ] || df="$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$proj")-agent/build/Dockerfile"
assert_contains "subuid append is guarded" "$(cat "$df")" 'grep -q "^${USER_NAME}:" /etc/subuid'

# O-TEXT: the usage names who writes the budget and states the passphrase limit of --outdated
usage=$(bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --help | tr '\n' ' ' | tr -s ' ')
assert_contains "usage: ai-sandbox-install asks for the budget" "$usage" "which ai-sandbox-install asks for and writes into ~/.ai-sandbox/config"
assert_contains "usage: --outdated states what bounds the passphrase promise" "$usage" "an agent that already runs is used as it is, and how long it keeps the key bounds that"

rm -rf "$tmp"
finish
