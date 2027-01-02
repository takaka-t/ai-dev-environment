# Connects the human's repository with the agents' clone, and saves the work records
# (at the end). Sourced by
# scripts/claude.sh, which holds the launch lock whenever one of these runs.
#
# On the host, Git runs in the human's repository only. The agents control their
# clone, its settings and its hooks, so everything done there, its creation
# included, happens in a throwaway container that has no network and no
# credentials and sees nothing but that clone. The human's repository is never
# mounted. Nothing here contacts GitHub.

IMAGE=ai-dev-environment:local
AGENTS_ROOT="$(cd "$HOME" && pwd -P)/ai-dev-projects"
[ ! -d "$AGENTS_ROOT" ] || AGENTS_ROOT=$(cd "$AGENTS_ROOT" && pwd -P)
STAGING=     # a clone being prepared
WORK=        # files of a receive or backup in progress
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_NAMESPACE

handoff_cleanup() {
    [ -z "$STAGING" ] || rm -rf "$STAGING"
    [ -z "$WORK" ] || rm -rf "$WORK"
}

# The real history counts, not one changed by replacement objects or grafts.
hgit() { GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/nonexistent git --no-pager -C "$human" "$@"; }

# Text from the agents (names, messages, paths) must not control the terminal.
printable() { /bin/bash "$ROOT/config/claude/printable"; }

quoted() { printf '%q' "$1"; }     # for commands the human copies

