#!/usr/bin/env bash
# Two sandboxes must never share an X display number: the second one cannot
# authenticate to a server started with the first one's cookie.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
. "$REPO_ROOT/bin/ai/ai-sandbox-lib.sh"

fake_home >/dev/null; tmp="$FAKE_HOME_DIR"

run()  { bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=none --no-start "$1" >"$tmp/out" 2>&1 || true; }
dir()  { printf '%s' "$AI_SANDBOX_ROOT/$(ai_sandbox_project_id "$1")-agent"; }
num()  { sed -n 's/^SANDBOX_DISPLAY_NUM=//p' "$(dir "$1")/.env" | tail -n 1; }
# The historical formula: 80 slots, so collisions are easy to manufacture.
slot() { printf '%s' "$(( $(printf '%s' "$(ai_sandbox_project_id "$1")" | cksum | cut -d' ' -f1) % 80 ))"; }

a="$tmp/work/a"; mkdir -p "$a"
i=0
while b="$tmp/work/b$i"; [ "$(slot "$b")" != "$(slot "$a")" ]; do i=$((i + 1)); done
mkdir -p "$b"

run "$a"; run "$b"
assert_eq "first sandbox keeps the hash-derived number" "$(num "$a")" "$(( 100 + $(slot "$a") ))"
assert_ne "colliding sandbox gets a different number"   "$(num "$b")" "$(num "$a")"
assert_contains "start-display.sh uses the allocated number" \
    "$(cat "$(dir "$b")/start-display.sh")" "NUM=\"$(num "$b")\""

before=$(num "$b")
run "$b"
assert_eq "the number is sticky across re-runs" "$(num "$b")" "$before"

# A sandbox created before numbers were recorded still occupies its implicit slot.
sed -i '/^SANDBOX_DISPLAY_NUM=/d' "$(dir "$b")/.env"
rm -rf "$(dir "$a")"
run "$a"
assert_ne "a legacy sandbox's implicit number is avoided" "$(num "$a")" "$(( 100 + $(slot "$a") ))"

# --- O11: the socket directory is made, filled and emptied without following a link (T09, W9, D20, D26)
# Stand-ins for the X servers: Xephyr binds the socket path of its display number and waits.
stubs="$tmp/xstubs"; mkdir -p "$stubs"
printf '%s\n' '#!/usr/bin/env python3' 'import os, socket, sys, time' \
    'p = "/tmp/.X11-unix/X" + sys.argv[1].lstrip(":")' 'os.path.lexists(p) and os.unlink(p)' \
    's = socket.socket(socket.AF_UNIX); s.bind(p)' 'time.sleep(120)' > "$stubs/Xephyr"
