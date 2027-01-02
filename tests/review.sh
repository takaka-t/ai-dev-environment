# ai-dev-review and codex-review, with codex-stub in place of Codex.
. /tests/lib.sh
export AI_DEV_STATE_DIR=/tmp/state
R=$AI_DEV_STATE_DIR/reviews; mkdir -p "$R"; cd /workspaces/demo
git init -q -b main .; git config user.name t; git config user.email t@example.invalid
echo ignored >.gitignore; echo a >a.txt; git add -A; git commit -qm a; echo b >>a.txt; echo new >new.txt; echo x >ignored
n=0
whole() { jq -nc --arg v "$1" --arg s "${2:-}" '{verdict: $v, summary: "", scope_reviewed: "", limitations: "", previous_findings: [],
    findings: [$s | select(. != "") | {id: "F1", severity: ., location: "", issue: "", evidence: "", recommendation: ""}]}'; }     # an old result
go() {  # go <mode> [option]: sets base and rc
    echo "$1" >/tmp/codex-mode; chmod 644 /tmp/codex-mode; n=$((n + 1)); base=$R/20260102-$(printf %06d $n)-t$n-r1
    echo "please review $n" >"$base.request.md"; rc=0; ai-dev-review ${2:+"$2"} "$base" 2>/tmp/err || rc=$?
}
q() { jq -r "$1" "$base.run.json"; }
result() { ai-dev-review --result "$base" 2>/dev/null; }

id=$(ai-dev-content-id)

# A record that cannot be written at the end is a review that was cut off.
echo slow >/tmp/codex-mode; base=$R/20260101-000001-unwritten-r1; echo x >"$base.request.md"
( sleep 1.5; mkdir "$base.run.json.new" ) & rc=0; ai-dev-review "$base" 2>/tmp/err || rc=$?; wait
is 'the end cannot be recorded: exit' "$rc $(ai-dev-review --state "$base")" '3 cut-off'; rm -r "$base".*

go good
is 'good review: exit' "$rc" 0
is 'result' "$(result | jq -r .verdict)" changes_required
is 'one record holds it all' "$(cd "$R" && ls "$(basename "$base")".* | sed 's/.*-r1//' | tr '\n' ' ')" '.err .request.md .run.json '
is 'the request reached Codex' "$(head -n 1 /tmp/codex-request)" "please review $n"
ok 'with what is really under review' grep -q 'the project as it is on disk now, uncommitted and new files included, HEAD [0-9a-f]' /tmp/codex-request
is 'content id recorded' "$(q .content)" "$id"
is 'actual model and effort' "$(q '.model + " " + .effort')" 'model-that-ran high'
is 'configured model apart from it' "$(q .configured.model)" gpt-6.3-astra
is 'tokens' "$(q '[.tokens[]] | join(" ")')" '100 80 7'
is 'share of the 5-hour limit' "$(q '.limits.five_hours | "\(.used_percent_first) \(.used_percent) \(.resets_at)"')" '10.0 14.0 1798483524'
ok 'counts in status' grep -q "t$n-r1: changes_required, critical 0, major 1, minor 1, nit 0" <(ai-dev-status)
ok 'progress shows kinds of steps' grep -q 'step 1: command_execution' "$base.err"
ok 'progress shows no content' no grep -rq SECRET-COMMAND "$R"
ok 'read-only sandbox requested' grep -qx read-only /tmp/codex-args
ok 'no temporary file left' [ -z "$(find "$R" -name '*.new')" ]
rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; is 'a used name is refused' "$rc" 2
is 'and its result is kept' "$(result | jq -r .verdict)" changes_required

go one; is 'a single observation is not called the first' "$(q '.limits.five_hours | "\(.used_percent) \(.used_percent_first)"')" '10.0 null'
go nostats; is 'no session file: still a review' "$rc" 0
is 'unknown values are null, not guessed' "$(q '"\(.model) \(.effort) \(.tokens) \(.limits)"')" 'null null null null'
go badsession; is 'unreadable session file: still a review' "$rc" 0; is 'model unknown' "$(q .model)" null
for mode in invalid empty crash; do
    go $mode; is "$mode: exit" "$rc" 3; is "$mode: exit in the record" "$(q .exit)" 3
    ok "$mode: no result" no result; is "$mode: none in the record" "$(q .review)" null
