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

Only the Manager requests reviews. Before a review of code, the tests must have
passed for this content: a review is not a way to find out whether it works.

## 1. Fix the frame, once per deliverable

Before the first review, write down in `progress.md`, and repeat in every request:

- **Scope**: what is reviewed, and what is not.
- **Assumptions**: how and by whom it is used, and what may be taken for granted.
- **Threat model**: what it has to withstand (for example "a local tool, no
  untrusted input"), so that findings match the real risk.
- **Criteria for a pass**: the acceptance criteria, and no open `critical` or `major`
  finding.

The frame stays as it is until the deliverable passes. **Never narrow or loosen it
because of a finding**; only the human changes requirements.

## 2. Write the request

Choose the file names once, as absolute paths, and use the literal paths in every
later command (shell variables do not survive between Bash calls):

```bash
mkdir -p "$AI_DEV_STATE_DIR/reviews"
echo "$AI_DEV_STATE_DIR/reviews/$(date -u +%Y%m%d-%H%M%S)-<target>-r<round>"
```

Keep `<target>` the same for all rounds of a deliverable. Every attempt gets a new
`<base>`, retries included. `<round>` counts the reviews of this deliverable that
returned exit 0, this one included, so it starts at 1 (`ai-dev-review` refuses another
number). Write `<base>.request.md`:

- **Type** and **target**: requirements, design, code or tests; the paths, and what the
  change is compared with, for example "all changes since `main`, uncommitted and new
  files included". What is reviewed is always **the project as it is on disk**; never ask
  for a commit or a range without the uncommitted changes. If something on disk does not
  belong to the deliverable, take it away first.
- **The frame** from step 1.
- **Requirements**: quote what is relevant from `requirements.md`: everything that
  concerns the deliverable in a full review, only what concerns the findings and
  the changes in a narrowed one.
- **Context**: decisions and constraints it needs, the test results, and findings
  dismissed with the human's agreement and why.
- **Instructions**: "Review independently. Do not modify any file. Read what you need
  and no more. Give each finding a category. `requirement`, `bug` and `security` are
  problems within the scope and threat model above; anything that goes beyond the
  stated requirements is a `suggestion`, `minor` or `nit`, and does not stand in the
  way of `pass`. Report all problems you find now, not one per round. Use `pass` only if
  nothing `critical` or `major` remains. Use `blocked` if you could not review a
  required part, and say what in `limitations`."

**The first review is a full one**: the agreed requirements and the whole change. So is
every further one until a full review *covered* the deliverable: it counts (`--state`
says `passed` or `changes_required`) and left out nothing that was required (step 4).

**After that a re-review is narrowed** to the previous findings, what changed since the
last review that counts, and what those changes affect. A review that was `blocked`,
failed or no longer counts is never the one to compare with; if it was to cover something,
ask for that again. Add to the request:

- "This is a re-review. Check the previous findings, the changes and their effects.
  Go further where you see a reason to, and say so in `scope_reviewed`."
- **What changed**, by the `content` in the `<base>.run.json` of that last review and the
  output of `ai-dev-content-id` now (this shows uncommitted changes too):
  `GIT_ALTERNATE_OBJECT_DIRECTORIES=.git/ai-dev/objects git diff <last> <now>`.
  After `--request-only` there is no `content`: quote the full current text again and add
  the `diff` between the text in its `<base>.request.md` and the current one.
  If that review of a project has no `content`, or `git diff` cannot find it (it was
  cleaned up after a commit, or a file is closed to other users), **ask for a
  full review instead**, with the previous findings and the same frame, and note in
  `progress.md` why.
- **Previous findings**: the highest id used so far, and every open id with its text,
  latest status and what was done about it. Ask it to set `previous_findings` exactly
  once for each (`resolved`, `unresolved` or `partial`) and to number new findings
  after the highest id (ids are never reused).

**Return to a full review** when a fix touched something central (security,
permissions, data, interfaces used elsewhere), changed a large part of the
deliverable, or changed the design; and when a narrowed review finds a new
`critical` or `major` problem outside the changes. If fixes like these were only
seen by narrowed reviews, a full review must pass before the deliverable does.

Before you run it, add to `progress.md`: the target, the round, `<base>`, and
"review pending".

## 3. Run it

Let no Worker change the project meanwhile. Run it with the Bash tool's
`run_in_background`, and wait for the notification instead of polling:

```bash
ai-dev-review <base>
```

With `--request-only` before `<base>` when everything under review is in the request
itself (for example requirements); Workers may then go on.

It writes `<base>.err` (progress) and `<base>.run.json` (the record: times, content,
model, tokens, limits; `null` means unknown). Read the result with

```bash
ai-dev-review --result <base>
```

which prints it only if it counts. **Nothing else is a review**: do not read a result out
of the record, never write or edit one, and never change `<base>.request.md` once the
review was started, because the result counts only for exactly that request.

| Exit | Meaning | What to do |
| --- | --- | --- |
| 0 | there is a result that counts | go to step 4 |
| 3 | the review failed (`<base>.err` names the kind of error, not its words) | retry once if the kind is `connection` or `service`, then tell the human |
| 4 | the usage limit of Codex was reached | see "Usage limit" |
| 5 | ten rounds are used up, or this round had three attempts without a result | tell the human what failed. After ten rounds that is the end of it: see "When to stop". For another attempt, and only if they allow it, add `--human-approved` |
| 6 | the project, or the request, changed during the review | find out what changed it and stop that first, then review again |
| 75 | another review is running | wait for that one |
| other | the request could not be run | correct the call, or tell the human |

Anything but 0 means "not reviewed": record it as pending.

**When you resume** and a review was pending, ask `ai-dev-review --state <base>`, again
right before you would start another:

- `running`: wait for it.
- `passed`, `changes_required`, `blocked`: read it with `--result`.
- `failed`: it has no result, or one that no longer counts. `exit` in the record says why;
  if it is 0, the request was changed afterwards: that round is used up, so review again
  as the next one.
- `old-passed`, `old-changes_required`, `old-blocked`: from before there were records.
  Nothing shows which content it was about, so it is history only: its findings
  (`<base>.json`) are useful, but what still needs a review needs a new, full one.
- `cut-off`, `not-run`: not reviewed. Check that the project is as you expect, and request
  it again with a new `<base>` (exit 75 then means that the old Codex is still running:
  wait until it has ended).

**Usage limit.** Tell the human which review is waiting and when the limit resets
(`usage_limit.resets_at` in `<base>.run.json`, in seconds since 1970; say "unknown" if
it is `null`). Go on with work that
does not need the review. If the reset is known, less than 24 hours away, `run-state`
is `working` and `CronCreate` is available, schedule **one** retry, once only (not
recurring), five minutes after the reset, with this prompt, which must begin with
`[scheduled]` (a hook then stops it unless `run-state` is `working`): "[scheduled] Only if
`$AI_DEV_STATE_DIR/run-state` is exactly `working` and <target> is still
unreviewed: request the pending review again. Otherwise do nothing." If that retry
hits the limit again, or no retry can be scheduled, set `run-state` to `stopped` and
tell the human what to say to go on, for example "retry the pending review". Never
poll the limit.

## 4. Decide

1. **Coverage.** Compare `scope_reviewed` and `limitations` with the request. If a
   required part was not reviewed, or `verdict` is `blocked`, the deliverable is not
   reviewed: fix the cause and review again.
2. **Reconcile.** Every open id must appear in `previous_findings` exactly once. An
   id that is missing stays open. If an id appears twice or was reused, treat the
   findings concerned as open and have it clarified in the next round.
3. **Sort the findings.**
   - `requirement`, `bug`, `security` that are `critical` or `major`: fix them. To
     dismiss one, ask the human.
   - The same as `minor` or `nit`: decide by effect and effort; fix it, or record it
     as a remaining issue with the reason.
   - `suggestion`, and every fix that would go beyond the agreed requirements: do not
     build it. Record it under "improvement candidates" in `progress.md`, and list
     them all with your recommendation in the report on the next milestone. That needs no
     answer: go on without them unless the human wants one.
   - If you think a category or severity is wrong, say so with your reason in the next
     request; do not just change it.
4. **Pass** only if `verdict` is `pass`, the coverage is complete, and no `critical`
   or `major` finding from any round is open.
5. **Otherwise** give all findings to be fixed to a Worker together, run the tests,
   and request the next round. Do not request one if nothing was fixed or clarified.

A pass covers exactly the reviewed content (`content` in `<base>.run.json`). If a
reviewed file changes afterwards, including by a merge, test and review it again.

## 5. When to stop

**Ten reviews** per deliverable are the most there are (`ai-dev-review` refuses more,
with `--human-approved` too), not a goal. If the tenth is no pass, the deliverable is
not reviewed: stop and report it like the cases below. Never start again under
another target name.

Stop earlier, set `run-state` to `awaiting-approval`, and bring the open findings,
what was tried and your recommendation to the human, as soon as

- the same `critical` or `major` finding is unresolved in **four** reviews in a row, or
- the number of open `critical` and `major` findings did not go down in **three**
  reviews in a row.

Before it comes to that: when a finding is unresolved for the **second** time in a row,
do not send the same fix again. Look for the cause (a wrong design, a
misunderstood requirement, an unclear request) and change the approach.

Replace "review pending" in `progress.md` with the verdict, the round, the open
findings and the file name.