is_commit_id() {
    [ ${#1} -eq 40 ] || return 1
    case "$1" in *[!0-9a-f]*) return 1 ;; esac
}

is_inside() {  # is_inside <directory> <parent>, by identity: any spelling, any link
    local dir=$1
    while :; do
        [ ! "$dir" -ef "$2" ] || return 0
        [ "$dir" != / ] || return 1
        dir=$(dirname "$dir")
    done
}

# Builds the image only when Docker says that there is none: a failed query must not
# replace the image the existing containers use.
ensure_image() {
    local id
    id=$(docker images -q "$IMAGE") || die "cannot list the Docker images"
    [ -z "$id" ] || return 0
    docker compose -f "$ROOT/compose.yaml" build dev >&2 || die "cannot build $IMAGE"
}

# in_clone <directory> <script> [argument...]: runs a bash script in the directory.
in_clone() {
    local dir=$1 script=$2
    shift 2
    docker run --rm -i --network none --user 1000:1000 --cap-drop ALL \
        --security-opt no-new-privileges \
        --env GIT_CONFIG_COUNT=4 \
        --env GIT_CONFIG_KEY_0=core.hooksPath --env GIT_CONFIG_VALUE_0=/dev/null \
        --env GIT_CONFIG_KEY_1=core.fsmonitor --env GIT_CONFIG_VALUE_1=false \
        --env GIT_CONFIG_KEY_2=gc.auto --env GIT_CONFIG_VALUE_2=0 \
        --env GIT_CONFIG_KEY_3=maintenance.auto --env GIT_CONFIG_VALUE_3=false \
        --mount "type=bind,source=$dir,target=/clone" --workdir /clone \
        --entrypoint bash "$IMAGE" -c "$script" bash "$@"
}

# GitHub's name for the repository, from the URL of origin: host/owner/name, without
# protocol, user name, password or .git.
origin_name() {
    local url host
    url=$(hgit config --get remote.origin.url) || return 1
    case "$url" in
        *://*) url=${url#*://} ;;
        /*|./*|../*) ;;
        *:*) url="${url%%:*}/${url#*:}" ;;
    esac
    host=${url%%/*}
    url="${host##*@}${url#"$host"}"
    url=${url%/}
    printf '%s' "${url%.git}" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

write_source() {
    printf '%s\n' "$human" "$first_commit" "$origin" >"$source_file.new" && mv "$source_file.new" "$source_file" \
        || die "cannot write $source_file"
}

# Sets human, name, clone, source_file, default_branch, first_commit and origin. No Git
# runs before the path is known not to be the agents'.
resolve_project() {  # resolve_project <path> <moved>
    local base roots recorded_path recorded_origin file recorded status=0
    [ -d "$1" ] || die "not a directory: $1"
    human=$(cd "$1" && pwd -P)
    case "$human$AGENTS_ROOT$ROOT$CONFIG_DIR" in
        *[[:cntrl:]]*) die "paths must not contain control characters" ;;
    esac
    case "$AGENTS_ROOT$CONFIG_DIR" in *,*) die "the home and configuration paths must not contain a comma" ;; esac
    ! is_inside "$HOME" "$human" || die "refusing to use the home directory or a parent of it"
    ! is_inside "$human" "$AGENTS_ROOT" \
        || die "$human belongs to the agents. Give the path of your own clone."
    ! is_inside "$AGENTS_ROOT" "$human" || die "$human contains the agents' clones ($AGENTS_ROOT)"
    ! is_inside "$human" "$CONFIG_DIR" || die "$human is inside this environment's data ($CONFIG_DIR)"
    ! is_inside "$CONFIG_DIR" "$human" || die "$human contains this environment's data ($CONFIG_DIR)"
    for file in "$CONFIG_DIR"/*.path; do
        [ -f "$file" ] || continue
        recorded=$(cat "$file") || die "cannot read $file"
        ! is_inside "$human" "$recorded" \
            || die "$human belongs to the agents. Give the path of your own clone."
    done
    if [ ! -d "$human/.git" ] || [ -L "$human/.git" ]; then
        die "not the root of a Git clone (no .git directory): $human
Specify the repository root. Worktrees and submodules (a .git file) are not supported."
    fi

    base=$(basename "$human")
    name=$(printf '%s' "$base" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9_-' '-')
    [[ "$name" =~ ^[a-z0-9][a-z0-9_-]*$ ]] \
        || die "directory name must start with a letter or digit: $base"
    clone="$AGENTS_ROOT/$name"
    [ ! -L "$clone" ] || die "$clone is a symbolic link"
    source_file="$CONFIG_DIR/$name.source"

    [ "$(hgit rev-parse --is-shallow-repository)" = false ] \
        || die "cannot use $human: Git cannot read it, or it is a shallow clone"
    hgit config --get-regexp '^(extensions\.partialclone|remote\..*\.promisor)$' >/dev/null || status=$?
    [ "$status" -ne 0 ] || die "partial clones are not supported: $human"
    [ "$status" -eq 1 ] || die "cannot read the Git settings of $human"
    default_branch=$(hgit symbolic-ref -q refs/remotes/origin/HEAD) \
        || die "$human does not know GitHub's default branch. Set it, for example:
git -C $(quoted "$human") remote set-head origin main"
    case "$default_branch" in
        refs/remotes/origin/?*) default_branch=${default_branch#refs/remotes/origin/} ;;
        *) die "unexpected origin/HEAD in $human: $default_branch" ;;
    esac
    roots=$(hgit rev-list --max-parents=0 "refs/remotes/origin/$default_branch") \
        || die "cannot read origin/$default_branch in $human"

    origin=$(origin_name) && [ -n "$origin" ] || die "$human has no remote named origin"
    case "$origin" in *[[:cntrl:]]*) die "unusual URL of origin in $human" ;; esac

    # The record ties the name to one repository: its path, its first commit, and its
    # name on GitHub, which tells forks apart.
    if [ -e "$source_file" ]; then
        { IFS= read -r recorded_path && IFS= read -r first_commit && IFS= read -r recorded_origin; } <"$source_file" \
            || die "cannot read $source_file"
        is_commit_id "$first_commit" || die "unexpected content in $source_file"
        grep -qxF "$first_commit" <<<"$roots" \
            || die "$human is not the repository '$name' was prepared from (different history).
Rename its directory to use it as another project."
        [ "$origin" = "$recorded_origin" ] \
            || die "'$name' was prepared from $recorded_origin, but the origin of $human is $origin.
Rename its directory to use it as another project. Only if this is the same repository
under a new name or address, change the third line of $source_file."
        if [ "$recorded_path" != "$human" ] && [ ! "$recorded_path" -ef "$human" ]; then
            [ "$2" -eq 1 ] || die "the name '$name' already belongs to $recorded_path
If you moved that repository, start it once with --moved. Otherwise rename this directory."
            [ ! -e "$recorded_path/.git" ] || die "$recorded_path still exists, so it was not moved"
            write_source
        fi
    else
        [ ! -e "$clone" ] || die "$clone exists but was not prepared by this script; move it away"
        [ ! -e "$CONFIG_DIR/$name.path" ] \
            || die "the name '$name' was already used, for $(cat "$CONFIG_DIR/$name.path")
Rename this directory, or delete the old project's data first (README, \"Manage volumes\")."
        first_commit=$(tail -n 1 <<<"$roots")
        is_commit_id "$first_commit" || die "cannot read the first commit of $human"
    fi
}

require_clone() {
    [ -e "$source_file" ] && [ -d "$clone/.git" ] \
        || die "'$name' is not prepared yet. Start it first:
  $(quoted "$0") $(quoted "$human")"
}

# Runs in the clone: takes a bundle from stdin and moves refs/remotes/upstream/*
# to the given commits. Only these refs change, all or none, and only forward: the
# ancestry is checked here, in a new repository that holds only the bundle, so
# nothing in the clone (replacement objects, grafts) can change it; update-ref then requires the value that was
# checked, and never follows a symbolic ref to one of the agents' branches. Arguments: <ref in the bundle> <branch> <commit>, repeated.
IMPORT='
set -euo pipefail
stop() { echo "$1" >&2; exit "${2:-1}"; }
bundle=$(mktemp); updates=$(mktemp); cat >"$bundle"
heads=$(git bundle list-heads "$bundle")
refs=()
for ((i = 1; i <= $#; i += 3)); do refs+=("${!i}"); done
check=$(mktemp -d); git init -q --bare --template= "$check"
git -C "$check" fetch -q --no-tags "$bundle" "${refs[@]}"
git fetch -q --no-tags --no-write-fetch-head "$bundle" "${refs[@]}"
while [ $# -gt 0 ]; do
    grep -qxF "$3 $1" <<<"$heads" || stop "the bundle does not hold $1 at $3"
    [ "$(git -C "$check" cat-file -t "$3")" = commit ] || stop "$3 is not a commit"
    target=refs/remotes/upstream/$2
    ! git symbolic-ref -q "$target" >/dev/null 2>&1 || stop "$target is a symbolic ref; the Manager has to remove it"
    if old=$(git rev-parse -q --verify "$target"); then
        known=$(git -C "$check" cat-file --batch-check="%(objecttype)" <<<"$old")
        s=1; if [ "$known" = commit ]; then s=0; git -C "$check" merge-base --is-ancestor "$old" "$3" || s=$?; fi
        case $s in
            0) ;;
            1) stop "the history of $2 was rewritten: $3 does not contain $old, which the agents already have" 5 ;;
            *) stop "cannot compare $old with $3" ;;
        esac
    else
        old=0000000000000000000000000000000000000000
    fi
    printf "update %s %s %s\n" "$target" "$3" "$old" >>"$updates"
    shift 3
done
git update-ref --no-deref --stdin <"$updates"
'

# Sets send to <ref> <branch> <commit>, repeated: GitHub's default branch as last
# fetched, and the checked-out branch.
branches_to_send() {
    local id current ahead changes status=0
    id=$(hgit rev-parse --verify "refs/remotes/origin/$default_branch^{commit}") \
        || die "cannot read origin/$default_branch in $human"
    send=("refs/remotes/origin/$default_branch" "$default_branch" "$id")
    current=$(hgit symbolic-ref -q HEAD) || status=$?     # 1: no branch
    [ "$status" -le 1 ] || die "cannot tell which branch is checked out in $human"
    case "$current" in
        ''|refs/heads/?*) current=${current#refs/heads/} ;;
        *) die "HEAD of $human is not a branch: $current" ;;
    esac
    if [ -z "$current" ]; then
        echo "note: no branch is checked out in your repository; only origin/$default_branch is considered"
    elif [ "$current" != "$default_branch" ]; then
        id=$(hgit rev-parse --verify "refs/heads/$current^{commit}") || die "cannot read $current in $human"
        send+=("refs/heads/$current" "$current" "$id")
    fi
    ahead=$(hgit for-each-ref --format='%(objectname)' "refs/heads/$default_branch") \
        || die "cannot read the branches of $human"
    if [ -n "$ahead" ]; then
        # ${send[2]} is GitHub's default branch, $id the last branch that is sent.
        ahead=$(hgit rev-list --count "refs/heads/$default_branch" --not "${send[2]}" "$id") \
            || die "cannot read $default_branch in $human"
        [ "$ahead" -eq 0 ] \
            || warn "$ahead commit(s) of your local $default_branch are not on GitHub and are not sent"
    fi
    changes=$(hgit --no-optional-locks status --porcelain --untracked-files=normal) || die "cannot read the state of $human"
    [ -z "$changes" ] || warn "uncommitted changes in your repository are not sent"
}

bundle_to_send() {
    local i refs=()
    for ((i = 0; i < ${#send[@]}; i += 3)); do refs+=("${send[$i]}"); done
    hgit bundle create -q - "${refs[@]}"
}

# First start: builds the agents' clone aside and moves it into place when it is
# complete. It has no remote, and nothing of the human's Git settings, hooks or
# credentials; only the author of its commits is taken over.
prepare_clone() {
    local author email
    [ ! -e "$clone" ] || die "$clone is not a Git clone; move it away"
    [ ! -e "$CONFIG_DIR/$name.path" ] || die "the agents' clone is missing: $clone
Put it back, or delete the project's data first (README, \"Manage volumes\")."
    author=$(hgit config user.name || true)
    email=$(hgit config user.email || true)
    [ -n "$author" ] && [ -n "$email" ] \
        || die "set user.name and user.email (GitHub's noreply address is best) in $human first"
    branches_to_send
    ensure_image
    mkdir -p "$AGENTS_ROOT" && STAGING=$(mktemp -d "$AGENTS_ROOT/.$name.XXXXXX") && chmod 755 "$STAGING" \
        || die "cannot create a directory in $AGENTS_ROOT"
    in_clone "$STAGING" 'set -euo pipefail
        git init -q --template= -b "$1" .
        git config user.name "$2"; git config user.email "$3"' \
        "$default_branch" "$author" "$email" </dev/null || die "cannot create the agents' clone"
    bundle_to_send | in_clone "$STAGING" "$IMPORT" "${send[@]}" || die "cannot fill the agents' clone"
    in_clone "$STAGING" 'git checkout -q --no-track -B "$1" "refs/remotes/upstream/$1"' \
        "$default_branch" </dev/null || die "cannot check out $default_branch in the agents' clone"
    write_source
    mv "$STAGING" "$clone" || die "cannot create $clone"
    STAGING=
    echo "Prepared the agents' clone: $clone"
    echo "Author of the agents' commits: $author <$email>"
    case "$email" in
        *@users.noreply.github.com) ;;
        *) warn "this address becomes public with the agents' commits. GitHub's noreply address is
recommended: ask the Manager to set user.email in its clone before the first commit" ;;
    esac
}

# Gives the agents the commits they do not have yet. Their working tree, index,
# HEAD and branches are not touched, so this is safe while they work; the Manager
# integrates refs/remotes/upstream/* itself.
sync_clone() {
    local have i branch id old new=0 status=0
    branches_to_send
    ensure_image
    have=$(in_clone "$clone" 'git for-each-ref --format="%(objectname) %(refname)" refs/remotes/upstream' \
        </dev/null) || die "cannot read the agents' clone"
    for ((i = 0; i < ${#send[@]}; i += 3)); do
        branch=${send[$((i + 1))]} id=${send[$((i + 2))]}
        old=$(awk -v r="refs/remotes/upstream/$branch" '$2 == r { print $1 }' <<<"$have")
        [ "$old" != "$id" ] || continue
        new=1
        echo "Sending $branch at $id:"
        if is_commit_id "$old" && hgit cat-file -e "$old^{commit}" 2>/dev/null; then
            hgit log --oneline -n 20 "$old..$id"
        else
            hgit log --oneline -n 1 "$id"
        fi
    done
    if [ "$new" -eq 0 ]; then
        echo "Nothing new to send (see any warning above for what is never sent)."
        return 0
    fi
    bundle_to_send | in_clone "$clone" "$IMPORT" "${send[@]}" || status=$?
    [ "$status" -ne 5 ] || die "nothing was sent. If you rewrote that branch, check out another one, or see
the README (\"Give the agents your latest commits\")."
    [ "$status" -eq 0 ] || die "nothing was sent"
    echo "Sent. The Manager is told at the next start; if it is running now, ask it to
integrate the new upstream commits."
}

# Stops unless ai/<branch> is, or can become, an ordinary branch that is not in use.
check_target() {  # check_target <branch>
    local trees
    ! hgit symbolic-ref -q "refs/heads/ai/$1" >/dev/null 2>&1 \
        || die "ai/$1 is a symbolic ref in your repository; nothing was received"
    trees=$(hgit worktree list --porcelain) || die "cannot list the worktrees of $human"
    ! grep -qxF "branch refs/heads/ai/$1" <<<"$trees" \
        || die "ai/$1 is checked out in your repository, and your files are never changed for you.
Switch to another branch (for example $default_branch) in VS Code and run this again."
}

# Takes the bundle the Manager wrote. Nothing enters the human's repository before
# the scan, and what enters is the scanned file at the scanned commit.
receive_work() {  # receive_work <commit the human inspected, or empty>
    local bundle heads c ref b old tip sum status=0 last paths inspect
    local fetch=(fetch -q --no-tags --no-prune --no-recurse-submodules --no-write-fetch-head)
    ensure_image
    WORK=$(mktemp -d "$CONFIG_DIR/receive.XXXXXX") && mkdir "$WORK/in" "$WORK/out" \
        || die "cannot create a temporary directory"
    bundle="$WORK/in/work.bundle"
    in_clone "$clone" 'f=.git/ai-dev/outgoing/handoff.bundle; [ -f "$f" ] || exit 4; cat "$f"' \
        </dev/null >"$bundle" || status=$?
    [ "$status" -ne 4 ] || die "nothing to receive: the Manager has not handed over a branch yet"
    [ "$status" -eq 0 ] || die "cannot read the handoff from the agents' clone"
    chmod 400 "$bundle"

    # The branch and the commit come from the bundle; both must be well-formed.
    heads=$(hgit bundle list-heads "$bundle" 2>/dev/null) || die "the handoff is not a valid bundle"
    [ "$(wc -l <<<"$heads")" -eq 1 ] || die "the handoff must hold exactly one branch"
    read -r c ref <<<"$heads"
    is_commit_id "$c" || die "the handoff has no valid commit id"
    case "$ref" in
        refs/heads/-*|*/-*|*[!A-Za-z0-9._/-]*) die "the handoff has an unsafe branch name" ;;
        refs/heads/?*) ;;
        *) die "the handoff does not hold a branch" ;;
    esac
    b=${ref#refs/heads/}
    hgit check-ref-format "$ref" && hgit check-ref-format --branch "$b" >/dev/null 2>&1 \
        || die "the handoff has an invalid branch name"
    echo "Handed over: branch $b, commit $c"
    [ -z "$1" ] || [ "$1" = "$c" ] || die "the handoff is not the commit you inspected ($1); nothing was received"
    tip=$(in_clone "$clone" 'git rev-parse -q --verify "$1"' "$ref" </dev/null 2>/dev/null || true)
    [ "$tip" = "$c" ] || warn "the agents' branch $b has moved since. For its latest state, ask the
Manager to hand it over again"

    old=$(hgit for-each-ref --format='%(objectname)' "refs/heads/ai/$b") || die "cannot read the branches of $human"
    [ -z "$old" ] || is_commit_id "$old" || die "your repository has branches below ai/$b; rename them first"
    if hgit cat-file -e "$c^{commit}" 2>/dev/null; then
        if hgit merge-base --is-ancestor "$c" "refs/remotes/origin/$default_branch"; then
            echo "Nothing to do: origin/$default_branch already contains it."
            return 0
        fi
        if [ -n "$old" ] && hgit merge-base --is-ancestor "$c" "$old"; then
            echo "Nothing to do: your branch ai/$b already contains it."
            return 0
        fi
    fi
    check_target "$b"

    hgit rev-list --topo-order "refs/remotes/origin/$default_branch" >"$WORK/in/published" \
        || die "cannot read origin/$default_branch in $human"
    cp "$ROOT/scripts/handoff-scan.sh" "$WORK/in/scan.sh" || die "cannot copy the scan"
    sum=$(hgit hash-object --no-filters "$bundle") || die "cannot read the bundle"
    echo "Scanning for secrets ..."
    docker run --rm --network none --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges \
        --mount "type=bind,source=$WORK/in,target=/in,readonly" \
        --mount "type=bind,source=$WORK/out,target=/out" \
        --entrypoint bash "$IMAGE" /in/scan.sh "$ref" "$c" "$old" </dev/null >"$WORK/log" 2>&1 || status=$?
    printable <"$WORK/log"
    # The exit status decides; what the scan printed must agree with it.
    last=$(tail -n 1 "$WORK/log" | printable)
    case "$status" in
        0) case "$last" in "READY TO PUSH: "*) ;; *) status=1 ;; esac ;;
        3) case "$last" in "SCAN FAILED"*) status=1 ;; esac
           grep -q '^NOT READY: ' "$WORK/log" || status=1 ;;
    esac
    case "$status" in
        0) ;;
        3) if [ -z "$1" ]; then
               # A new directory each time. The human works in it, so it is never cleaned up here.
               [ ! -L "$CONFIG_DIR/inspect" ] || die "$CONFIG_DIR/inspect is a symbolic link; nothing was received"
               mkdir -p "$CONFIG_DIR/inspect" && chmod 700 "$CONFIG_DIR/inspect" \
                   && inspect=$(mktemp -d "$CONFIG_DIR/inspect/$name.XXXXXX") \
                   && cp "$WORK/out/"* "$inspect/" && chmod 400 "$inspect/"* \
                   || die "cannot write the files to inspect to $CONFIG_DIR/inspect; nothing was received"
               die "nothing was received. The files listed above are, under their ids, in
  $inspect
