# ai-dev-content-id.
. /tests/lib.sh
cd /workspaces/demo
git init -q -b main .; git config user.name t; git config user.email t@example.invalid
echo ignored >.gitignore; echo a >a.txt; git add -A; git commit -qm a; echo b >>a.txt; echo new >new.txt; echo x >ignored
gitsum() { find .git -path .git/ai-dev -prune -o -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum; }

before=$(gitsum); id=$(ai-dev-content-id)
is 'the same content gives the same id' "$(ai-dev-content-id)" "$id"
is 'the index, refs and objects of the repository are unchanged' "$(gitsum)" "$before"
times() { find .git -path .git/ai-dev -prune -o -type f -printf '%p %T@\n' | sort; }
sleep 0.1; then=$(times); echo x >x; ai-dev-content-id >/dev/null; is 'their times too, loose' "$(times)" "$then"
git gc -q; then=$(times); ai-dev-content-id >/dev/null; is 'and packed' "$(times)" "$then"; rm x
git config core.splitIndex true; git update-index --split-index; before=$(gitsum) files=$(find .git -path .git/ai-dev -prune -o -type f -print | sort)
echo x >x; ai-dev-content-id >/dev/null; is 'a split index: no new files' "$(find .git -path .git/ai-dev -prune -o -type f -print | sort)" "$files"
is 'nor other contents' "$(gitsum)" "$before"; ok 'it was one' grep -q sharedindex <<<"$files"; rm x; git update-index --no-split-index; git config --unset core.splitIndex; rm .git/sharedindex.*
is 'ignored files do not count' "$(echo y >>ignored; ai-dev-content-id)" "$id"
ok 'new files count' [ "$(echo more >>new.txt; ai-dev-content-id)" != "$id" ]
echo new >new.txt; is 'going back gives the first id' "$(ai-dev-content-id)" "$id"

ok 'stored contents are readable for the Reviewer' [ -z "$(find .git/ai-dev/objects ! -perm -o=r)" ]

# The id is that of the bytes on disk, and nothing the project's settings name is run.
id=$(ai-dev-content-id)
is 'the same id from elsewhere' "$(cd /tmp && GIT_DIR=/nonexistent GIT_WORK_TREE=/ ai-dev-content-id)" "$id"
printf '#!/bin/sh\ntouch /tmp/helper-ran\ncat\n' >/tmp/helper; chmod +x /tmp/helper; printf '* text=auto filter=f\n' >.git/info/attributes
git config filter.f.clean /tmp/helper; git config core.fsmonitor /tmp/helper; mkdir -p .git/hooks; cp /tmp/helper .git/hooks/post-index-change
echo changed >>a.txt; other=$(ai-dev-content-id); ok 'no filter, monitor or hook runs' [ ! -e /tmp/helper-ran ]; ok 'a changed file counts' [ "$other" != "$id" ]
sed -i 's/$/\r/' a.txt; ok 'line endings count' [ "$(ai-dev-content-id)" != "$other" ]; sed -i 's/\r$//' a.txt; is 'and back' "$(ai-dev-content-id)" "$other"
chmod +x a.txt; ok 'the executable bit counts' [ "$(ai-dev-content-id)" != "$other" ]; chmod -x a.txt
git config --unset filter.f.clean; git config --unset core.fsmonitor; rm .git/info/attributes .git/hooks/post-index-change
sed -i '$d' a.txt; is 'as at the beginning' "$(ai-dev-content-id)" "$id"
ln -s a.txt 'a link'; mkdir -p 'dir "q"'; echo x >'dir "q"/-n ü*'; git add -A; git commit -qm names --no-verify
is 'links and unusual names' "$(ai-dev-content-id)" "$(git rev-parse 'HEAD^{tree}')"
same() { is "$1" "$(ai-dev-content-id)" "$(cp .git/index /tmp/index; export GIT_INDEX_FILE=/tmp/index; git add -A; git write-tree)"; }     # as Git sees it
mkdir sub; git init -q sub; echo x >sub/f; ok 'a repository inside the project is refused' no ai-dev-content-id; rm -rf sub
# Names that end like others, or hold line breaks: each has its own content.
cr=$'a.txt\r'; echo other >"$cr"; echo x >$'line\nbreak\ttab'; same 'line breaks in names'
one=$(ai-dev-content-id); echo changed >>"$cr"; ok 'and a change counts' [ "$(ai-dev-content-id)" != "$one" ]; rm "$cr" $'line\nbreak\ttab'
# A file that becomes a directory, a directory that becomes a file or a link.
mkdir -p d/e; echo 1 >d/e/f; echo 2 >g; git add -A; git commit -qm dirs --no-verify
rm g; mkdir g; echo 3 >g/h; same 'a file replaced by a directory'
rm -r g; git init -q /tmp/g; echo x >/tmp/g/x; cp -r /tmp/g g; ok 'a file replaced by a repository is refused' no ai-dev-content-id; rm -rf g
rm -r d; echo 4 >d; same 'a directory replaced by a file'
rm d; mkdir -p /tmp/private/e; echo PRIVATE-TEXT >/tmp/private/e/f; ln -s /tmp/private d; same 'a directory replaced by a link'
secret=$(git hash-object /tmp/private/e/f); ok 'and nothing behind it is read' [ ! -e ".git/ai-dev/objects/${secret:0:2}/${secret:2}" ]
# The same while it runs: whatever it sees, nothing from outside is stored.
rm d; mkdir -p /tmp/inside/e; echo 1 >/tmp/inside/e/f; cp -r /tmp/inside d
( for i in {1..300}; do mv d .git/moved; ln -s /tmp/private d; rm d; mv .git/moved d; done ) & swap=$!
while kill -0 $swap 2>/dev/null; do ai-dev-content-id >/dev/null 2>&1; done
ok 'nor while directories are being exchanged' [ ! -e ".git/ai-dev/objects/${secret:0:2}/${secret:2}" ]
for i in {1..450}; do echo "$i" >"many $i"; done; chmod +x 'many 7'; same 'more files than are open at a time'; rm many*
rm -rf d g; git reset -q --hard HEAD~1
objects=$(find .git/objects -type f | wc -l); mv .git/ai-dev /tmp/kept; ln -s . .git/ai-dev
ok 'a link to the real objects: no id' no ai-dev-content-id; ok 'and no cleaning' no ai-dev-content-id --clean
is 'the objects are all there' "$(find .git/objects -type f | wc -l)" "$objects"; rm .git/ai-dev; mv /tmp/kept .git/ai-dev
git reset -q --hard HEAD~1

git add -A; git commit -qm b --no-verify; is 'after committing everything, the id is the tree of HEAD' "$(ai-dev-content-id)" "$(git rev-parse 'HEAD^{tree}')"
git bundle create -q /tmp/b.bundle main; git init -q --bare /tmp/c; git -C /tmp/c fetch -q /tmp/b.bundle main
is 'nothing extra in a bundle' "$(git -C /tmp/c cat-file --batch-all-objects --batch-check | wc -l)" "$(git rev-list --objects main | wc -l)"
ai-dev-content-id --clean; ok 'clean removes the stored contents' [ ! -e .git/ai-dev/objects ]; ok 'and nothing else' git fsck --strict
finish content
