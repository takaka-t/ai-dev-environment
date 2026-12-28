---
name: git-handoff
description: Hand reviewed commits to the human as a git bundle, or bring in commits the human provides as a bundle. Use when the human wants to fetch the work or to update the project from GitHub. This container has no GitHub credentials, so it never pushes or fetches from GitHub itself.
---

# Hand work over with git bundles

The human keeps a separate clone with GitHub credentials. Work moves between that
clone and this repository only as bundle files, so the human never runs Git inside
this repository. Use only standard Git commands. Never rewrite history.

Branch names that go to the human must pass both checks the human's commands
make: Git accepts them (`git check-ref-format --branch <name>` succeeds), and they
use only letters, digits, `.`, `_`, `-` and `/`, with no part (between slashes)
starting with `-` (for example `fix-average` or `feature/login`). Check a name
before you create the branch. These rules keep the name from meaning anything to
the human's shell.

## Outgoing: give the human a branch

1. Only reviewed, committed work on a work branch goes out (never `main`): the
   last review passed for exactly this content and `git status` is clean.
2. Create the bundle. It always has this file name and holds the whole branch
   (the human's checks need its full history):

   ```bash
   mkdir -p .git/ai-dev/outgoing
   git bundle create .git/ai-dev/outgoing/handoff.bundle "refs/heads/<branch>"
   git bundle verify .git/ai-dev/outgoing/handoff.bundle
   git bundle list-heads .git/ai-dev/outgoing/handoff.bundle
   ```

   `list-heads` must show exactly one line: the branch and its tip.
3. Tell the human the branch, its full tip commit id (`git rev-parse <branch>`),
   the base (`git rev-parse main`; `main` is kept equal to the last `main` the
   human provided, see below) and the commit list (`git log --oneline
   main..<branch>`), and point them to "Hand work to GitHub" in the environment's
   README for their side. The human checks everything that GitHub does not have
   yet, whatever base you report.

## Incoming: take what the human provides

The human copies a bundle into a new file under `/tmp` in this container and
tells you its path (`/tmp/ai-dev-incoming.XXXXXX`). Use exactly that path:

```bash
git bundle verify <path>
git bundle list-heads <path>
git fetch --no-tags <path> "<ref-from-list-heads>:refs/remotes/upstream/<branch>"
git rev-parse refs/remotes/upstream/<branch>   # must equal the id list-heads showed
```

Stop if any of these fails or the ids differ, and tell the human. Remove the file
only after they succeed.

If the bundle holds the human's `main`, first bring the local `main` up to it
without a new commit: `git merge --ff-only upstream/main` when `main` is checked
out, otherwise `git fetch . refs/remotes/upstream/main:refs/heads/main`. If that is
not a fast-forward, stop and ask the human.

Then integrate `upstream/<branch>` into the work branch. The human's commits are
already on GitHub; bringing them in needs no review, but combining them with
local work does:

- **Already included** (`git merge-base --is-ancestor upstream/<branch> HEAD`):
  nothing to do; no review is needed.
- **Fast-forward** (`git merge-base --is-ancestor HEAD upstream/<branch>`): run
  `git merge --ff-only upstream/<branch>`. No new commit is made. If a work
  branch with a passing review now contains different content, its pass no
  longer holds: test and review it again before handing it over.
- **Otherwise merge without committing:** `git merge --no-commit --no-ff
  upstream/<branch>`. Resolve conflicts, run the tests, and have the staged
  result reviewed (the `review` skill, target "the working tree, including
  staged changes"). Commit the merge only after a pass, exactly as reviewed. If
  it cannot pass, run `git merge --abort` and tell the human.

If an ancestry check fails with an error rather than a plain "no", stop and tell
the human. Never rebase or otherwise rewrite commits. If a merge is not suitable,
ask the human.