Look at each one without running it, and not in a trusted VS Code window. When you
are sure of every one, run:
  $(quoted "$0") receive $(quoted "$human") --inspected $c"
           fi
           echo "You inspected these file versions of commit $c: continuing." ;;
        5) die "nothing was received: your branch ai/$b has commits the agents do not have.
Check it out, ask the Manager to integrate them after you ran:
  $(quoted "$0") sync $(quoted "$human")" ;;
        10) die "nothing was received. Ask the Manager to remove the secrets." ;;
        *) die "the scan failed; nothing was received" ;;
    esac

    # Only the scanned file and commit. The bundle is imported first, without touching a
    # branch. The branch then moves in a local fetch, which is quick, only goes forward
    # and is refused by Git itself while the branch is checked out or being rebased.
    [ "$(hgit hash-object --no-filters "$bundle")" = "$sum" ] || die "the bundle changed after the scan"
    hgit "${fetch[@]}" "$bundle" "$ref" && [ "$(hgit cat-file -t "$c")" = commit ] \
        || die "cannot import the bundle; nothing was received"
    check_target "$b"
    [ "$(hgit for-each-ref --format='%(objectname)' "refs/heads/ai/$b")" = "$old" ] \
        && GIT_ALLOW_PROTOCOL=file hgit -c protocol.version=2 "${fetch[@]}" . "$c:refs/heads/ai/$b" \
        || die "cannot update ai/$b, which changed or is in use; nothing was received"
    ! hgit symbolic-ref -q "refs/heads/ai/$b" >/dev/null 2>&1 \
        && [ "$(hgit rev-parse "refs/heads/ai/$b")" = "$c" ] \
        || die "ai/$b is not at the scanned commit $c. Do not push it."

    echo
    echo "Received: ai/$b is at $c. Nothing was checked out or pushed. New on it:"
    hgit log --no-color --oneline "refs/remotes/origin/$default_branch..$c" | printable
    hgit diff --no-color --no-ext-diff --no-textconv --stat "refs/remotes/origin/$default_branch...$c" | printable
    paths=$(hgit diff --no-ext-diff --no-textconv --name-only "refs/remotes/origin/$default_branch...$c" -- \
        ':(icase,glob)**/.vscode/**' ':(icase,glob)**/.devcontainer/**' ':(icase,glob)**/.husky/**' \
        ':(icase,glob)**/*.code-workspace' ':(icase,glob)**/.gitattributes' ':(icase,glob)**/.gitmodules' \
        | printable)
    [ -z "$paths" ] || warn "VS Code, Git or other tools can act on these files once they are checked out; read
