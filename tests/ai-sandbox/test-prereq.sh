#!/usr/bin/env bash
# The host prerequisites (C-DOCTOR check 2): one function in the lib, every missing item
# reported with its fix, and create-ai-sandbox.sh stops when any is missing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"
LIB="$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"; . "$LIB"
BASH_BIN=$(command -v bash)
# A PATH holding only the commands the function may call, so a command can be left out.
mkpath() {   # <dir> <command>...: links to the real commands, plus the stub docker
    mkdir -p "$1"
    local c
    for c in "${@:2}"; do ln -sf "$(command -v "$c")" "$1/$c"; done
    ln -sf "$REPO_ROOT/tests/ai-sandbox/stub/docker" "$1/docker"
    ln -sf "$BASH_BIN" "$1/bash"   # the stub's own interpreter
}
findings() {   # <PATH> [env...]: the function's output under that PATH
    env PATH="$1" "${@:2}" "$BASH_BIN" -c ". '$LIB'; ai_sandbox_prerequisite_findings"
}
ALL="git rsync python3 id tr grep apt-get"
mkpath "$tmp/all" $ALL
assert_eq "everything present: no finding" "$(findings "$tmp/all")" ""

mkpath "$tmp/nogit" rsync python3 id tr grep apt-get
out=$(findings "$tmp/nogit")
assert_contains "a missing git is named" "$out" "'git' is not installed|sudo apt install git"

mkpath "$tmp/none" id tr grep apt-get
out=$(findings "$tmp/none")
assert_contains "git, rsync and python3 are all reported at once (not only the first)" "$out" "'git' is not installed"
assert_contains "rsync too" "$out" "'rsync' is not installed|sudo apt install rsync"
assert_contains "python3 too" "$out" "'python3' is not installed|sudo apt install python3"

mkpath "$tmp/noapt2" rsync python3 id tr grep
out=$(findings "$tmp/noapt2")
assert_contains "without apt-get no apt line is named" "$out" "'git' is not installed|install git with your package manager"

out=$(findings "$tmp/all" DOCKER_STUB_NO_BUILDX=1)
assert_contains "no buildx: named with its fix" "$out" "'docker buildx' (BuildKit) is required: the image build uses cache mounts|sudo apt install docker-buildx-plugin"

out=$(findings "$tmp/all" DOCKER_STUB_NO_DAEMON=1)
assert_contains "a docker the user cannot use: the group fix" "$out" 'sudo usermod -aG docker "$USER" (then log in again)'

rm -f "$tmp/all/docker"
out=$(findings "$tmp/all")
assert_contains "no docker: named" "$out" "'docker' is not installed|install Docker Engine"

# create stops when any is missing, and names all of them
proj="$tmp/work/p"; mkdir -p "$proj"
out=$(DOCKER_STUB_NO_BUILDX=1 PATH="$tmp/nogit:$PATH" bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --no-start "$proj" 2>&1); rc=$?
assert_ne "create refuses with a prerequisite missing" "$rc" 0
assert_contains "and names buildx" "$out" "'docker buildx' (BuildKit) is required"
assert_contains "and gives its fix" "$out" "fix: "
assert_no_file "and wrote nothing into the root" "$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$proj" 2>/dev/null)-agent"

rm -rf "$tmp"
finish
