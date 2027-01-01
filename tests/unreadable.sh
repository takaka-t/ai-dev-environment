# ai-dev-content-id with things it cannot read. On a file system of the container, where
# permissions apply (on Docker Desktop's shared folders they do not).
. /tests/lib.sh
cd /workspaces/demo
git init -q -b main .; git config user.name t; git config user.email t@example.invalid
mkdir -p d/e; echo 1 >d/e/f; echo 2 >a; git add -A; git commit -qm a 2>/dev/null; id=$(ai-dev-content-id)
for mode in 000 400 600; do
    chmod $mode d/e; ok "tracked files in a directory of mode $mode: no id" no ai-dev-content-id; chmod 755 d/e
done
chmod 000 d; ok 'nor deeper in one' no ai-dev-content-id; chmod 755 d
mkdir -p n/m; echo 3 >n/m/f; chmod 000 n/m; ok 'new files: no id' no ai-dev-content-id
ok 'and the reason' grep -q 'cannot list every file.*n/m' <(ai-dev-content-id 2>&1); chmod 755 n/m; rm -r n
chmod 000 a; ok 'a file: no id' no ai-dev-content-id; chmod 644 a
rm a; mkfifo a; ok 'a pipe in place of a file: no id' no ai-dev-content-id; rm a
is 'really deleted files: Git says the same' "$(ai-dev-content-id)" "$(git add -A; git write-tree)"
echo 2 >a; is 'and back' "$(ai-dev-content-id)" "$id"
# If something is closed to other users, nothing of the project gets into the store.
git_sees() { cp .git/index /tmp/index; GIT_INDEX_FILE=/tmp/index sh -c 'git add -A; git write-tree'; }
empty() { [ -z "$(find .git/ai-dev/objects -type f)" ]; }
closed() {  # closed <text>: what is there now
    rm -rf .git/ai-dev/objects; local one; one=$(ai-dev-content-id 2>/tmp/said)
    is "$1: counts" "$one" "$(git_sees)"; ok "$1: nothing is stored, not even a name" empty; ok "$1: says so" grep -q 'closed to other users' /tmp/said
}
echo PRIVATE >p1; chmod 600 p1; closed 'a file of mode 600'; one=$(ai-dev-content-id 2>/dev/null)
echo more >>p1; ok 'a change in it is noticed' [ "$(ai-dev-content-id 2>/dev/null)" != "$one" ]
chmod 640 p1; closed 'a file for the group only'; chmod 644 p1
rm -rf .git/ai-dev/objects; ok 'all open: no message' [ -z "$(ai-dev-content-id 2>&1 >/dev/null)" ]; ok 'and stored' no empty
mkdir -p q/r/s; echo x >q/r/s/f; ln -s x q/r/l; for mode in 700 750 711 754; do chmod $mode q/r; closed "a directory of mode $mode"; done; chmod 755 q/r
mkdir -m 700 ./-; echo x >./-/f; closed 'a directory named "-"'; rm -r ./-; echo x >./-; chmod 600 ./-; closed 'a file named "-"'; rm ./-
chmod 700 .; closed 'the project itself'; chmod 755 .
mkdir -m 700 ignored; echo ignored >.git/info/exclude; echo x >ignored/f; ok 'ignored files do not matter' [ -z "$(ai-dev-content-id 2>&1 >/dev/null)" ]
finish unreadable