them first:
$paths"
    echo "Review the changes in VS Code before you check the branch out, then publish it."
}

# Runs in a container that sees the records read-only and writes /out/records.tgz. The
# archive is unpacked there, never on the host, and must equal the records, read
# again afterwards. Exit status: 4 no records, 5 they changed meanwhile.
BACKUP='
set -euo pipefail
umask 077
cd /     # or find complains that it cannot go back to where it started
stop() { echo "$1" >&2; exit "$2"; }
list() { (cd "$1" && find . -mindepth 1 \( -type f -printf "f %P\0" -o -type d -printf "d %P\0" -o -type l -printf "l %P -> %l\0" -o -printf "other %P\0" \) | LC_ALL=C sort -z
          cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum -z); }
main_record() {
    for f in requirements.md decisions.md progress.md; do
        if [ -f "$1/$f" ] && [ ! -L "$1/$f" ] && [ -s "$1/$f" ]; then return 0; fi
    done
    return 1
}
main_record /records || stop "there is no requirements.md, decisions.md or progress.md with content" 4
list /records >/tmp/before
status=0; grep -zq "^other " /tmp/before || status=$?
[ "$status" -eq 1 ] || stop "the records hold something that is not a file, directory or link (or could not be checked)" 1
status=0; tar -C /records -czf /out/records.tgz . || status=$?
case "$status" in 0) ;; 1) stop "the records changed meanwhile" 5 ;; *) stop "tar failed" 1 ;; esac
list /records >/tmp/after
cmp -s /tmp/before /tmp/after || stop "the records changed meanwhile" 5
mkdir /tmp/check
tar -C /tmp/check -xzf /out/records.tgz
list /tmp/check >/tmp/copy
cmp -s /tmp/before /tmp/copy || stop "the archive does not equal the records" 1
main_record /tmp/check || stop "the records changed meanwhile" 5
echo "$(find /tmp/check -type f | wc -l) files, sha256 $(sha256sum /out/records.tgz | cut -d " " -f 1)"
'

