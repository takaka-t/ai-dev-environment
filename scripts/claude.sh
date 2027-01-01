#!/usr/bin/env bash
# Starts a project's AI development environment and talks to its Manager
# (Claude Code in the container). Run it on the host, for example in the VS Code
# terminal.
#
#   scripts/claude.sh <your-clone>                 start if needed, new conversation
#   scripts/claude.sh <your-clone> --continue      go on with the latest conversation
#   scripts/claude.sh <your-clone> --resume        pick an earlier conversation
#   scripts/claude.sh <your-clone> --ports 3000,5173
#                                                  also publish these ports on 127.0.0.1
#                                                  (kept until changed; --ports none)
#   scripts/claude.sh <your-clone> --rebuild       rebuild the images first (after updates)
#   scripts/claude.sh <your-clone> --moved         your clone was moved
#   scripts/claude.sh <your-clone> --keep-awake    macOS: no idle sleep while the Manager runs
#   scripts/claude.sh status [--log [n]]           what the running project is doing
#   scripts/claude.sh receive <your-clone>         scan the agents' work and take it as ai/<branch>
#        [--inspected <commit>]                    ... after inspecting what could not be scanned
#   scripts/claude.sh sync <your-clone>            give the agents your latest commits
#   scripts/claude.sh backup <your-clone>          save the work records to ~/ai-dev-records
#   scripts/claude.sh stop                         stop the running project (all kept)
#   scripts/claude.sh docker <arguments>           run a docker command the same way
#
# <your-clone> is the repository you cloned from GitHub. The agents never see it: they
# work in a clone of their own, which scripts/handoff.sh prepares and connects.
#
# Written for bash 3.2 (macOS) and newer. On Windows, run it inside WSL2.
set -euo pipefail
unset CDPATH

LABEL=ai-dev-environment.project
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/ai-dev-environment"
# Ports published to 127.0.0.1 are unreachable from other hosts on Linux only from
# Docker Engine 28.0.0, and stay so after a firewalld reload from 28.3.3.
MIN_ENGINE_FOR_PORTS=28.3.3

die() { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }
. "$ROOT/scripts/handoff.sh"