done
for mode in limit limit-session limit-ended limit-other limit-stderr limit-mixed limit-late; do
    go $mode; is "$mode: exit" "$rc" 4; ok "$mode: no result" no result
done
is 'no reset time known' "$(q .usage_limit.resets_at) $(tail -n 1 "$base.err")" 'null resets at an unknown time'
# What Codex says about the reset, in whole; anything not understood completely is unknown.
resets() {  # resets <words> <seconds from now, or a time, or null>
    echo " $1" >/tmp/codex-says; chmod 644 /tmp/codex-says; go limit-says; local got want=$2; got=$(q .usage_limit.resets_at)
    [ "$want" = null ] || { [[ "$want" =~ ^[0-9]+$ ]] && want=$(($(date +%s) + want)) || want=$(date -ud "$want" +%s); [ $((got - want)) -ge -90 ] && [ $((got - want)) -le 90 ] && got=$want; }
    is "reset: $1" "$rc $got" "4 $want"
}
resets 'Try again in 2 hours 5 minutes.' 7500; resets 'Try again in 1 hour and 45 minutes.' 6300; resets 'Try again in 1 day, 3 hours, and 2 minutes.' 97320
resets 'Try again in 45m.' 2700; resets 'or try again at Jan 6th, 2031 2:07 AM.' '2031-01-06 02:07'
soon=$(date -ud '+3 hours' +%s); resets "or try again at $(date -ud "@$soon" '+%-I:%M %p')." "@$soon"
resets 'Try again in 1 hour or 45 minutes later.' null; resets 'Try again at 3:57 PM tomorrow.' null; resets 'Try again in 2 fortnights.' null; resets 'Try again soon.' null
go limit-twice; got=$(q .usage_limit.resets_at); ok 'the time is in an earlier event of the same error' [ $((got - $(date +%s) - 7200)) -le 5 -a $((got - $(date +%s) - 7200)) -ge -90 ]
go limit-before; is 'the time of an earlier error is not used' "$rc $(q .usage_limit.resets_at)" '4 null'
ok 'session start: unknown' grep -q 'usage limit of Codex. Reset: unknown' <(/usr/local/libexec/ai-dev/session-start)
go limit-over; is 'nor does an earlier limit hide a later error' "$rc $(q .usage_limit) $(tail -n 1 "$base.err")" '3 null kind of error: connection'
go limit-recovered; is 'nor is one that is over the reason of a crash without an error' "$rc $(q .usage_limit) $(tail -n 1 "$base.err")" '3 null kind of error: unknown'
go limit-gone; is 'also if only the session and the log had it' "$rc $(q .usage_limit) $(tail -n 1 "$base.err")" '3 null kind of error: unknown'
go limit-only; got=$(q .usage_limit.resets_at); ok 'the session alone tells the limit and the time, whatever the log says' [ "$rc" = 4 -a $((got - $(date +%s) - 7200)) -le 5 -a $((got - $(date +%s) - 7200)) -ge -90 ]
is 'the record holds nothing else of it' "$(q 'keys - ["state","pid","started","ended","exit","request","request_only","content","session","configured","model","effort","tokens","limits","usage_limit","review"] | length')" 0
go error-event; ok 'the kind of an error is kept' grep -q '^kind of error: sign-in, HTTP status 401$' "$base.err"
go error-stderr; ok 'also from the error log' grep -q '^kind of error: connection$' "$base.err"
ok 'the words of errors are not' no grep -rq PRIVATE-TEXT "$R"
go contradiction; is 'a pass that lists a major finding is saved as none' "$rc $(result | jq -r .verdict) $(q .review.verdict) $(ai-dev-review --state "$base")" '0 changes_required changes_required changes_required'
rc=0; mkdir -p /tmp/other; git init -q /tmp/other; git -C /tmp/other -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m x
export GIT_DIR=/tmp/other/.git; go good; unset GIT_DIR; is 'a GIT_DIR of the caller' "$rc" 0
ok 'does not change the HEAD that is named' grep -q "HEAD $(git rev-parse --short HEAD)" /tmp/codex-request
go limit; is 'reset time recorded' "$(q '"\(.limits.five_hours.used_percent) \(.usage_limit.resets_at)"')" '100.0 1798483524'
ok 'status shows it' grep -q "t$n-r1: NOT REVIEWED (exit 4), usage limit of Codex, resets 2026-12-28T18:45:24Z" <(ai-dev-status)
is 'session start names the reset' "$(/usr/local/libexec/ai-dev/session-start | grep -c 'usage limit of Codex. Reset: 2026-12-28T18:45:24Z')" 1