# Saves the work records of a project as a whole, and nothing else: not the volumes with
# the conversations and credentials, not the project. Older backups are never touched.
backup_records() {
    local volume="ai-dev-$name-records" present dir file summary attempt status
    # Asked first: "docker run" would create a missing volume, and an empty backup.
    present=$(docker volume ls -q --filter "name=^$volume\$") || die "cannot list the Docker volumes"
    [ "$present" = "$volume" ] || die "'$name' has no work records (no volume $volume); nothing was saved"
    ensure_image
    dir="$(cd "$HOME" && pwd -P)/ai-dev-records/$name"
    [ ! -L "$dir" ] || die "$dir is a symbolic link"
    mkdir -p "$dir" && chmod 700 "$dir" && WORK=$(mktemp -d "$dir/.partial.XXXXXX") || die "cannot write to $dir"
    for attempt in 1 2 3; do
        status=0
        summary=$(docker run --rm --network none --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges \
            --mount "type=volume,source=$volume,target=/records,readonly" \
            --mount "type=bind,source=$WORK,target=/out" \
            --entrypoint bash "$IMAGE" -c "$BACKUP" </dev/null 2>&1 | printable) || status=$?
        [ "$status" -eq 5 ] || break
    done
    [ "$status" -eq 0 ] || [ -z "$summary" ] || echo "$summary" >&2
    case "$status" in
        0) ;;
        4) die "the work records of '$name' are empty; nothing was saved" ;;
        5) die "the work records keep changing; nothing was saved. Try again when the Manager is idle" ;;
        *) die "the backup failed; nothing was saved" ;;
    esac
    [ -s "$WORK/records.tgz" ] || die "the backup is missing or empty; nothing was saved"
    file="$dir/records-$(date -u +%Y%m%dT%H%M%SZ).tgz"
    [ ! -e "$file" ] || die "$file exists already"
    chmod 600 "$WORK/records.tgz" && mv "$WORK/records.tgz" "$file" || die "cannot write $file"
    echo "Saved and checked: $file"
    echo "$summary"
    echo "It holds what the records and review requests hold. Keep it private."
}