usage() {
    sed -n '6,21p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

# Fails (and so stops the script) when Docker cannot be queried: an empty answer
# must mean that nothing runs.
running_projects() {
    local out
    out=$(docker ps --filter "label=$LABEL" --format "{{.Label \"$LABEL\"}}") \
        || die "cannot list the running containers"
    printf '%s\n' "$out" | sort -u | grep -v '^$' || true
}

# Only one project may run at a time (shared credential volumes).
check_single() {
    local all others
    all=$(running_projects)
    others=$(printf '%s\n' "$all" | grep -v -x -F "$1" | grep -v '^$' || true)
    [ -z "$others" ] || die "another project is running: $(echo $others)
Stop it first (its state is kept): $0 stop"
}

# On Linux, bind mounts keep the host's numeric owner. The container user and the
# Docker sidecar's UID mapping are built for uid 1000.
check_uid() {
    if [ "$(uname -s)" = Linux ] && [ "$(id -u)" -ne 1000 ]; then
        die "this environment requires host uid 1000 on Linux and WSL2 (yours is $(id -u))"
    fi
}

version_at_least() {  # version_at_least 28.3.3 28.3.3 -> true
    local IFS=.
    local -a have want
    have=($(printf '%s' "$1" | sed 's/[^0-9.].*//')) want=($2)
    local i
    for i in 0 1 2; do
        [ "${have[$i]:-0}" -gt "${want[$i]:-0}" ] && return 0
        [ "${have[$i]:-0}" -lt "${want[$i]:-0}" ] && return 1
    done
    return 0
}

# Every docker command of this script runs with a temporary client configuration
# that holds no credentials, credential helpers or proxy settings, aimed at the
# engine the current context uses. The host's Docker configuration is not changed.
DOCKER_CLEAN_DIR=
LOCK=
lock_held=0
release_lock() {
    if [ "$lock_held" -eq 1 ] && [ "$(readlink "$LOCK" 2>/dev/null)" = "$$" ]; then
        rm -f "$LOCK"
    fi
    lock_held=0
}
watcher=
awake=
cleanup() {
    [ -z "$watcher" ] || kill "$watcher" 2>/dev/null || true
    [ -z "$awake" ] || kill "$awake" 2>/dev/null || true
    handoff_cleanup
    release_lock
    [ -z "$DOCKER_CLEAN_DIR" ] || rm -rf "$DOCKER_CLEAN_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

clean_docker_env() {
    local host plugins path dir dirs= list=
    docker info >/dev/null 2>&1 || die "cannot talk to Docker; is it running?"
    host=${DOCKER_HOST:-}
    if [ -z "$host" ]; then
        host=$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null) \
            || die "cannot read the current Docker context"
    fi
    case "$host" in
        unix://*) ;;
        *) die "Docker must be reached through a local socket (unix://...); the current endpoint is not one" ;;
    esac
    # The plugins (compose, buildx) stay where the normal configuration finds them.
    plugins=$(docker info --format '{{range .ClientInfo.Plugins}}{{.Path}}{{"\n"}}{{end}}' 2>/dev/null) \
        || die "cannot list the Docker CLI plugins"
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        dir=$(dirname "$path")
        case "$dir" in *[\"\\[:cntrl:]]*) die "unusual Docker plugin directory: $dir" ;; esac
        case "|$dirs|" in
            *"|$dir|"*) ;;
            *) dirs="${dirs:+$dirs|}$dir"; list="${list:+$list, }\"$dir\"" ;;
        esac
    done <<<"$plugins"
    DOCKER_CLEAN_DIR=$(mktemp -d "${TMPDIR:-/tmp}/ai-dev-docker.XXXXXX") \
        || die "cannot create a temporary directory"
    # The empty entry for an unused registry stops the CLI from picking a credential
    # helper it finds on PATH (it does so when a configuration holds no auths).
    printf '{\n  "auths": {"registry.invalid": {}},\n  "cliPluginsExtraDirs": [%s]\n}\n' "$list" \
        >"$DOCKER_CLEAN_DIR/config.json"
    export DOCKER_CONFIG="$DOCKER_CLEAN_DIR" DOCKER_HOST="$host"
    unset DOCKER_CONTEXT DOCKER_AUTH_CONFIG DOCKER_CERT_PATH DOCKER_TLS_VERIFY \
        HTTP_PROXY HTTPS_PROXY FTP_PROXY ALL_PROXY NO_PROXY \
        http_proxy https_proxy ftp_proxy all_proxy no_proxy
    docker compose version >/dev/null 2>&1 || die "the Docker Compose plugin was not found"
}

check_uid
clean_docker_env

if [ "${1:-}" = docker ]; then
    shift
    docker "$@"
    exit
fi

# Only reads, and works while anything else runs, so it takes no lock.
if [ "${1:-}" = status ]; then
    shift
    case $# in
        0) ;;
        1) [ "$1" = --log ] || usage ;;
        2) [ "$1" = --log ] && [[ "$2" =~ ^[1-9][0-9]{0,2}$ ]] || usage ;;
        *) usage ;;
    esac
    projects=$(running_projects)
    [ -n "$projects" ] || { echo "No project is running, so no agent is at work. All state is kept."; exit 0; }
    for name in $projects; do
        echo "Project: $name"
        docker exec "ai-dev-$name-dev-1" sh -c 'command -v ai-dev-status >/dev/null || exit 3; exec ai-dev-status "$@"' sh "$@" 2>&1 \
            | printable || die "cannot read the state of '$name'. If its image is older than this script, start it once with --rebuild."
    done
    exit 0
fi

