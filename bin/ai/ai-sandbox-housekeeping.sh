# Host-only code that ai-sandbox-doctor, ai-sandbox-gc and ai-sandbox-rm share: the state of a sandbox's container
# and project, the unused untagged ai-sandbox images and the removal of a sandbox or of its container. Outside the MANIFEST kind 'generation' on purpose, like
# ai-sandbox-host-checks.sh: nothing here is read by create. Needs ai-sandbox-lib.sh sourced first.
# Rule for every docker query: a failed one means "unknown", never "unused" or "stopped".

# reads-outside: the build history of images that any revision's create has built. image/ writes this file in
# one RUN instruction, so its path in 'docker history' says an image is ai-sandbox's (PROJECT_MAP.md,
# coupling register). No label: images built before this command carry only this.
AI_SANDBOX_IMAGE_MARKER=/etc/ai-sandbox-release

ai_sandbox_docker_answers() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

# <recorded path, absolute> -> present | gone, or why it cannot be told: missing-above | empty-above |
# unreadable-above | unreachable. 'gone' needs a parent that can be listed, is not empty and has no entry of
# that name: an unmounted disk leaves a missing or empty parent, or an entry that nothing can stat.
ai_sandbox_path_presence() {
    local p=$1 parent listing
    [ "$p" = / ] || p=${p%/}
    if [ -e "$p" ] || [ -L "$p" ]; then echo present; return 0; fi
    parent=${p%/*}; parent=${parent:-/}
    if [ ! -d "$parent" ]; then echo missing-above
    elif [ ! -x "$parent" ] || ! listing=$(command ls -A -N -- "$parent" 2>/dev/null); then echo unreadable-above
    elif [ -z "$listing" ]; then echo empty-above
    elif grep -qxF -- "${p##*/}" <<<"$listing"; then echo unreachable
    else echo gone; fi
}