( sleep 1; echo changed >>a.txt ) & go slow; wait
is 'content changed during the review: exit' "$rc" 6; ok 'no result' no result; is 'exit in the record' "$(q .exit)" 6
( sleep 1; echo changed >>a.txt ) & go slow --request-only; wait
is 'request only: changes do not matter' "$rc" 0; is 'no content id claimed' "$(q .content)" null

( sleep 1; echo more >>"$R/20260102-$(printf %06d $((n + 1)))-t$((n + 1))-r1.request.md" ) & go slow --request-only; wait
is 'request changed during the review: exit' "$rc" 6; ok 'no result' no result
go good --request-only; is 'as requested' "$(ai-dev-review --state "$base")" changes_required; echo more >>"$base.request.md"
is 'request changed afterwards: no result for it' "$(ai-dev-review --state "$base")" failed

# The wrapper is killed, Codex goes on: no other review may start.
go orphan; is 'wrapper killed: exit' "$rc" 3; ok 'Codex is still at work' ai-dev-review --busy; ok 'status says so' grep -q '^Codex still runs' <(ai-dev-status)
orphan=$base; base=$R/20260102-000096-after-r1; echo x >"$base.request.md"; rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; is 'no second review beside it' "$rc" 75
while ai-dev-review --busy; do sleep 0.3; done; rc=0; echo good >/tmp/codex-mode; ai-dev-review "$base" 2>/dev/null || rc=$?; is 'after it has ended there may be one' "$rc" 0

go slow & sleep 1.5
second=$R/20260102-000099-second-r1; echo x >"$second.request.md"; rc=0; ai-dev-review "$second" 2>/dev/null || rc=$?
is 'second review at the same time is refused' "$rc" 75; ok 'and leaves no files' [ ! -e "$second.err" ]
ok 'status shows the running review' grep -q 'RUNNING: .*-t' <(ai-dev-status)
ok 'session start says so' grep -qE -- '-r1: running$' <(/usr/local/libexec/ai-dev/session-start)
wait
rm "$second.request.md"

echo hang >/tmp/codex-mode; base=$R/20260102-000098-killed-r1; echo x >"$base.request.md"
setsid ai-dev-review "$base" 2>/dev/null & sleep 1.5; kill -9 "$(pgrep -o -f 'ai-dev-review /tmp')"; sleep 0.3
echo x >"$second.request.md"; rc=0; ai-dev-review "$second" 2>/dev/null || rc=$?
is 'caller killed, Codex still running: no second review' "$rc" 75
sleep 0.2; is 'cut off: the record' "$(q .state)" running; ok 'no result' no result
is 'cut off: state' "$(ai-dev-review --state "$base")" cut-off
ok 'cut off: status' grep -q 'killed-r1: cut off, NOT REVIEWED' <(ai-dev-status)
ok 'cut off: session start' grep -q 'killed-r1: cut-off' <(/usr/local/libexec/ai-dev/session-start)
while ai-dev-review --busy; do sleep 0.3; done; rm -f "$second.request.md"

