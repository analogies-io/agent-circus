#!/usr/bin/env bash
# C-RECREATE "Stored": SANDBOX_GENERATION is a content hash over the files MANIFEST lists under
# the kind `generation`, removed before create's first write in the sandbox directory and
# written last, only when the image matches. A sandbox is outdated when the key is absent or
# differs from the installed revision's hash; stale takes precedence.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"
export DOCKER_STUB_IMAGES="ai-sandbox:base-u$(id -u) ai-sandbox:base-gui-u$(id -u) ai-sandbox:docker-u$(id -u) ai-sandbox:docker-gui-u$(id -u)"
CREATE="$REPO_ROOT/bin/ai/create-ai-sandbox.sh"
proj="$tmp/work/proj"; mkdir -p "$proj"
touch "$HOME/.bashrc"
dir=$(ai_sandbox_dir_for "$proj")
want=$(ai_sandbox_generation_hash "$AI_SANDBOX_ROOT/installed/current")

# --- the hash: what it covers and what it does not -----------------------------------------
assert_ne "the hash is a digest" "$want" ""
copy="$tmp/copy"; mkdir -p "$copy"; cp -a "$REPO_ROOT/bin" "$REPO_ROOT/tools" "$copy/"
assert_eq "a copy of the tree has the same hash" "$(ai_sandbox_generation_hash "$copy")" "$want"
printf '# x\n' >> "$copy/bin/ai/create.d/options.sh"
assert_ne "a change in create.d changes it" "$(ai_sandbox_generation_hash "$copy")" "$want"
cp -a "$REPO_ROOT/bin/ai/create.d/options.sh" "$copy/bin/ai/create.d/options.sh"
printf '# x\n' >> "$copy/bin/ai/image/entrypoint.sh"
assert_ne "a change in an image file changes it" "$(ai_sandbox_generation_hash "$copy")" "$want"
cp -a "$REPO_ROOT/bin/ai/image/entrypoint.sh" "$copy/bin/ai/image/entrypoint.sh"
printf '# x\n' >> "$copy/bin/ai/ai-sandbox-install"
printf '# x\n' >> "$copy/bin/ai/ai-sandbox-stop"
assert_eq "a change in a host command outside the kind does not" "$(ai_sandbox_generation_hash "$copy")" "$want"
# the host-only code (the check table and the doctor, C-DOCTOR) is outside the kind
printf '# x\n' >> "$copy/bin/ai/ai-sandbox-host-checks.sh"
printf '# x\n' >> "$copy/bin/ai/ai-sandbox-doctor"
assert_eq "a change in the host-checks file or the doctor does not change it" "$(ai_sandbox_generation_hash "$copy")" "$want"
assert_eq "the host-checks file is listed as a source and not as generation" \
    "$(grep -c -E '^source bin/ai/ai-sandbox-host-checks.sh$' "$REPO_ROOT/bin/ai/MANIFEST")/$(grep -c -E '^generation bin/ai/ai-sandbox-host-checks.sh$' "$REPO_ROOT/bin/ai/MANIFEST")" "1/0"

# --- a full create writes the key, last ---------------------------------------------------------
bash "$CREATE" --display=none "$proj" >"$tmp/out" 2>&1 || { echo "create failed:"; tail -20 "$tmp/out"; }
assert_eq "a create that started it records the hash" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" "$want"
# .env is the container's env_file: compose hashes it into the container's config, so a key written
# after 'up' would make the next start replace the container. It must be there when 'up' runs.
assert_eq "the key is already in .env when compose up runs (no re-creation at the next start)" \
    "$(sed -n 's/^SANDBOX_GENERATION=//p' "$DOCKER_STUB_LOG.up-env")" "$want"
assert_eq "it is not outdated" "$(ai_sandbox_outdated_reason "$dir")" ""
assert_eq "and needs no re-creation" "$(ai_sandbox_recreate_reason "$dir")" ""

# --- a different installed hash: outdated -----------------------------------------------------
ai_sandbox_env_set "$dir" SANDBOX_GENERATION 0123abcd
assert_contains "a key that differs is outdated" "$(ai_sandbox_outdated_reason "$dir")" "outdated"
assert_contains "the combined reason says outdated too" "$(ai_sandbox_recreate_reason "$dir")" "outdated"
ai_sandbox_env_unset "$dir" SANDBOX_GENERATION
assert_contains "no key is outdated" "$(ai_sandbox_outdated_reason "$dir")" "outdated"
assert_eq "the key is gone from .env" "$(grep -c '^SANDBOX_GENERATION=' "$dir/.env")" 0
assert_contains "the other managed keys stay" "$(cat "$dir/.env")" "SANDBOX_MEMORY_GB="
# a sandbox without the key starts and works as before (P5)
msg=$(cd "$proj" && DOCKER_STUB_RUNNING=false bash "$AI_SANDBOX_ROOT/bin/ai-sandbox" true 2>&1); r=$?
assert_eq "a sandbox without the key still starts" "$r" 0

# --- stale takes precedence ----------------------------------------------------------------------
cp "$dir/docker-compose.yml" "$tmp/compose.ok"
sed -i "s|\"$AI_SANDBOX_ROOT/installed/current/tools:|\"/old/checkout/tools:|" "$dir/docker-compose.yml"
assert_contains "a stale sandbox is reported as stale, though it is also outdated" "$(ai_sandbox_recreate_reason "$dir")" "stale"
cp "$tmp/compose.ok" "$dir/docker-compose.yml"

# --- a create that fails after its first removal and before compose_env leaves it outdated ----
bash "$CREATE" --display=none "$proj" >"$tmp/out" 2>&1
assert_eq "re-created: current again" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" "$want"
mv "$HOME/.gemini" "$HOME/.gemini.real"; printf 'not a directory\n' > "$HOME/.gemini"
bash "$CREATE" --display=none "$proj" >"$tmp/out" 2>&1; r=$?
rm -f "$HOME/.gemini"; mv "$HOME/.gemini.real" "$HOME/.gemini"
assert_ne "a create failing in the rules stage fails" "$r" 0
assert_eq "and has removed the key before it" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" ""
assert_contains "so the sandbox is outdated" "$(ai_sandbox_outdated_reason "$dir")" "outdated"

# --- a running sandbox is refused before anything is removed ---------------------------------
bash "$CREATE" --display=none "$proj" >"$tmp/out" 2>&1
assert_eq "re-created again" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" "$want"
DOCKER_STUB_RUNNING=true bash "$CREATE" --display=none "$proj" >"$tmp/out" 2>&1; r=$?
assert_ne "create refuses a running sandbox" "$r" 0
assert_eq "and leaves its key" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" "$want"

# --- written only when the image matches ---------------------------------------------------------
rm -f "$AI_SANDBOX_ROOT"/image/*.stamp
bash "$CREATE" --display=none --no-start "$proj" >"$tmp/out" 2>&1
assert_eq "--no-start with no image stamp (never built here) records nothing" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" ""
bash "$CREATE" --display=none "$proj" >"$tmp/out" 2>&1
assert_eq "a create that builds the image records it" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" "$want"
bash "$CREATE" --display=none --no-start "$proj" >"$tmp/out" 2>&1
assert_eq "--no-start with a matching image stamp records it again" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" "$want"
export DOCKER_STUB_IMAGES=""
bash "$CREATE" --display=none --no-start "$proj" >"$tmp/out" 2>&1
assert_eq "--no-start with the image gone from docker records nothing" "$(ai_sandbox_env_value "$dir" SANDBOX_GENERATION)" ""

rm -rf "$tmp"
finish
