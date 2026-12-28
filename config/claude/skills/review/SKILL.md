---
name: review
description: Have the Reviewer (OpenAI Codex, read-only) review a deliverable - requirements, a design, code or tests - and save the result. Use it for every deliverable before treating it as done, and again after fixes. Manager only.
---

# Request a review from the Reviewer

The Reviewer is Codex running as another user, with a read-only view of this
project at `/review/<name>`: the same working tree you see, including uncommitted
changes. It cannot read `$AI_DEV_STATE_DIR` or this conversation, so the request
must contain everything it needs. It returns JSON that follows
`/etc/codex/review-schema.json`.

Only the Manager requests reviews.

## 1. Write the request

Choose the file names once, as absolute paths, and use the literal paths in every
later command (shell variables do not survive between Bash calls):

```bash
mkdir -p "$AI_DEV_STATE_DIR/reviews"
echo "$AI_DEV_STATE_DIR/reviews/$(date -u +%Y%m%d-%H%M%S)-<target>-r<round>"
```

Every attempt gets a new `<base>`, retries included, so no result or `.exit` file
is ever reused. `<round>` counts every review of this deliverable that returned
exit 0. Write `<base>.request.md` with these sections:

- **Type**: requirements, design, code or tests.
- **Target**: exactly what is reviewed: the paths, and the revision (a commit, or
  "the working tree, including uncommitted and new files"; a range such as
  `main..HEAD` covers commits only). The Reviewer can run read-only git commands.
  Do not let Workers change these files while the review runs.
- **Requirements and acceptance criteria**: quote the relevant text from
  `requirements.md`. The Reviewer cannot open it.
- **Context**: decisions and constraints it needs, from `decisions.md`,
  including findings dismissed with the human's agreement and why.
- **Previous findings** (re-reviews only): give the highest id used so far for
  this deliverable, and a list of every open id with its latest status and what
  was done about it. Paste the earlier results those ids come from. Ask it to
  set `previous_findings` exactly once for each open id (`resolved`,
  `unresolved` or `partial`) and to number new findings after the highest id
  (ids are never reused).
- **Instructions**: "Review independently. Do not modify any file. Report each
  problem with its location, evidence and a recommended fix, and say when a fix
  would go beyond the stated requirements. Use `pass` only if nothing `critical`
  or `major` remains. Use `blocked` if you could not review a required part, and
  say what in `limitations`."

Before you run it, add to `progress.md`: the target, the round, `<base>`, and
"review pending". A session that resumes then knows a review was started.

## 2. Run it

The review takes several minutes. Run it with the Bash tool's
`run_in_background`, and wait for the notification instead of polling:

```bash
ai-dev-review < <base>.request.md > <base>.json 2> <base>.err; rc=$?; echo "$rc" > <base>.exit; echo "exit=$rc"; exit $rc
```

`<base>.exit` keeps the outcome for a later session. When you resume and
`progress.md` shows a review pending, reconcile it before anything else:

- `.exit` exists: read the result as in step 3.
- `.exit` is missing and a review is still running (`pgrep -u reviewer -f
  codex-review`): wait for it; do not start another.
- `.exit` is missing and nothing runs: the attempt did not finish and counts as
  not reviewed. Retry with a new `<base>`, unless this would be the third
  review, in which case ask the human first.

## 3. Read the result

| Exit | Meaning | What to do |
| --- | --- | --- |
| 0 | `<base>.json` holds a valid result | go to step 4 |
| 3 | the review failed or its output was invalid (see `<base>.err`) | not reviewed: record it as pending, retry once (same round) if the error looks transient, then tell the human |
| 4 | the Reviewer's usage limit was reached | not reviewed: record it as pending and tell the human when it can be retried |
| other | the request could not be run | not reviewed: tell the human |

**Only exit 0 is a review.** Any other outcome means the deliverable is
unreviewed. Never write or edit a result yourself.

## 4. Decide

1. **Round limit.** If this was the third review of the deliverable (exit 0) and
   it does not pass under step 5, stop here: record the open findings or the
   coverage gap and take them to the human. No fix and no fourth review without
   the human's decision.
2. **Coverage.** Compare `scope_reviewed` and `limitations` with the request. If a
   required part was not reviewed, or `verdict` is `blocked`, the deliverable is
   not reviewed: fix the cause (for example a missing file or unclear request)
   and review again, or tell the human.
3. **Reconcile.** Every id from earlier results that was not `resolved` must
   appear in `previous_findings` exactly once. An id that is missing stays open.
   If an id appears twice, or a new finding reuses an earlier id or a number not
   above the recorded highest, the result is ambiguous: treat the affected
   findings as open and ask the Reviewer to clarify in the next round (the round
   limit still applies).
4. **Scope.** Before any fix starts, check each finding against the agreed
   requirements. A finding that asks for more (new behaviour, a stricter
   specification) is a change to the requirements: ask the human whether to adopt
   it. Do not hand it to a Worker until the human agrees.
5. **Pass** only if `verdict` is `pass`, the coverage is complete, no `critical`
   or `major` finding is open, and every earlier `critical` or `major` finding is
   `resolved`. Record what was done with each open `minor` or `nit` finding
   (fixed, or deferred and why).
6. Otherwise send the findings within the requirements to a Worker, then request
   a re-review (round + 1) with the open results.
7. To dismiss a finding, record the reason in `decisions.md`; ask the human first
   if it is `critical` or `major`. Tell the Reviewer about approved dismissals in
   the next request.
8. A pass covers exactly the reviewed content. If any reviewed file changes
   afterwards, including by a merge, run the tests and review it again.

Replace "review pending" in `progress.md` with the verdict, the round and the file
name.