# A result of an old review without the exit status, which was written last, is none.
half=$R/20260102-000097-half-r1; echo x >"$half.request.md"; whole pass >"$half.json"; echo x >"$half.err"
is 'old result without exit status: state' "$(ai-dev-review --state "$half")" cut-off
ok 'and no pass in status' grep -q 'half-r1: cut off, NOT REVIEWED' <(ai-dev-status)
mv "$R" "$R.all"; mkdir "$R"; mv "$R.all"/*half* "$R"
ok 'nor in the status line' grep -q 'half-r1: cut off, NOT REVIEWED' <(echo '{}' | /usr/local/libexec/ai-dev/statusline)
# One to six reviews, old ones without statistics: status shows the last five.
rm "$R"/*; for i in 1 2 3 4 5 6; do
    old=$R/20250101-00000$i-old-r$i; echo x >"$old.request.md"; echo 0 >"$old.exit"; whole pass >"$old.json"
    is "status with $i reviews" "$(ai-dev-status | grep -c 'old-r[0-9]: old-passed (no statistics)')" $((i < 5 ? i : 5))
done
# An attempt that lost its request is still shown, and no older pass in its place.
rm "$old.request.md"; echo 3 >"$old.exit"
ok 'status: without the request' grep -q 'old-r6: NOT REVIEWED (exit 3)' <(ai-dev-status); ok 'status line too' grep -q 'old-r6: NOT REVIEWED' <(echo '{}' | /usr/local/libexec/ai-dev/statusline)
is 'every attempt is listed once' "$(ai-dev-review --list | sed 's/.*-//' | tr '\n' ' ')" 'r1 r2 r3 r4 r5 r6 '
echo x >"$old.request.md"; echo 0 >"$old.exit"
becomes() { is "$1" "$(ai-dev-review --state "$old")" "$2"; }
{ whole pass; echo x; } >"$old.json"; becomes 'more than one result is none' failed
whole pass major >"$old.json"; becomes 'an old pass that lists a major finding is none' old-changes_required
echo '{"verdict":"pass","findings":[]}' >"$old.json"; becomes 'an incomplete result is none' failed
whole pass wrong >"$old.json"; becomes 'nor is one with an unknown severity' failed
whole pass >"$old.json"; becomes 'an old pass is history' old-passed; ok 'and no result that counts' no ai-dev-review --result "$old"
echo other >"$old.request.md"; becomes 'whatever its request' old-passed; echo x >"$old.request.md"
whole pass minor >"$old.json"
# The record alone decides, whatever other files say, and all of it must be in order.
echo '{"state":"ended"}' >"$old.run.json"; becomes 'an old result with a new record' failed
run=$(jq -c --arg h "$(sha256sum <"$old.request.md" | cut -c 1-64)" '.findings[].category = "bug" | {state: "ended", exit: 0, review: ., request: $h, request_only: false,
    started: "2026-01-01T00:00:00Z", ended: "2026-01-01T00:01:00Z", content: "0123456789012345678901234567890123456789"}' <(whole pass minor))
echo "$run" >"$old.run.json"; echo 3 >"$old.exit"; becomes 'a whole record' passed
for change in '.state = "x"' 'del(.state)' '.exit = 3' 'del(.exit)' 'del(.review)' '.review.verdict = "x"' 'del(.review.summary)' '.review.findings = null' 'del(.ended)' '.started = "x"' '.content = null' \
    'del(.content)' '.content = "x"' '.request_only = true' 'del(.request_only)' 'del(.request)' '.request = "x"' '.ended = "2025-01-01T00:00:00Z"' '[.]' '., .'; do
    jq "$change" <<<"$run" >"$old.run.json"; ok "a record with $change does not count" no ai-dev-review --result "$old"
    case "$(ai-dev-review --state "$old")" in failed|cut-off) ;; *) ok "nor does its state say so: $change" false ;; esac
done
jq '.review.findings[0].severity = "major"' <<<"$run" >"$old.run.json"; becomes 'a record of a pass with a major finding' changes_required
is 'and so says its result' "$(ai-dev-review --result "$old" | jq -r .verdict)" changes_required
jq '.request_only = true | .content = null' <<<"$run" >"$old.run.json"; becomes 'a record without content, for a request only' passed
echo x >>"$old.request.md"; becomes 'with another request' failed; rm "$old.request.md"; becomes 'without the request' failed; echo x >"$old.request.md"; becomes 'with the request again' passed
rm "$old.run.json"; whole pass >"$old.json"; echo 0 >"$old.exit"
# Attempts without a result are limited, and so are rounds.
echo crash >/tmp/codex-mode; rcs=
for i in 1 2 3 4; do base=$R/20260103-00000$i-limited-r1; echo x >"$base.request.md"; rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; rcs="$rcs$rc "; done
is 'three failed attempts per round' "$rcs" '3 3 3 5 '; ok 'the fourth did not run' [ ! -e "$base.err" ]
echo good >/tmp/codex-mode; rc=0; ai-dev-review --human-approved "$base" 2>/dev/null || rc=$?; is 'unless the human approved it' "$rc" 0
is 'state of a finished review' "$(ai-dev-review --state "$base")" changes_required
again() { base=$R/$1; echo x >"$base.request.md"; rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; }
again 20260103-000007-limited-r1; is 'a round that has a result is not repeated' "$rc" 2
again 20260103-000008-limited-r3; is 'no round is left out' "$rc" 2
again 20260103-000009-limited-r2; is 'the next round' "$rc" 0
echo more >>"$base.request.md"; is 'its request is changed: no result' "$(ai-dev-review --state "$base") $(q .exit)" 'failed 0'
again 20260103-000011-limited-r2; is 'but the round is used up' "$rc" 2; again 20260103-000012-limited-r3; is 'and the next one follows' "$rc" 0
rm "$R"/20260103-000009-limited-r2.request.md; again 20260103-000015-limited-r3; is 'also without the request' "$rc" 2
base=$R/20260103-000005-other-limited-r1; echo x >"$base.request.md"; rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; is 'another target is counted apart' "$rc" 0
for i in 01 02 03 04 05 06 07 08 09 10; do old=$R/20250102-0000$i-many-r${i#0}; echo x >"$old.request.md"; echo 0 >"$old.exit"; whole changes_required >"$old.json"; done
echo x >"$old.json"; again 20260103-000013-many-r10; is 'an invalid tenth result gives no round back' "$rc" 2
base=$R/20260103-000006-many-r11; echo x >"$base.request.md"; rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; is 'no eleventh round' "$rc" 5
rc=0; ai-dev-review --human-approved "$base" 2>/dev/null || rc=$?; is 'not even with approval' "$rc" 5; ok 'and it did not run' [ ! -e "$base.err" ]
echo good >/tmp/codex-mode; base=$R/20260103-000020-unreadable-r1; echo x >"$base.request.md"; chmod 000 "$base.request.md"
rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; is 'a request that cannot be read: exit' "$rc" 3
ended() { is "$1: the record is ended" "$(q '"\(.state) \(.exit) \(.ended != null) \(.model)"')" 'ended 3 true null'; ok 'Codex did not run' no grep -q step "$base.err"
    ok 'status says so' grep -q "$(basename "$base"): NOT REVIEWED (exit 3)" <(ai-dev-status); ok 'and the status line' grep -q "$(basename "$base"): NOT REVIEWED | Codex 5h ?" <(echo '{}' | /usr/local/libexec/ai-dev/statusline); }
ended 'unreadable request'
mkdir sub; git init -q sub; echo x >sub/f; base=$R/20260103-000021-unidentified-r1; echo x >"$base.request.md"
rc=0; ai-dev-review "$base" 2>/dev/null || rc=$?; is 'content that cannot be identified: exit' "$rc" 3; ended 'no content id'; ok 'with the reason' grep -q 'a repository inside' "$base.err"; rm -rf sub
rm -rf "$R"; mv "$R.all" "$R"

for bad in relative "$R/name-r1" "$R/20260102-000001-x" "$R/20260102-000001-x-r0" "$R/../x" "$R/a/b" "$R/"; do rc=0; ai-dev-review "$bad" 2>/dev/null || rc=$?; is "bad name '$bad'" "$rc" 2; done
ok 'the reviewer cannot be given arguments' no sudo -n -u reviewer /usr/local/bin/codex-review x
ok 'the reviewer has only two callers' [ "$(sudo -n -l | grep -c NOPASSWD)" = 2 ]
finish review