# One launcher at a time: checking that no other project runs and starting this one
# must not interleave with another launch. The lock is a symbolic link created in
# one step whose target is the owner's process id; it is released before Claude Code
# starts, or when the script ends.
mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"
LOCK="$CONFIG_DIR/launch.lock"
if [ -d "$LOCK" ] && [ ! -L "$LOCK" ]; then
    die "$LOCK is a directory; remove it"
fi
if ! ln -s "$$" "$LOCK" 2>/dev/null; then
    holder=$(readlink "$LOCK" 2>/dev/null || true)
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
        die "another scripts/claude.sh is starting or stopping a project (pid $holder); try again when it is done"
    fi
    die "a lock left by a scripts/claude.sh that no longer runs remains: $LOCK
If no scripts/claude.sh is running, remove it (rm $LOCK) and try again."
fi
lock_held=1

if [ "${1:-}" = stop ]; then
    [ $# -eq 1 ] || usage
    projects=$(running_projects)
    [ -n "$projects" ] || { echo "No project is running."; exit 0; }
    # Containers are found by label, so no Compose file is read here.
    for name in $projects; do
        ids=$(docker ps -q --filter "label=$LABEL=$name") || die "cannot list the containers of '$name'"
        [ -z "$ids" ] || docker stop $ids >/dev/null
        left=$(docker ps -q --filter "label=$LABEL=$name") || die "cannot list the containers of '$name'"
        [ -z "$left" ] || die "could not stop '$name'"
        echo "Stopped '$name'. Its containers, volumes and files are kept."
    done
    exit 0
fi

# These need no running environment, and are safe
# while a Manager works.
case "${1:-}" in
    receive)
        shift
        inspected=
        case $# in
            1) ;;
            3) [ "$2" = --inspected ] || usage
               inspected=$3
               is_commit_id "$inspected" || die "--inspected takes the full commit id" ;;
            *) usage ;;
        esac
        resolve_project "$1" 0
        require_clone
        receive_work "$inspected"
        exit 0 ;;
    sync)
        [ $# -eq 2 ] || usage
        resolve_project "$2" 0
        require_clone
        sync_clone
        exit 0 ;;
    backup)
        [ $# -eq 2 ] || usage
        resolve_project "$2" 0
        backup_records
        exit 0 ;;
esac

moved=0 resume= rebuild=0 keep_awake=0 ports_arg= ports_given=0 project_arg=
while [ $# -gt 0 ]; do
    case "$1" in
        --moved) moved=1 ;;
        --resume|--continue) [ -z "$resume" ] || usage; resume=$1 ;;
        --keep-awake) keep_awake=1 ;;
        --rebuild) rebuild=1 ;;
        --ports) [ $# -ge 2 ] || usage; ports_arg=$2; ports_given=1; shift ;;
        -*) usage ;;
        *) [ -z "$project_arg" ] || usage; project_arg=$1 ;;
    esac
    shift
done
[ -n "$project_arg" ] || usage
if [ "$keep_awake" -eq 1 ] && ! command -v caffeinate >/dev/null; then
    die "--keep-awake needs caffeinate, which only macOS has"
fi

# From here on, "project" is the agents' clone, the only one that is mounted.
resolve_project "$project_arg" "$moved"
project=$clone
config_dir=$(cd "$CONFIG_DIR" && pwd -P)