printf '#!/bin/sh\nexit 0\n' > "$stubs/Xvfb"; cp "$stubs/Xvfb" "$stubs/xpra"; cp "$stubs/Xvfb" "$stubs/xauth"; chmod +x "$stubs"/*
x11_made=no; [ -d /tmp/.X11-unix ] || { mkdir -p /tmp/.X11-unix && x11_made=yes; }
cleanup_x() {
    pkill -f "$stubs/Xephyr" 2>/dev/null || true
    [ -z "${sockdir:-}" ] || { rm -f "${sockdir:?}/X${xnum:-0}"; rmdir "$sockdir" 2>/dev/null || true; }
    [ -z "${xsockdir:-}" ] || rmdir "$xsockdir" 2>/dev/null || true
    [ -z "${xnum:-}" ] || rm -f "/tmp/.X11-unix/X$xnum"
    [ "$x11_made" = yes ] && rmdir /tmp/.X11-unix 2>/dev/null || true
}
trap 'cleanup_x; _home_guard_check || exit 1' EXIT
createx() {   # <mode> <project>
    PATH="$stubs:$PATH" bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display="$1" --no-start "$2" >"$tmp/outx" 2>&1 || cat "$tmp/outx"
}
pn="$tmp/work/nested"; mkdir -p "$pn"; createx nested "$pn"
px="$tmp/work/xpra"; mkdir -p "$px"; createx xpra "$px"
xsockdir=$(sed -n 's/^SOCK_DIR="\(.*\)"$/\1/p' "$(dir "$px")/start-display.sh")
for pj in "$pn" "$px"; do
    d=$(dir "$pj")
    for f in "$d/start-display.sh" "$d/stop-display.sh"; do
        assert_eq "O11: $(basename "$f") of $(basename "$pj") holds no mkdir, chmod, ln or rm that names the socket directory" \
            "$([ -f "$f" ] || { echo "missing: $f"; exit; }; grep -vE '\bnofollow (mkdir|hardlink|remove) ' "$f" | grep -cE '\b(mkdir|chmod|ln|rm)\b.*(SOCK_DIR|SOCK_REL|X11_SOCKET_DIR|\.ai-sandbox-)')" 0
    done
done
assert_eq "O11: display.sh holds no mkdir, chmod, ln or rm that names the socket directory" \
    "$(grep -vE 'ai_sandbox_nofollow|\bnofollow (mkdir|hardlink|remove) ' "$REPO_ROOT/bin/ai/create.d/display.sh" | grep -cE '\b(mkdir|chmod|ln|rm)\b.*(SOCK_DIR|SOCK_REL|X11_SOCKET_DIR)')" 0
assert_contains "O11: start-display.sh makes the directory and publishes the socket through the function" \
    "$(cat "$(dir "$pn")/start-display.sh")" "hardlink"
assert_contains "O11: stop-display.sh removes the socket through the function" "$(cat "$(dir "$pn")/stop-display.sh")" "remove"
sockdir=$(sed -n 's/^SOCK_DIR="\(.*\)"$/\1/p' "$(dir "$pn")/start-display.sh")
xnum=$(num "$pn")
assert_eq "O11: create made the socket directory 0700" "$(stat -c %a "$sockdir")" 700

# Running the generated scripts: the socket is published, then removed at stop
PATH="$stubs:$PATH" bash "$(dir "$pn")/start-display.sh" >"$tmp/start.out" 2>&1; rc=$?
assert_eq "O11: start-display.sh exits 0" "$rc" 0
assert_eq "O11: the socket is published in the directory" "$([ -S "$sockdir/X$xnum" ] && echo yes)" yes
assert_eq "O11: and is the same inode as the server's socket" "$([ "$sockdir/X$xnum" -ef "/tmp/.X11-unix/X$xnum" ] && echo yes)" yes
PATH="$stubs:$PATH" bash "$(dir "$pn")/stop-display.sh" >"$tmp/stop.out" 2>&1; rc=$?
assert_eq "O11: stop-display.sh exits 0" "$rc" 0
assert_eq "O11: and removes the published socket" "$([ -e "$sockdir/X$xnum" ] && echo yes || echo no)" no

# A link a sandbox put at the socket directory (a --display=host sandbox writes /tmp/.X11-unix)
snapt() { ( cd "$1" && find . | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s %s\n' "$f" "$(stat -c %a "$f")" "$([ -f "$f" ] && sha256sum < "$f")"; done ); }
mkdir -p "$tmp/trap"; printf 'trap\n' > "$tmp/trap/X$xnum"; t0=$(snapt "$tmp/trap")
rmdir "$sockdir"; ln -s "$tmp/trap" "$sockdir"
PATH="$stubs:$PATH" bash "$(dir "$pn")/stop-display.sh" >/dev/null 2>&1
assert_eq "O11: stop-display.sh through a link at the directory leaves the trap unchanged" "$(snapt "$tmp/trap")" "$t0"
PATH="$stubs:$PATH" bash "$(dir "$pn")/start-display.sh" >"$tmp/start2.out" 2>&1; rc=$?
assert_eq "O11: start-display.sh through a link at the directory fails" "$([ "$rc" -ne 0 ] && echo yes)" yes
assert_eq "O11: and leaves the trap unchanged" "$(snapt "$tmp/trap")" "$t0"
# L8: the message does not guess the cause; the function's own line above it names it
assert_contains "L8: the failure text says it could not make the directory and points at the line above" \
    "$(cat "$tmp/start2.out")" "could not make $sockdir (see the line above)"
rm -f "$sockdir"

# --- The requirements of a display mode: what create refuses with, word for word
# A PATH without the display programs, so that the result does not depend on what this host has.
farm="$tmp/farm"; mkdir -p "$farm"
IFS=: read -r -a pathdirs <<<"$PATH"
for d in "${pathdirs[@]}"; do
    for f in "$d"/*; do
        case ${f##*/} in xpra|Xvfb|Xephyr|xauth|mcookie) continue ;; esac
        [ -e "$farm/${f##*/}" ] || [ -L "$farm/${f##*/}" ] || ln -s "$f" "$farm/${f##*/}"
    done
