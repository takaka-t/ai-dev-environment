#!/usr/bin/env bash
# Scans a handoff bundle for secrets. scripts/handoff.sh runs it in a container of
# its own, without network and without the human's or the agents' repository:
#
#   handoff-scan.sh <ref> <commit> <previous>
#
#   /in/work.bundle  the bundle; it must hold <ref> at <commit>
#   /in/published    the commits of GitHub's default branch, newest first
#   /out             receives the file versions that could not be scanned
#   <previous>       the commit the human's branch is at now, or empty
#
# Exit status: 0 READY TO PUSH, 3 NOT READY, 5 DIVERGED, 10 SECRETS FOUND, anything
# else SCAN FAILED. Everything it prints can hold text the agents wrote.
set -Eeuo pipefail
umask 077
exec 2>&1     # one stream: the outcome is always the last line
exec 3>&1     # and is shown even when the failing step writes to a file
trap 'echo "SCAN FAILED: a step failed (see above); fix the cause and run it again" >&3' ERR
failed() { echo "SCAN FAILED: $1; run the scan again"; exit 1; }
count() { local n s=0; n=$(grep -c "$@") || s=$?; [ "$s" -le 1 ] || return 2; echo "$n"; }
leaks() { local s=0; gitleaks "$@" --exit-code 10 || s=$?
    case "$s" in 0) ;; 10) echo "SECRETS FOUND: see the findings above"; exit 10 ;;
                 *) failed "gitleaks did not finish (status $s)" ;; esac; }
g=(--config /etc/gitleaks/gitleaks.toml --gitleaks-ignore-path /etc/gitleaks --ignore-gitleaks-allow --redact --no-banner --no-color)
git init -q /tmp/scan && cd /tmp/scan
printf "* diff -export-ignore -export-subst\n" > .git/info/attributes
git fetch -q --no-tags /in/work.bundle "$1:refs/heads/scan"
tip=$(git rev-parse --verify "refs/heads/scan^{commit}")
[ "$tip" = "$2" ] || failed "the bundle does not hold commit $2"
# Fetching the bundle brings in every object of its pack, so it may hold nothing but
# the branch: anything else would arrive without having been scanned.
git rev-list --objects scan | cut -c 1-40 | sort -u > /tmp/reachable
git cat-file --batch-all-objects --batch-check="%(objectname)" | sort -u > /tmp/present
cmp -s /tmp/reachable /tmp/present || failed "the bundle holds objects that are not part of its branch"
# The human's branch may only move forward.
if [ -n "$3" ]; then
    known=$(git cat-file --batch-check="%(objecttype)" <<<"$3")
    s=0
    if [ "$known" = commit ]; then git merge-base --is-ancestor "$3" scan || s=$?; else s=1; fi
    case "$s" in 0) ;; 1) echo "DIVERGED: the bundle does not contain $3"; exit 5 ;;
                 *) failed "cannot compare the bundle with $3" ;; esac
fi
# Everything GitHub does not have yet is scanned: the base is the newest published
# commit the bundle holds. An older base only makes the scan cover more.
git cat-file --batch-check="%(objecttype) %(objectname)" < /in/published > /tmp/published
base=$(awk "\$1 == \"commit\" { print \$2; exit }" /tmp/published)
[ -n "$base" ] || failed "the bundle shares no commit with GitHub's default branch"
commits=$(git rev-list --count "$base..scan")
git rev-list --objects "$base..scan" > /tmp/objects
git cat-file --batch-check="%(objecttype) %(objectname) %(rest)" < /tmp/objects > /tmp/types
objects=$(wc -l < /tmp/objects); types=$(wc -l < /tmp/types)
[ "$objects" -eq "$types" ] || failed "incomplete object list"
bad=$(count -vE "^(commit|tree|blob|tag) [0-9a-f]{40}( |$)" /tmp/types)
[ "$bad" -eq 0 ] || failed "unexpected object records"
blobs=$(count "^blob " /tmp/types)
awk "substr(\$0, 1, 5) == \"blob \" { print substr(\$0, 6) }" /tmp/types > /tmp/blobs
listed=$(wc -l < /tmp/blobs); [ "$listed" -eq "$blobs" ] || failed "incomplete file list"
mkdir /tmp/content
{ echo; git log --format="%H%n%B" "$base..scan"; } > /tmp/content/commit-messages
: > /tmp/unscanned
while read -r sha path; do
    f=/tmp/content/$sha
    { echo; git cat-file blob "$sha"; } > "$f"
    text=$(tr -d "\000" < "$f" | wc -c); all=$(wc -c < "$f")
    [ "$text" -eq "$all" ] || echo "$sha $path" >> /tmp/unscanned
done < /tmp/blobs
files=$(find /tmp/content -type f | wc -l)
[ "$files" -eq "$((blobs + 1))" ] || failed "not every file version was extracted"
leaks git . --log-opts="-m $base..scan" "${g[@]}" --verbose
leaks dir /tmp/content "${g[@]}" --verbose --log-level debug 2> /tmp/log
scanned=$(count "scanned ~" /tmp/log); [ "$scanned" -ge 1 ] || failed "gitleaks reported no scan"
skipped=$(count " DBG skipping" /tmp/log)
if [ "$skipped" -gt 0 ]; then
    grep " DBG skipping" /tmp/log > /tmp/skips
    sed -n "s|.*path=/tmp/content/\([0-9a-f]\{40\}\).*|\1|p" /tmp/skips > /tmp/skipped-ids
    ids=$(wc -l < /tmp/skipped-ids); [ "$ids" -eq "$skipped" ] || failed "gitleaks skipped files it did not name"
    while read -r sha; do
        # Compared as text: awk would take two ids made of digits only for numbers.
        match=$(awk -v s="$sha" "(\"x\" \$1) == (\"x\" s) { n++; print } END { exit n == 1 ? 0 : 1 }" /tmp/blobs) ||
            failed "gitleaks skipped $sha, which is not one of the extracted file versions"
        echo "$match" >> /tmp/unscanned
    done < /tmp/skipped-ids
fi
if [ -s /tmp/unscanned ]; then
    # Written under neutral names, never executable. Only the extensions of common
    # image formats are kept, so that an image viewer opens them.
    sort -u /tmp/unscanned > /tmp/inspect
    while read -r sha path; do
        case "$path" in
            *.[pP][nN][gG]) ext=png ;; *.[jJ][pP][gG]|*.[jJ][pP][eE][gG]) ext=jpg ;;
            *.[gG][iI][fF]) ext=gif ;; *.[wW][eE][bB][pP]) ext=webp ;; *) ext=bin ;;
        esac
        git cat-file blob "$sha" > "/out/$sha.$ext"
    done < /tmp/inspect
    echo "NOT READY: no secrets found, but these file versions could not be scanned:"
    cat /tmp/inspect
    exit 3
fi
echo "READY TO PUSH: no secrets in $commits commit(s) and $blobs file version(s)"