# Never mount the home directory, /, or anything that contains this repository.
[ "$project" != / ] || die "refusing to mount /"
[ "$project" != "$(cd "$HOME" && pwd -P)" ] || die "refusing to mount the home directory"
# Nor anything inside this repository (its generated Compose files) or overlapping
# the configuration directory: the agents can write to the project.
case "$ROOT/" in
    "$project"/*) die "refusing to mount this environment's repository or a parent of it" ;;
esac
case "$project/" in
    "$ROOT"/*) die "refusing to mount a directory inside this environment's repository" ;;
esac
case "$config_dir/" in
    "$project"/*) die "refusing to mount a directory that contains $config_dir" ;;
esac
case "$project/" in
    "$config_dir"/*) die "refusing to mount a directory inside $config_dir" ;;
esac

case "$project$CONFIG_DIR" in
    *[\"\$\\\&\|]*) die "paths must not contain \" \$ \\ & or |" ;;
esac

# State volumes are keyed by name, so a second directory with the same name must
# not silently inherit the first one's conversations.
path_file="$CONFIG_DIR/$name.path"
if [ -f "$path_file" ] && [ "$(cat "$path_file")" != "$project" ]; then
    die "the name '$name' already belongs to $(cat "$path_file")
Rename your directory to use it as another project."
fi

check_single "$name"

# One Manager per project, so that two sessions never update the records or run
# reviews side by side. claude.sh starts the Manager under flock, which holds the
# lock until it ends; closing a terminal does not end it (Docker keeps exec'd
# processes). Checked before anything can recreate the container, and again after.
SESSION_LOCK=/tmp/ai-dev-manager.lock
dev_container="ai-dev-$name-dev-1"
# Prints "<lock> <process>" (lock free|held, process none|running), or fails when
# it cannot tell: only these four explicit answers from the container count.
session_state() {
    local ids out
    ids=$(docker ps -q --filter "name=^${dev_container}\$") || return 2
    if [ -z "$ids" ]; then echo "free none"; return 0; fi
    out=$(docker exec "$dev_container" sh -c '
        flock -n -E 75 "$1" true; s=$?
        case $s in 0) l=free ;; 75) l=held ;; *) echo "error lock $s"; exit 0 ;; esac
        pgrep -x claude >/dev/null; s=$?
        case $s in 0) p=running ;; 1) p=none ;; *) echo "error pgrep $s"; exit 0 ;; esac
        echo "$l $p"' sh "$SESSION_LOCK") || return 2
    case "$out" in
        "free none"|"free running"|"held none"|"held running") echo "$out" ;;
        *) return 2 ;;
    esac
}
session_running() {  # 0: a session runs (or is starting), 1: none
    local state
    state=$(session_state) || die "cannot check for a running Claude Code session"
    [ "$state" != "free none" ]
}
session_refused() {
    die "a Claude Code session is already running in this environment (perhaps from a
terminal closed without /exit). Use that terminal, or end it with: $0 stop"
}
! session_running || session_refused

if [ -d "$clone/.git" ] && [ ! -L "$clone/.git" ]; then sync_clone; else prepare_clone; fi

output="$ROOT/.ai-dev/$name"
mkdir -p "$output"

# Ports to publish on the host's loopback address only, remembered per project.
# Given and remembered values are checked the same way.
port_ok() {
    { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$1" -le 65535 ]; } || die "not a port number: '$1'"
    case "$1" in
        2375|2376) die "port $1 is the Docker API port and is never published" ;;
    esac
}
ports_file="$output/ports"
ports=
if [ "$ports_given" -eq 1 ]; then
    if [ "$ports_arg" != none ]; then
        [[ "$ports_arg" =~ ^[0-9]+(,[0-9]+)*$ ]] \
            || die "--ports takes a comma-separated list such as 3000,5173, or none"
        IFS=, read -r -a list <<<"$ports_arg"
        for port in "${list[@]}"; do
            port_ok "$port"
            case " $ports " in *" $port "*) ;; *) ports="$ports $port" ;; esac
        done
        ports=${ports# }
    fi
elif [ -e "$ports_file" ]; then
    ports=$(cat "$ports_file") || die "cannot read $ports_file"
    set -f
    for port in $ports; do port_ok "$port"; done
    set +f
fi

ports_compose="$output/ports.yaml"
if [ -n "$ports" ]; then
    os=$(docker info --format '{{.OperatingSystem}}')
    engine=$(docker version --format '{{.Server.Version}}')
    case "$os" in
        *"Docker Desktop"*) ;;
        *) version_at_least "$engine" "$MIN_ENGINE_FOR_PORTS" \
               || die "publishing ports needs Docker Engine $MIN_ENGINE_FOR_PORTS or newer here (found $engine):
older versions let other hosts on the network reach ports published on 127.0.0.1.
Upgrade Docker Engine, or run again with --ports none." ;;
    esac
    {
        echo "# Generated by scripts/claude.sh. Do not edit or commit."
        echo "services:"
        echo "  docker:"
        echo "    ports:"
        for port in $ports; do echo "      - \"127.0.0.1:$port:$port\""; done
        # Tells the Manager which ports the human can open.
        echo "  dev:"
        echo "    environment:"
        echo "      AI_DEV_PUBLISHED_PORTS: \"$ports\""
    } >"$ports_compose"
else
    rm -f "$ports_compose"
fi
if [ "$ports_given" -eq 1 ]; then
    printf '%s\n' "$ports" >"$ports_file.new" && mv "$ports_file.new" "$ports_file"
fi

# Creating an existing volume is a no-op, so existing state is kept.
for volume in ai-dev-home ai-dev-reviewer-home "ai-dev-$name-docker" "ai-dev-$name-claude" \
    "ai-dev-$name-records" "ai-dev-$name-codex-sessions" "ai-dev-$name-codex-state"; do
    docker volume create "$volume" >/dev/null
done

content=$(cat "$ROOT/scripts/templates/compose.project.yaml")
content=${content//__NAME__/$name}
content=${content//__PROJECT_DIR__/$project}
printf '%s\n' "$content" >"$output/compose.yaml"
printf '%s\n' "$project" >"$path_file"

compose=(docker compose -p "ai-dev-$name" -f "$ROOT/compose.yaml" -f "$output/compose.yaml")
[ -z "$ports" ] || compose+=(-f "$ports_compose")

# Images are built only when missing (or with --rebuild): rebuilding gives them
# new ids, which would recreate the containers and end every running session.
up_args=(up -d --wait)
[ "$rebuild" -eq 0 ] || up_args+=(--build)
"${compose[@]}" "${up_args[@]}"

[ -z "$ports" ] || echo "Published on this computer only: $(for p in $ports; do printf 'http://127.0.0.1:%s ' "$p"; done)"
! session_running || session_refused
[ -z "$resume" ] || echo "The Manager goes on with the work when you tell it to."
echo "Leave the Manager with /exit. The environment keeps running; stop it with: $0 stop"

# The launch lock is released only once this Manager holds the session lock, so no
# other launch can recreate the container while it starts. A watcher releases it
# when it sees the session lock held (stop is available from then on). If it never
# sees that, however long the start takes or if the check keeps failing, the lock
# stays until this script ends.
( while :; do
      case "$(session_state 2>/dev/null)" in held*) release_lock; exit 0 ;; esac
      sleep 0.5
  done ) &
watcher=$!

tty_flag=()
[ -t 0 ] && [ -t 1 ] || tty_flag=(-T)
claude_args=()
[ -z "$resume" ] || claude_args=("$resume")
# Only against idle sleep, only as long as this script runs. Closing the lid still
# puts the computer to sleep.
if [ "$keep_awake" -eq 1 ]; then caffeinate -i -w "$$" & awake=$!; fi
# Not exec: the temporary Docker configuration is removed when the session ends.
# flock holds the session lock for the Manager's whole life; if another session
# took it in the meantime, flock exits with 75 and nothing starts. It waits a few
# seconds first, because session_state takes the lock for an instant to look at it.
# The ${a[@]+...} form keeps bash 3.2 from failing on an empty array under set -u.
status=0
"${compose[@]}" exec ${tty_flag[@]+"${tty_flag[@]}"} dev \
    flock -w 5 -E 75 "$SESSION_LOCK" claude ${claude_args[@]+"${claude_args[@]}"} || status=$?
[ "$status" -ne 75 ] || session_refused
exit "$status"
