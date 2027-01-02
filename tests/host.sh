#!/usr/bin/env bash
# Tests of the host commands status, backup, --continue, --keep-awake and --ports.
# Run it on the host: tests/host.sh. It uses a home directory of its own and Docker
# resources with a name of its own, which it removes. Nothing real is started: a
# stand-in answers the commands that would start a project or create its volumes.
set -uo pipefail
# The parts share nothing, so they run side by side.
if [ $# -eq 0 ]; then
    pids= status=0
    for part in backup status start; do "$0" "$part" & pids="$pids $!"; done
    for pid in $pids; do wait "$pid" || status=1; done
    exit "$status"
fi
part=$1
root=$(cd "$(dirname "$0")/.." && pwd -P)
IMAGE=${IMAGE:-ai-dev-environment:verify}
name=aidevtest-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n'); [ ${#name} -eq 22 ] || exit 1
docker=$(command -v docker) || exit 1
DOCKER_HOST=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')} || exit 1
case "$DOCKER_HOST" in unix://*) ;; *) echo "only a local Docker (unix://...) is used, not $DOCKER_HOST" >&2; exit 1 ;; esac
plugins=$(docker info --format '{{range .ClientInfo.Plugins}}{{.Path}}{{"\n"}}{{end}}' | sed -n 's#/[^/]*$##p' | sort -u | sed 's/.*/"&"/' | paste -sd, -)
T=$(mktemp -d "${TMPDIR:-/tmp}/ai-dev-host-test.XXXXXX") && T=$(cd "$T" && pwd -P) || exit 1
volume=ai-dev-$name-records container=ai-dev-$name-dev-1
# Removes only what this run made: nothing is used that was there before.
made_container= made_volume= made_files=
token=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n'); [ ${#token} -eq 32 ] || exit 1     # of this run only
cleanup() {
    [ -z "$made_container" ] || "$docker" rm -f "$made_container" >/dev/null 2>&1
    [ -z "$made_volume" ] || ! own_volume || "$docker" volume rm "$volume" >/dev/null 2>&1
    [ -z "$made_files" ] || rm -rf -- "$root/.ai-dev/${name:?}"
    rm -rf -- "${T:?}"
}
# Creating a volume succeeds if there is one already; its label tells whose it is.
own_volume() { [ "$("$docker" volume inspect --format '{{index .Labels "ai-dev-host-test"}}' "$volume" 2>/dev/null)" = "$token" ]; }
make_volume() { "$docker" volume create --label ai-dev-host-test="$token" "$volume" >/dev/null && own_volume && made_volume=1 || { echo "the test's volume is not its own" >&2; exit 1; }; }
# The launcher must get the stand-ins in $T/bin, never the real commands behind them.
isolated() {  # isolated <command...>
    local c
    for c; do [ "$(PATH=$T/bin:$PATH /bin/bash -c 'command -v "$1" && "$1" ai-dev-host-test' sh "$c" 2>/dev/null)" = "$T/bin/$c"$'\n'"$name" ] || return 1; done
}
isolate() {
    chmod -x "$T/bin/$1"; ok 'a stand-in that cannot run is noticed' no isolated "$1"
    chmod +x "$T/bin/"* && isolated "$@" || { echo "cannot put the stand-ins in place: $*" >&2; exit 1; }
    PATH=$T/bin:$PATH
}
make_container() {  # make_container <docker run arguments...>
    made_container=$("$docker" run -d --rm --name "$container" --network none "$@") || exit 1
}
end_container() { "$docker" rm -f "$made_container" >/dev/null; made_container=; }
trap cleanup EXIT
# No credentials, credential helpers or proxy settings of yours.
export HOME=$T/home XDG_CONFIG_HOME=$T/home/.config DOCKER_CONFIG=$T/home/.docker DOCKER_HOST GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=$HOME/.gitconfig
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CONFIG GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
unset DOCKER_CONTEXT DOCKER_AUTH_CONFIG DOCKER_CERT_PATH DOCKER_TLS_VERIFY HTTP_PROXY HTTPS_PROXY FTP_PROXY ALL_PROXY http_proxy https_proxy ftp_proxy all_proxy
mkdir -p "$DOCKER_CONFIG" "$T/bin"
printf '{"auths": {"registry.invalid": {}}, "cliPluginsExtraDirs": [%s]}\n' "$plugins" >"$DOCKER_CONFIG/config.json"
git config --global user.name t; git config --global user.email t@example.invalid; git config --global init.defaultBranch main
there=$("$docker" ps -aq --filter "name=^$container\$" && "$docker" volume ls -q --filter "name=^$volume\$") || exit 1
[ -z "$there" ] && [ ! -e "$root/.ai-dev/$name" ] || { echo "the test's names are in use" >&2; exit 1; }

checks=0 failed=0
bad() { failed=$((failed + 1)); echo "FAIL $1"; sed 's/^/     /' "$T/out" | tail -n 8; }
run() { rc=0; /bin/bash "$root/scripts/claude.sh" "$@" >"$T/out" 2>&1 </dev/null || rc=$?; }
want() { checks=$((checks + 1)); { [ "$rc" -eq "$2" ] && grep -qE -- "$3" "$T/out"; } || bad "$1 (exit $rc, expected $2 and /$3/)"; }
ok() { local text=$1; shift; checks=$((checks + 1)); "$@" >/dev/null 2>&1 || bad "$text"; }
no() { ! "$@"; }

H=$T/work/$name; saved=$HOME/ai-dev-records/$name
git init -q --bare "$T/origin.git"; git clone -q "$T/origin.git" "$H" 2>/dev/null
(cd "$H" && echo hello >README.md && git add . && git commit -qm a && git push -q origin main && git remote set-head origin main)
in_volume() { "$docker" run --rm --network none -v "$volume:/v" --user 0 --entrypoint sh "$IMAGE" -c "$1"; }
nothing_saved() { [ -z "$(find "$saved" -mindepth 1 2>/dev/null)" ]; }

backup() {
run backup "$H"; want 'backup without a volume fails' 1 'has no work records'
ok 'and creates no volume' no "$docker" volume inspect "$volume"
ok 'and saves nothing' nothing_saved
make_volume
run backup "$H"; want 'backup of an empty volume fails' 1 'are empty; nothing was saved'
in_volume 'mkdir -p /v/reviews; : >/v/progress.md; echo x >/v/reviews/a.json; chown -R 1000:1000 /v'
run backup "$H"; want 'backup without any main record fails' 1 'are empty; nothing was saved'
ok 'and saves nothing' nothing_saved
in_volume 'mkdir /v/requirements.md; ln -s /etc/passwd /v/decisions.md'
run backup "$H"; want 'a directory or link in place of a record is none' 1 'are empty; nothing was saved'
in_volume 'rmdir /v/requirements.md; rm /v/decisions.md; mkfifo /v/pipe; echo real >/v/progress.md'
in_volume 'mkdir /v/many; cd /v/many; seq -f "%0200.0f" 3000 | xargs touch'      # a long list after it
run backup "$H"; want 'something that is not a file fails' 1 'the backup failed'
in_volume 'find /v/many -delete; mkfifo "/v/$(printf "\\033[31mred")"'; "$docker" volume inspect "$volume" >/dev/null
run backup "$H"; ok 'no control characters from the records' no grep -q "$(printf '\033')" "$T/out"
in_volume 'find /v -maxdepth 1 -name "*red" -delete'
in_volume 'find /v/pipe -delete; cd /v; umask 077; echo "a name" >"/v/reviews/with space.md"; ln -s progress.md link; chown -R 1000:1000 /v'
make_container -v "$volume:/v" --user node --entrypoint sh "$IMAGE" -c 'while :; do date +%N >>/v/progress.md; done'
run backup "$H"; want 'records that keep changing fail' 1 'keep changing; nothing was saved'
end_container
ok 'no failure left a file' nothing_saved
in_volume 'echo real >/v/progress.md'
before=$(in_volume 'cd /v; find . -type f -exec sha256sum {} + | sort; ls -lAR --time-style=full-iso')
run backup "$H"; want 'backup' 0 'Saved and checked: .*records-[0-9TZ]+\.tgz'
ok 'and nothing that looks like an error' no grep -qiE 'fail|denied|error' "$T/out"
want 'counts the files' 0 '^3 files, sha256'
ok 'the records are unchanged' [ "$before" = "$(in_volume 'cd /v; find . -type f -exec sha256sum {} + | sort; ls -lAR --time-style=full-iso')" ]
file=$(find "$saved" -type f)
ok 'only this file, private' [ "$(ls -lA "$saved" | grep -c '^-rw-------')" = "$(find "$saved" -mindepth 1 | wc -l | tr -d ' ')" ]
ok 'its content is the records' [ "$(tar -xOzf "$file" './reviews/with space.md')" = 'a name' ]
sleep 1; run backup "$H"; ok 'a second backup keeps the first' [ "$(find "$saved" -type f | wc -l | tr -d ' ')" = 2 ]
run backup; want 'backup without a path: usage' 2 'backup <your-clone>'
}

status() {
make_volume
run status --logs; want 'status: unknown option' 2 'status \[--log'
run status --log 0; want 'status: bad number' 2 'status \[--log'
# The launcher lists the running projects. It must see only this test's, not a real one
# that may be running with its records and conversations.
cat >"$T/bin/docker" <<W
#!/bin/bash
if [ "\$1" = ai-dev-host-test ]; then echo "$name"; exit 0; fi
if [ "\$1" = ps ]; then "$docker" "\$@" | grep -x "$name"; exit 0; fi
exec "$docker" "\$@"
W
isolate docker
run status; want 'status with nothing running' 0 'No project is running'
make_container --label "ai-dev-environment.project=$name" -v "$volume:/home/node/.ai-dev-state:ro" --user node "$IMAGE" sleep 300
run status; want 'status of a running project' 0 "Project: $name"
want 'nothing claimed that is not known' 0 '^Codex: unknown'
want 'no Manager' 0 'session: not running'
mkdir -p "$XDG_CONFIG_HOME/ai-dev-environment"; ln -s "$$" "$XDG_CONFIG_HOME/ai-dev-environment/launch.lock"
run status; want 'status works while another command holds the lock' 0 "Project: $name"
in_volume 'printf "\\033[31m\\302\\233red\\n" >/v/progress.md'
run status; want 'progress.md is shown' 0 'red$'; ok 'no control characters from the container' no env LC_ALL=C grep -q "$(printf '\033\\|\302\233')" "$T/out"
rm "$XDG_CONFIG_HOME/ai-dev-environment/launch.lock"
run status --log; want 'status --log without a conversation' 0 'no conversation yet'
end_container
}

# With a stand-in for what would start or create something.
start() {
cat >"$T/bin/docker" <<W
#!/bin/bash
case "\$1" in
    ai-dev-host-test) echo "$name"; exit 0 ;;
    ps) exit 0 ;;
    volume) echo "\$*" >>"$T/calls"; exit 0 ;;
    compose) case " \$* " in *" version "*) ;; *) echo "\$*" >>"$T/calls"; case " \$* " in *" exec "*) sleep 1 ;; esac; exit 0 ;; esac ;;