done
have="$tmp/have"
tools() { rm -rf "${have:?}"; mkdir -p "$have"; local t; for t in "$@"; do cp "$stubs/Xvfb" "$have/$t"; done; }
pr="$tmp/work/req"; mkdir -p "$pr" "$tmp/rt"
denv() { env -u WAYLAND_DISPLAY -u DISPLAY PATH="$have:$farm" XDG_RUNTIME_DIR="$tmp/rt" "$@"; }
# refuses <label> <mode> <expected message> [VAR=value...]
refuses() {
    local label=$1 mode=$2 want=$3 rc=0 out; shift 3
    out=$(denv "$@" bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display="$mode" --no-start "$pr" 2>&1) || rc=$?
    assert_eq "$label: create exits 1" "$rc" 1
    assert_eq "$label: create's message" "$(sed -n '/^ERROR: /,$p' <<<"$out")" "ERROR: $want"
}
tools
refuses "wayland, no variable" wayland "--display=wayland but WAYLAND_DISPLAY is not set."
refuses "wayland, no socket" wayland "Wayland socket $tmp/rt/wl-9 not found." WAYLAND_DISPLAY=wl-9
refuses "xpra, nothing" xpra "'xpra' is required but not installed. Install with: sudo apt install xpra xvfb"
tools xpra
refuses "xpra, no Xvfb" xpra "'Xvfb' is required but not installed. Install with: sudo apt install xvfb"
tools xpra Xvfb
refuses "xpra, no xauth" xpra "'xauth' is required but not installed."
tools xpra Xvfb xauth
refuses "xpra, no mcookie" xpra "'mcookie' is required but not installed. Part of the 'util-linux' package."
tools
refuses "nested, nothing" nested "'Xephyr' is required but not installed. Install with: sudo apt install xserver-xephyr"
tools Xephyr
refuses "nested, no xauth" nested "'xauth' is required but not installed."
tools Xephyr xauth
refuses "nested, no mcookie" nested "'mcookie' is required but not installed. Part of the 'util-linux' package."
refuses "host, no DISPLAY" host "--display=host but DISPLAY is not set."
tools
refuses "host, no xauth" host "'xauth' is required but not installed." DISPLAY=:0
nobackend="No isolated display backend available.
  This host has no Wayland session, and neither xpra nor Xephyr is installed.
  Fix with one of:
    sudo apt install xpra xvfb           # then re-run (seamless windows, isolated)
    sudo apt install xserver-xephyr      # then re-run (one nested window, isolated)
    $REPO_ROOT/bin/ai/create-ai-sandbox.sh --display=none                    # CLI agents only
    $REPO_ROOT/bin/ai/create-ai-sandbox.sh --display=host                    # UNSAFE: shares your real X display"
refuses "auto, no backend" auto "$nobackend"
tools xpra Xvfb
out=$(denv bash "$REPO_ROOT/bin/ai/create-ai-sandbox.sh" --display=auto --no-start "$pr" 2>&1) || true
assert_eq "auto: the backend is chosen first, its other programs are asked for later" \
    "$(grep -E '^  mode: |^ERROR: ' <<<"$out")" "  mode: xpra
ERROR: 'xauth' is required but not installed."

# display_unmet: the same requirements, reported to a caller that has none of create's helpers
unmet() {   # <mode> [VAR=value...]; prints the message, then the status
    local mode=$1; shift
    denv "$@" bash -c 'set -euo pipefail; . "$1"; rc=0; display_unmet "$2" || rc=$?; echo "rc=$rc"' \
        unmet "$REPO_ROOT/bin/ai/create.d/display.sh" "$mode" 2>&1
}
tools
assert_eq "display_unmet: none asks for nothing" "$(unmet none)" "rc=0"
assert_eq "display_unmet: a value create does not remember asks for nothing" "$(unmet '')" "rc=0"
assert_eq "display_unmet: wayland without its variable" "$(unmet wayland)" \
    "--display=wayland but WAYLAND_DISPLAY is not set.
rc=1"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$tmp/rt/wl-1"
assert_eq "display_unmet: wayland with its socket" "$(unmet wayland WAYLAND_DISPLAY=wl-1)" "rc=0"
assert_eq "display_unmet: xpra names the first missing program" "$(unmet xpra)" \
    "'xpra' is required but not installed. Install with: sudo apt install xpra xvfb
rc=1"
assert_contains "display_unmet: auto with no backend" "$(unmet auto)" "No isolated display backend available."
assert_eq "display_unmet: auto with a Wayland session" "$(unmet auto WAYLAND_DISPLAY=wl-1)" "rc=0"
tools xpra Xvfb xauth mcookie
assert_eq "display_unmet: xpra with everything" "$(unmet xpra)" "rc=0"
tools Xephyr xauth mcookie
assert_eq "display_unmet: nested with everything" "$(unmet nested)" "rc=0"
tools xauth
assert_eq "display_unmet: host with everything" "$(unmet host DISPLAY=:0)" "rc=0"

rm -rf "$tmp"
finish
