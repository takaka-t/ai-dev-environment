---
name: git-handoff
description: Hand reviewed commits to the human as a git bundle, or integrate the commits the human sent (refs/remotes/upstream/*). Use when reviewed work is committed, when the human wants the work, and when the session start or the human mentions new upstream commits. This container has no GitHub credentials, so it never pushes or fetches from GitHub itself.
---

# Hand work over with git bundles

The human keeps a separate clone with GitHub credentials. Work moves between that
clone and this repository only as bundles, which the environment's
`scripts/claude.sh` on the host carries, so the human never runs Git inside this
repository. Use only standard Git commands. Never rewrite history.

Branch names that go to the human must pass both checks `scripts/claude.sh`
makes: Git accepts them (`git check-ref-format --branch <name>` succeeds), and they
use only letters, digits, `.`, `_`, `-` and `/`, with no part (between slashes)
starting with `-` (for example `fix-average` or `feature/login`). Check a name
before you create the branch. These rules keep the name from meaning anything to
the human's shell.

## Outgoing: give the human a branch

Do this whenever a reviewed deliverable is committed, without waiting to be asked.

1. Only reviewed, committed work on a work branch goes out (never `main`): the
   last review passed for exactly this content (`ai-dev-review --state <base>` says
   `passed`) and `git status` is clean. After the
   commit, `git rev-parse HEAD^{tree}` must equal the `content` in the
   `<base>.run.json` of the passing review (what the Reviewer saw on disk); if it does not, look at what differs
   (`GIT_ALTERNATE_OBJECT_DIRECTORIES=.git/ai-dev/objects git diff <content> HEAD`) before
   you hand anything over: only line endings or filters that Git applies may differ. Then delete the stored contents of the reviews:
   `ai-dev-content-id --clean`.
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
   human sent, see below) and the commit list (`git log --oneline
   main..<branch>`). They take it with `./scripts/claude.sh receive <their clone>`,
   which scans everything GitHub does not have yet and gives them the branch as
   `ai/<branch>`. If they report findings, fix them and hand over again. If they
   have to inspect files that cannot be scanned, say what each one is.

## Incoming: take what the human sent

At every start, and when the human runs `./scripts/claude.sh sync`, the host puts the
human's commits under `refs/remotes/upstream/`: GitHub's `main` as
`upstream/main`, and the branch the human has checked out, if it is another one,
as `upstream/<branch>`. Nothing else in this repository changes; you integrate
them. The session start lists the ones that `HEAD` does not contain. Never write
these refs yourself.

First bring the local `main` up to `upstream/main` without a new commit:
`git merge --ff-only upstream/main` when `main` is checked out, otherwise
`git fetch . refs/remotes/upstream/main:refs/heads/main`. If that is not a
fast-forward, stop and ask the human. (`main` stands for the default branch.)

`upstream/ai/<branch>` is your own `<branch>` as the human received it, with any
commits they added: integrate it into `<branch>`. Integrate another branch of the
human's only when they ask for it. A branch whose work is already in `main`, for
example after a squash merge, needs nothing.

Then integrate `upstream/<branch>` into the work branch. Bringing in the
human's commits needs no review, but combining them with local work does:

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