esac
exec "$docker" "\$@"
W
cat >"$T/bin/caffeinate" <<W
#!/bin/bash
if [ "\$1" = ai-dev-host-test ]; then echo "$name"; exit 0; fi
echo "caffeinate \$*" >>"$T/calls"; echo \$\$ >"$T/awake"; exec sleep 60
W
isolate docker caffeinate
# Made here, so that it is this run's; the launcher then uses it.
mkdir -p "$root/.ai-dev" && mkdir "$root/.ai-dev/$name" && made_files=1 || exit 1
# A client configuration with a proxy password, which Docker would hand to containers.
printf '{"proxies": {"default": {"httpProxy": "http://u:DUMMY@proxy.invalid"}}, "cliPluginsExtraDirs": [%s]}\n' "$plugins" >"$DOCKER_CONFIG/config.json"
ok 'the proxy setting would arrive (control)' grep -q DUMMY <("$docker" run --rm --network none --entrypoint env "$IMAGE")
ok 'the launcher keeps it out' no grep -q DUMMY <(/bin/bash "$root/scripts/claude.sh" docker run --rm --network none --entrypoint env "$IMAGE")
run "$H" --continue --ports 3000,5173; want 'start with --continue' 0 'Published on this computer only'
ok '--continue is passed on' grep -q -- 'flock -w 5 -E 75 [^ ]* claude --continue$' "$T/calls"
ok 'the Manager learns the ports' grep -q 'AI_DEV_PUBLISHED_PORTS: "3000 5173"' "$root/.ai-dev/$name/ports.yaml"
ok 'the Compose files are valid' "$docker" compose -f "$root/compose.yaml" -f "$root/.ai-dev/$name/compose.yaml" -f "$root/.ai-dev/$name/ports.yaml" config -q
ok 'no caffeinate unless asked' no grep -q caffeinate "$T/calls"
run "$H" --continue --resume; want '--continue with --resume: usage' 2 'latest conversation'
: >"$T/calls"; run "$H" --keep-awake --ports none; want 'start with --keep-awake' 0 'Leave the Manager'
ok 'caffeinate against idle sleep only' grep -qE '^caffeinate -i -w [0-9]+$' "$T/calls"
ok 'it ends with the Manager' no kill -0 "$(cat "$T/awake")"
ok 'no ports left' [ ! -e "$root/.ai-dev/$name/ports.yaml" ]
ok 'no lock left' [ ! -L "$XDG_CONFIG_HOME/ai-dev-environment/launch.lock" ]
}

case "$part" in backup|status|start) "$part" ;; *) echo "no such part: $part" >&2; exit 2 ;; esac
echo "host, $part: $checks checks, $failed failed"
[ "$failed" -eq 0 ]
