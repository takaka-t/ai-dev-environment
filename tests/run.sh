#!/usr/bin/env bash
# Tests of the scripts in the image, in throwaway containers without network,
# credentials or volumes. Stand-ins take the place of Codex and the Claude API.
#
#   docker build -t ai-dev-environment:verify . && tests/run.sh
#
# IMAGE selects another image. Suites run side by side; each prints its failures.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
IMAGE=${IMAGE:-ai-dev-environment:verify}
# Through the launcher, whose Docker client configuration holds no credentials or
# proxy settings that Docker would put into the containers.
docker() { /bin/bash "$root/scripts/claude.sh" docker "$@"; }
suite() {  # suite <name> [docker option...]: tests/<name>.sh as node, set up like the dev container
    local name=$1; shift
    docker run --rm --init --network none --cap-drop ALL --cap-add CHOWN --cap-add SETUID --cap-add SETGID \
        --security-opt "seccomp=$root/config/seccomp/dev.json" \
        --mount "type=bind,source=$root/tests,target=/tests,readonly" "$@" "$IMAGE" bash "/tests/$name.sh"
}
project=$(mktemp -d "${TMPDIR:-/tmp}/ai-dev-tests.XXXXXX")
trap 'rm -rf -- "${project:?}"' EXIT
mkdir -m 755 "$project/demo" "$project/content"; chmod 755 "$project"
suite review --mount "type=bind,source=$root/tests/codex-stub,target=/usr/local/bin/codex,readonly" \
    --mount "type=bind,source=$project/demo,target=/workspaces/demo" \
    --mount "type=bind,source=$project/demo,target=/review/demo,readonly" >"$project/review.log" 2>&1 & a=$!
suite hooks >"$project/hooks.log" 2>&1 & b=$!
suite content --mount "type=bind,source=$project/content,target=/workspaces/demo" >"$project/content.log" 2>&1 & c=$!
suite unreadable --tmpfs /workspaces/demo:uid=1000,gid=1000,mode=755 >"$project/unreadable.log" 2>&1 & d=$!
status=0
wait "$a" || status=1
wait "$b" || status=1
wait "$c" || status=1
wait "$d" || status=1
cat "$project/review.log" "$project/hooks.log" "$project/content.log" "$project/unreadable.log"
exit "$status"