# The project paths a sandbox directory records, each once: the .env stamp first, then project-path.
ai_sandbox_recorded_paths() {   # <sandbox dir>
    local p first=""
    for p in "$(ai_sandbox_env_value "$1" SANDBOX_PROJECT_DIR)" "$(head -n 1 "$1/project-path" 2>/dev/null)"; do
        case $p in /*) ;; *) continue ;; esac
        [ "$p" = "$first" ] || printf '%s\n' "$p"
        first=${first:-$p}
    done
}

# <sandbox dir> -> present | unrecorded | unavailable | gone, from every recorded path. Only 'gone' may be
# removed: nothing is at any of them, and that can be told for each.
ai_sandbox_project_presence() {
    local p state=unrecorded
    while IFS= read -r p; do
        case $(ai_sandbox_path_presence "$p") in
            present) echo present; return 0 ;;
            gone) [ "$state" != unrecorded ] || state=gone ;;
            *) state=unavailable ;;
        esac
    done < <(ai_sandbox_recorded_paths "$1")
    echo "$state"
}

# What ai-sandbox-gc and ai-sandbox-doctor both say of the recorded paths, naming each with its own state.
# Prints nothing for a sandbox whose one recorded path is there, or that records none.
ai_sandbox_project_note() {   # <sandbox dir>
    local p state words out="" n=0 odd=no
    while IFS= read -r p; do
        state=$(ai_sandbox_path_presence "$p")
        [ "$state" = present ] || odd=yes
        case $state in
            present) words="is there" ;;
            gone) words="is not there" ;;
            missing-above) words="is not there and the directory above it is missing (a disk not mounted?)" ;;
            empty-above) words="is not there and the directory above it is empty (a disk not mounted?)" ;;
            unreadable-above) words="cannot be told: the directory above it cannot be read" ;;
            unreachable) words="is listed in the directory above it but cannot be reached (a disk not mounted?)" ;;
        esac
        n=$((n + 1)); out+="${out:+ and }$p $words"
    done < <(ai_sandbox_recorded_paths "$1")
    if [ "$n" -gt 1 ]; then echo "its recorded paths disagree: $out"
    elif [ "$odd" = yes ]; then echo "$out"; fi
}

# <container name> -> running | stopped | none (no such container) | unknown. Paused and restarting count
# as running: only a container that is down may be re-created or removed.
ai_sandbox_container_state() {
    local list name state
    list=$(docker ps -a --format '{{.Names}}'$'\t''{{.State}}' 2>/dev/null) || { echo unknown; return 0; }
    while IFS=$'\t' read -r name state; do
        [ "$name" = "$1" ] || continue
        case $state in exited|created|dead) echo stopped ;; *) echo running ;; esac
        return 0
    done <<<"$list"
    echo none
}

# <sandbox dir> <container name> -> current | older | none (no container) | unknown: the container's image id
# against the id of the tag the compose file's 'image:' names. A rebuild moves the tag and leaves the container.
ai_sandbox_image_state() {
    local tag have want
    case $(ai_sandbox_container_state "$2") in
        none) echo none; return 0 ;;
        unknown) echo unknown; return 0 ;;
    esac
    tag=$(sed -n 's/^    image: "\(.*\)"$/\1/p' "$1/docker-compose.yml" 2>/dev/null | head -n 1)
    if [ -z "$tag" ] || ! have=$(docker inspect -f '{{.Image}}' "$2" 2>/dev/null) || [ -z "$have" ] \
       || ! want=$(docker image inspect -f '{{.Id}}' "$tag" 2>/dev/null) || [ -z "$want" ]; then echo unknown
    elif [ "$have" = "$want" ]; then echo current
    else echo older
    fi
}

# Docker prints sizes with decimal units.
ai_sandbox_size_bytes() {   # <1.2GB>
    awk -v s="$1" 'BEGIN { n = s + 0; u = s; sub(/^[0-9.]+/, "", u)
        m["B"] = 1; m["kB"] = 1e3; m["MB"] = 1e6; m["GB"] = 1e9; m["TB"] = 1e12
        if (!(u in m)) exit 1; printf "%.0f\n", n * m[u] }'
}
ai_sandbox_size_text() {   # <bytes>
    awk -v b="$1" 'BEGIN { if (b >= 1e9) printf "%.1f GB\n", b / 1e9
        else if (b >= 1e6) printf "%.0f MB\n", b / 1e6; else printf "%.0f kB\n", b / 1e3 }'
}

# Prints "<image id without sha256:> <unique size>" per image from 'docker system df -v', which can take
# long on a large host, so it has a limit. Returns 1 with the reason on stdout instead.
ai_sandbox_images_unique() {
    local limit=${AI_SANDBOX_DF_TIMEOUT:-30} json rc=0
    json=$(timeout "$limit" docker system df -v --format '{{json .}}' 2>/dev/null) || rc=$?
    case $rc in
        0) ;;
        124) echo "docker system df -v took over $limit s"; return 1 ;;
        *) echo "docker system df -v failed"; return 1 ;;
    esac
    # reads-outside: the JSON of 'docker system df -v' (Images[].ID, .UniqueSize)
    python3 -I -c 'import json, sys
for i in json.load(sys.stdin)["Images"]:
    print(i["ID"].split(":")[-1], i["UniqueSize"])' <<<"$json" 2>/dev/null \
        || { echo "docker system df -v answered, but not in the expected form"; return 1; }
}

# "frees ..." for the images whose ids are given. Layers are shared, so the freed size is a range: at least
# what is each image's own, at most their full sizes. Reads the caller's size, unique and why_no_unique.
ai_sandbox_images_range() {   # <image id>...
    local i u b least=0 most=0 why=$why_no_unique
    for i in "$@"; do
        b=$(ai_sandbox_size_bytes "${size[$i]}") || b=0
        most=$((most + b))
        u=${unique[$i]:-}
        if [ -n "$u" ] && b=$(ai_sandbox_size_bytes "$u"); then least=$((least + b))
        else why=${why:-"docker system df -v has no size for one of them"}; fi
    done
    if [ -z "$why" ]; then
        echo "  frees at least $(ai_sandbox_size_text "$least"), at most $(ai_sandbox_size_text "$most")"
    else
        echo "  frees at most $(ai_sandbox_size_text "$most") ($why)"
    fi
}

# "<name>\t<size>" per container, the size as 'docker ps -s' prints it: "<own layers> (virtual <all>)".
# reads-outside: that text; ai_sandbox_containers_freed reads its first word.
ai_sandbox_container_sizes() { docker ps -a -s --format '{{.Names}}'$'\t''{{.Size}}' 2>/dev/null; }

# One line for the space the removed containers' own layers take. An argument is the size of one container
# as above, empty when docker did not give it.
ai_sandbox_containers_freed() {   # <freed | would free> <size>...
    local verb=$1 s b sum=0 unknown=0; shift
    [ $# -gt 0 ] || return 0
    for s in "$@"; do
        if b=$(ai_sandbox_size_bytes "${s%% *}"); then sum=$((sum + b)); else unknown=$((unknown + 1)); fi
    done
    if [ "$unknown" = 0 ]; then echo "The containers removed $verb $(ai_sandbox_size_text "$sum") of their own layers."
    else echo "The containers removed $verb at least $(ai_sandbox_size_text "$sum") of their own layers ($unknown of them: size unknown)."; fi
}

# The sweep of the untagged images. 'list' changes nothing; 'remove' removes (docker rmi, never -f) the
# images that carry the marker and that no container uses. A tagged image is never listed or removed. The
# containers named are those the same run will remove: in 'list', what only they hold is shown as freed
# after that; 'remove' ignores the names, so it never takes an image that a container still holds.
# Returns 1 when docker could not say or a removal failed. Sets AI_SANDBOX_SWEEP_COUNT to the number of
# images it removes or would remove.
ai_sandbox_images_sweep() {   # <list|remove> [<container name>...]
    local mode=$1 listing cids cid line image name id history short rc=0 why_no_unique="" out n
    case $mode in list|remove) ;; *) echo "ai_sandbox_images_sweep: list or remove, not '$mode'" >&2; return 2 ;; esac
    shift
    AI_SANDBOX_SWEEP_COUNT=0
    local -A size=() unique=() holders=() leaving=()
    local -a ids=() now=() later=() kept=()
    for name in "$@"; do leaving[$name]=1; done
    if ! ai_sandbox_docker_answers; then
        echo "Images: docker does not answer; no image is listed or removed."
        return 1
    fi
    if ! listing=$(docker image ls --filter dangling=true --no-trunc --format '{{.ID}}'$'\t''{{.Size}}' 2>/dev/null); then
        echo "Images: docker could not list them; nothing is removed."
        return 1
    fi
    while IFS=$'\t' read -r id line; do
        [ -n "$id" ] || continue
        [ -n "${size[$id]:-}" ] || ids+=("$id")
        size[$id]=$line
    done <<<"$listing"
    # Which container holds which image. One failed answer and any image could be in use.
    if ! cids=$(docker ps -a -q --no-trunc 2>/dev/null); then
        echo "Images: docker could not list the containers; nothing is removed."
        return 1
    fi
    for cid in $cids; do
        if ! line=$(docker inspect -f '{{.Image}} {{.Name}}' "$cid" 2>/dev/null) || [ -z "${line%% *}" ]; then
            echo "Images: docker could not inspect a container; nothing is removed."
            return 1
        fi
        image=${line%% *}; name=${line#* }; name=${name#/}
        holders[$image]+="$name "
    done

    for id in ${ids[@]+"${ids[@]}"}; do
        short=${id#sha256:}; short=${short:0:12}
        if ! history=$(docker history --no-trunc --format '{{.CreatedBy}}' "$id" 2>/dev/null); then
            kept+=("$short  ${size[$id]}  its history could not be read; not removed"); rc=1
            continue
        fi
        local ours=no held=${holders[$id]:-} staying=0
        case $history in *"$AI_SANDBOX_IMAGE_MARKER"*) ours=yes ;; esac
        for name in $held; do [ "$mode" = list ] && [ -n "${leaving[$name]:-}" ] || staying=1; done
        held=${held% }; held=${held// /, }
        if [ "$ours" = no ] && [ -n "$held" ]; then
            kept+=("$short  ${size[$id]}  in use by $held")
        elif [ "$ours" = no ]; then
            kept+=("$short  ${size[$id]}  not ai-sandbox's (no marker in its history); remove with: docker rmi $short")
        elif [ -z "$held" ]; then now+=("$id")
        elif [ "$staying" = 0 ]; then later+=("$id")
        else kept+=("$short  ${size[$id]}  in use by $held"); fi
    done

    AI_SANDBOX_SWEEP_COUNT=$((${#now[@]} + ${#later[@]}))
    if [ "$AI_SANDBOX_SWEEP_COUNT" -gt 0 ]; then
        if out=$(ai_sandbox_images_unique); then
            while read -r id n; do
                [ -n "$id" ] && unique[sha256:$id]=$n
            done <<<"$out"
        else why_no_unique=$out; fi
    fi
    if [ "${#now[@]}" -eq 0 ]; then
        echo "No unused untagged ai-sandbox image."
    else
        if [ "$mode" = list ]; then echo "Unused untagged ai-sandbox images (would remove):"
        else echo "Removing unused untagged ai-sandbox images:"; fi
        ai_sandbox_images_range "${now[@]}"
        for id in "${now[@]}"; do
            short=${id#sha256:}; short=${short:0:12}
            if [ "$mode" = list ]; then echo "  $short  ${size[$id]}"
            # The listing can be old by now ('system df' runs in between), and 'rmi <id>' of an image that
            # has gained a tag takes the tag with it: ask again. A container made meanwhile makes rmi refuse.
            elif ! out=$(docker image inspect -f '{{len .RepoTags}}' "$id" 2>/dev/null); then
                echo "  $short: its tags could not be read; not removed"; rc=1
            elif [ "$out" != 0 ]; then echo "  $short  ${size[$id]}  has a tag now; kept"
            elif out=$(docker rmi "$id" 2>&1); then echo "  $short  ${size[$id]}  removed"
            else echo "  $short: could not be removed: ${out%%$'\n'*}"; rc=1; fi
        done
    fi
    if [ "${#later[@]}" -gt 0 ]; then
        echo "After the updates or removals above, also unused (would remove):"
        ai_sandbox_images_range "${later[@]}"
        for id in "${later[@]}"; do short=${id#sha256:}; echo "  ${short:0:12}  ${size[$id]}"; done
    fi
    if [ "${#kept[@]}" -gt 0 ]; then
        echo "Untagged images that stay:"
        printf '  %s\n' "${kept[@]}"
    fi
    # The build cache serves every project on the host, so it is only named.
    if out=$(timeout "${AI_SANDBOX_DF_TIMEOUT:-30}" docker system df --format '{{.Type}}'$'\t''{{.Size}}' 2>/dev/null); then
        n=$(sed -n 's/^Build Cache\t//p' <<<"$out")
        case $n in ''|0B) ;; *) echo "Build cache: $n; remove with: docker builder prune (it removes the cache of every project)" ;; esac
    fi
    return "$rc"
}

# 'compose down' without -v: the container and its network go, the volumes and the directory stay. Returns 1
# when the container is still there: with COMPOSE_PROJECT_NAME set in the user's shell, 'down' succeeds and
# removes nothing.
ai_sandbox_remove_container() {   # <sandbox dir> <name>
    docker compose -f "$1/docker-compose.yml" --env-file "$1/.env" down >/dev/null 2>&1 || return 1
    [ "$(ai_sandbox_container_state "$2")" = none ]
}

# The removal of one sandbox, which ai-sandbox-rm and gc share: its container with the build-cache volumes
# ('compose down -v'), its display, its directory. Never shared/ or image/, which other projects depend on.
# <before delete> is a function run with the sandbox directory once the container is gone; with one given, a
# container that stayed keeps the directory (ai-sandbox-rm gives none and removes the directory anyway).
# 0 removed; 1 the container stayed; 2 something of the directory is left (named, with the command that
# finishes it); 3 <before delete> failed, the directory is kept.
ai_sandbox_remove_sandbox() {   # <sandbox dir> <name> [<before delete>]
    local dir=$1 name=$2 before=${3:-} stayed=0 total
    if [ -f "$dir/docker-compose.yml" ]; then
        docker compose -f "$dir/docker-compose.yml" --env-file "$dir/.env" down -v 2>/dev/null || stayed=1
    else
        # a create that did not finish: nothing for compose to remove, unless a container exists after all
        [ "$(ai_sandbox_container_state "$name")" = none ] || stayed=1
    fi
    [ "$stayed" = 0 ] || [ -z "$before" ] || return 1
    # every command of stop-display.sh ends in '|| true'
    [ ! -x "$dir/stop-display.sh" ] || "$dir/stop-display.sh"
    [ -z "$before" ] || "$before" "$dir" || return 3
    # A root-owned leftover (left by the container user's sudo inside build-caches/,
    # spec assumption A4) cannot be deleted by the host user. Attempt the removal
    # and report what remains instead of letting 'set -e' abort mid-way.
    rm -rf "$dir" 2>/dev/null || true
    if [ -e "$dir" ]; then
        echo "Could not fully remove $dir; left behind:"
        # Capped: a leftover can be thousands of root-owned files deep inside one
        # directory tree, and the 'sudo rm -rf' line must never scroll off under
        # that. '|| true' on each: 'find' exits non-zero on the permission-denied
        # entries that caused the leftover in the first place, which would abort
        # the caller here under pipefail otherwise.
        total=$(find "$dir" -mindepth 1 2>/dev/null | wc -l) || true
        find "$dir" -mindepth 1 2>/dev/null | head -n 50 | sed 's/^/  /' || true
        if [ "${total:-0}" -gt 50 ]; then
            echo "  ... and $((total - 50)) more"
        fi
        echo "Finish with: sudo rm -rf $dir"
        return 2
    fi
    echo "Removed $dir."
    [ "$stayed" = 0 ] || return 1
}
