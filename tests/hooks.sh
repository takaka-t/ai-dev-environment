# The activity hook and the status line, called the way Claude Code calls them.
. /tests/lib.sh
export AI_DEV_STATE_DIR=/tmp/state AI_DEV_RUN_DIR=/tmp/run AI_DEV_WAIT_UNIT=1
mkdir -p $AI_DEV_STATE_DIR/reviews; cd /tmp
H=/usr/local/libexec/ai-dev/activity; log=$AI_DEV_STATE_DIR/activity.jsonl
hook() { printf '%s' "$1" | $H ${2:-}; }
state() { echo "$1" >$AI_DEV_STATE_DIR/run-state; }
fail='{"hook_event_name":"StopFailure","error":"server_error","session_id":"s1","last_assistant_message":"PRIVATE-TEXT"}'
# A web server on another port each time stands for the API: down until "up" is called.
# An error in the same hundredth of a second as the event before it starts no wait: hence the short sleep.
port=8100
new() { port=$((port + 1)); export ANTHROPIC_BASE_URL=http://127.0.0.1:$port; hook '{"hook_event_name":"UserPromptSubmit","prompt":"PRIVATE-TEXT"}' >/dev/null; hook '{"hook_event_name":"Stop"}'; sleep 0.05; }
up() { node -e 'require("http").createServer((q,r)=>r.writeHead(404).end()).listen(+process.argv[1],"127.0.0.1")' $port & servers="${servers:-} $!"; sleep 0.4; }
set_wakes() { local b a w; read -r b a w </tmp/run/last; echo "$b $a $1" >/tmp/run/last; }
wakes() { cut -d ' ' -f 3 /tmp/run/last; }
# waits <seconds>: runs the resume hook that long; sets rc (124: still waiting)
resume() { rc=0; printf '%s' "${2:-$fail}" | timeout "$1" $H resume 2>/tmp/wake || rc=$?; }

new; up; state working; resume 5; is 'connection back, working: wakes' "$rc" 2; ok 'with instructions' grep -q 'repeat nothing' /tmp/wake
for s in awaiting-approval awaiting-acceptance on-hold stopped 'working on it' ''; do
    new; up; state "$s"; resume 5; is "run-state '$s': no wake" "$rc" 0
done
new; up; rm $AI_DEV_STATE_DIR/run-state; resume 5; is 'no run-state: no wake' "$rc" 0
new; state working; resume 3; is 'connection still down: keeps waiting' "$rc" 124
for event in UserPromptSubmit Interrupt SessionEnd Stop SessionStart; do
    new; state working; ( sleep 1.5; hook "{\"hook_event_name\":\"$event\"}" ) & resume 6; is "$event during the wait cancels it" "$rc" 0
done
new; state working; ( sleep 1.5; state on-hold; up ) & resume 6; is 'put on hold during the wait: no wake' "$rc" 0
new; up; state working; resume 5 '{"hook_event_name":"StopFailure","error":"server_error","agent_id":"a1"}'; is "a Worker's error: no wake" "$rc" 0
new; up; state working
set_wakes 4; ( sleep 1; echo ) & resume 2; is 'later attempts wait longer' "$rc" 124
set_wakes 5; resume 5; is 'after five wakes in a row: stops' "$rc" 0
new; state working; ( resume 6; echo "$rc" >/tmp/first ) & first=$!; sleep 0.5; up; resume 5; wait $first
is 'two waits at a time: only the later one wakes' "$(cat /tmp/first) $rc" '0 2'; is 'counted once' "$(wakes)" 1
# late <seconds> <input> [resume]: a hook that starts now, but whose input comes late.
late() { ( sleep "$1"; printf '%s' "$2" ) | timeout 8 $H ${3:-} >/dev/null 2>&1; }
begun() { until pgrep -f '^/bin/bash /usr/local/libexec/ai-dev/activity'"${1:-}"'$' >/dev/null; do sleep 0.02; done; sleep 0.05; }     # the late hook runs
event() { echo "{\"hook_event_name\":\"$1\"}"; }
for e in UserPromptSubmit Interrupt Stop; do
    new; up; state working; rc=0; late 1 "$fail" resume & late=$!; begun ' resume'; hook "$(event $e)" >/dev/null
    wait $late || rc=$?; ok "$e before the wait has begun: no wake" [ "$rc" -ne 2 ]
done
# The newest event counts, in whatever order the hooks get to work.
new; state working; echo "$(cat /proc/sys/kernel/random/boot_id) 99999999999 0" >/tmp/run/last; up; resume 5; is 'a newer event is noted already: no wake' "$rc" 0; rm /tmp/run/last
new; up; state working; late 1 "$(event Stop)" & old=$!; begun; hook "$(event Interrupt)"; last=$(cat /tmp/run/last); wait $old
is 'a late older event does not replace a newer one' "$(cat /tmp/run/last)" "$last"
new; state working; late 1 "$(event Stop)" & begun; ( sleep 1.5; up ) & resume 6; is 'nor does it end a later wait' "$rc" 2
new; state working; set_wakes 2; ( sleep 0.5; for e in SessionStart UserPromptSubmit Stop; do hook "{\"hook_event_name\":\"$e\",\"agent_id\":\"a1\"}"; done; up ) & resume 6; is "a Worker's events do not end the wait" "$rc $(wakes)" '2 3'
is 'a Worker gets nothing at a session start' "$(echo '{"agent_id":"a1","source":"compact"}' | /usr/local/libexec/ai-dev/session-start)" ''
ok 'the Manager does' grep -q '^run-state: working' <(echo '{"source":"compact"}' | /usr/local/libexec/ai-dev/session-start)
# Esc while the Manager works stops all that would go on by itself, until the human lets it.
state working; hook "$(event Interrupt)"; is 'an interruption is a state' "$(cat $AI_DEV_STATE_DIR/run-state)" interrupted
rc=0; hook '{"hook_event_name":"UserPromptSubmit","prompt":"[scheduled] Only if"}' >/dev/null 2>&1 || rc=$?; is 'then no scheduled prompt goes on' "$rc" 2
ok 'other messages remind of it' grep -q '^run-state is interrupted, not' <(hook '{"hook_event_name":"UserPromptSubmit","prompt":"x"}')
state on-hold; hook "$(event Interrupt)"; is 'other states stay' "$(cat $AI_DEV_STATE_DIR/run-state)" on-hold
state working; chmod 444 $AI_DEV_STATE_DIR/run-state; hook "$(event Interrupt)"; ok 'if it cannot be written: unknown' [ ! -e $AI_DEV_STATE_DIR/run-state ]
new; set_wakes 3; last=$(cat /tmp/run/last); rm /tmp/run/lock; mkdir /tmp/run/lock; hook "$(event Stop)"; is 'without the lock nothing is noted' "$(cat /tmp/run/last)" "$last"; rmdir /tmp/run/lock
echo x >/tmp/run/last; hook "$(event UserPromptSubmit)" >/dev/null; is 'after an unreadable note: no more wakes' "$(wakes)" 5; hook "$(event Stop)"; is 'until a turn has ended well' "$(wakes)" 0
echo "00000000-0000-0000-0000-000000000000 99999999999 5" >/tmp/run/last; hook "$(event UserPromptSubmit)" >/dev/null; is 'a note from before the computer was restarted does not count' "$(wakes)" 0
# What cannot be read, written or locked never wakes, and an event still ends the wait.
new; up; state working; echo x >/tmp/run/last; resume 5; is 'unreadable note: no wake' "$rc" 0
new; up; state working; rm /tmp/run/last; resume 5; is 'no note: no wake' "$rc" 0
new; state working; ( sleep 1.5; chmod 444 /tmp/run/last; up ) & resume 6; is 'the wake cannot be counted: no wake' "$rc" 0; chmod 644 /tmp/run/last
new; state working; ( sleep 0.5; chmod 444 /tmp/run/last; hook "$(event Interrupt)"; chmod 644 /tmp/run/last; up ) & resume 6; is 'an event that cannot be noted ends the wait' "$rc" 0
new; state working; ( sleep 0.5; rm /tmp/run/lock; mkdir /tmp/run/lock; hook "$(event Interrupt)"; rmdir /tmp/run/lock; up ) & resume 6; is 'nor one without the lock' "$rc" 0
new; state working; ( sleep 1.5; rm /tmp/run/lock; mkdir /tmp/run/lock; up ) & resume 6; is 'no lock: no wake' "$rc" 0; rmdir /tmp/run/lock
new; state working; resume 6 & w=$!; sleep 0.5; hook "$(event Interrupt)"; wait $w; ok 'nothing is left of an ended wait' no pgrep -x 'sleep|curl' --parent 1
prompt='{"hook_event_name":"UserPromptSubmit","prompt":"PRIVATE-TEXT"}'
state working; is 'working: nothing is added to a prompt' "$(hook "$prompt")" ''
for s in awaiting-approval awaiting-acceptance on-hold stopped; do state $s; ok "$s: every prompt reminds of it" grep -q "^run-state is $s, not" <(hook "$prompt"); done
own='{"hook_event_name":"UserPromptSubmit","prompt":"Your claude.ai usage limit has reset. Continue the task you were working on when the limit was reached; do not repeat work that is already complete."}'
later='{"hook_event_name":"UserPromptSubmit","prompt":"[scheduled] Only if"}'
for s in awaiting-approval awaiting-acceptance on-hold stopped nonsense; do for p in "$own" "$later"; do
    state $s; rc=0; hook "$p" >/dev/null 2>&1 || rc=$?; is "$s: '$(jq -r '.prompt[0:12]' <<<"$p")' is blocked" "$rc" 2
done; done
state working; for p in "$own" "$later"; do rc=0; hook "$p" >/tmp/out 2>&1 || rc=$?; is 'working: goes on' "$rc$(cat /tmp/out)" 0; done
state 'x$(id)'; ok 'unknown state: the same' grep -q '^run-state is unknown, not' <(hook "$prompt")
ok 'a session start does not permit work either' grep -q 'run-state: unknown. Do not go on' <(/usr/local/libexec/ai-dev/session-start)
new; hook '{"hook_event_name":"Stop"}'; is 'a turn that ends well resets the count' "$(wakes)" 0
is 'a prompt alone does not' "$(set_wakes 3; hook '{"hook_event_name":"UserPromptSubmit"}' >/dev/null; wakes)" 3

: >$log
hook '{"hook_event_name":"SubagentStart","agent_id":"a1","agent_type":"worker","prompt":"PRIVATE-TEXT"}'
hook '{"hook_event_name":"SubagentStart","agent_id":"a2","agent_type":"worker"}'
hook '{"hook_event_name":"SubagentStop","agent_id":"a1","agent_type":"worker","last_assistant_message":"PRIVATE-TEXT"}'
hook "$fail"; hook '{"hook_event_name":"SubagentStart","agent_id":"x\u001b[31m\n$(id)","agent_type":"w"}'; hook 'not json'; hook ''
hook '{"hook_event_name":"SubagentStop","agent_id":"helper","agent_type":""}'     # Claude Code's own
hook '{"hook_event_name":"SessionStart","source":"compact","agent_id":"a2","agent_type":"worker"}'     # its conversation was compacted
is 'one line per event' "$(wc -l <$log)" 5
ok 'every line is valid' jq -e . $log
ok 'no text of the conversation is kept' no grep -rq PRIVATE $AI_DEV_STATE_DIR /tmp/run
ai-dev-status >/tmp/status; ok 'status: no Manager, so no running Worker' grep -q '^a2 worker: started at 2.*, ended with the session' /tmp/status
cp "$(command -v sleep)" /tmp/claude; /tmp/claude 100 & servers="$servers $!"; sleep 0.2; ai-dev-status >/tmp/status
ok 'status: finished Worker' grep -q '^a1 worker: stopped at 2' /tmp/status
ok 'status: running Worker' grep -q '^a2 worker: running since 2' /tmp/status
ok 'status: last API error' grep -q 'last API error: .*server_error' /tmp/status
ok 'status: no control characters' no grep -qP '[\x00-\x08\x0b-\x1f\x7f]' /tmp/status
ok 'status: unknown limits' grep -q '^Claude: unknown' /tmp/status

P=/usr/local/libexec/ai-dev/printable
is 'control characters are taken out, text stays' "$(printf 'a\033[1m\302\233b\302\001\2352c\302\302\233\233\2333\377d\303\251\343\201\202\tx\r\n' | $P)" $'a[1mb2c3d\303\251\343\201\202\tx'
is 'nor anything that is not UTF-8' "$(printf 'a\364\220\200\200b\370\210\200\200\200c\355\240\200d\300\233e\360\237\230\200' | $P)" $'abcde\360\237\230\200'
printf 'red \302\233 \033[31m \302\235 end\n' >$AI_DEV_STATE_DIR/progress.md; ok 'status: none of progress.md' grep -q '^red  \[31m  end$' <(ai-dev-status); rm $AI_DEV_STATE_DIR/progress.md
L=/usr/local/libexec/ai-dev/statusline
is 'status line: none either' "$(printf '{"model":{"id":"m\302\2331"}}' | $L | head -1)" 'm1/? | Claude 5h ?, week ?'
full='{"model":{"id":"m1"},"effort":{"level":"high"},"rate_limits":{"five_hour":{"used_percentage":41.6,"resets_at":1798483524},"seven_day":{"used_percentage":5}}}'
is 'status line' "$(printf '%s' "$full" | $L | head -1)" 'm1/high | Claude 5h 42% (until 12-28 18:45Z), week 5%'
new; state working; resume 3 & waiter=$!; sleep 1.5; ok 'status line: shows the wait' grep -q '^CONNECTION LOST' <(printf '%s' "$full" | $L); wait $waiter
ok 'status line: and its end' no grep -q '^CONNECTION LOST' <(printf '%s' "$full" | $L)
is 'status line, nothing known' "$(echo '{}' | $L | head -1)" '?/? | Claude 5h ?, week ?'
is 'status line, no JSON' "$(echo x | $L | head -1)" '?'
ok 'the last known limits stay, with their time' grep -q '^Claude, reported 2' <(ai-dev-status)
old=$AI_DEV_STATE_DIR/reviews/20260101-000000-x-r1; echo x >$old.request.md; is 'status line: only requested' "$(echo '{}' | $L | tail -1)" 'Review 20260101-000000-x-r1: requested, not run'
echo '{"state":"running","started":"2026-01-01T00:00:00Z"}' >$old.run.json
is 'status line: a review that was cut off' "$(printf '%s' "$full" | $L | tail -1)" 'Review 20260101-000000-x-r1: cut off, NOT REVIEWED'
later=$AI_DEV_STATE_DIR/reviews/20260102-000000-later-r1; echo x >$later.request.md
bash -c 'echo "{\"state\":\"running\",\"pid\":$$,\"started\":\"2026-01-01T00:00:00Z\"}" >"$0.run.json"; sleep 3; :' $old & sleep 0.3
ok 'status line: a running review comes before a later request' grep -q '^Review 20260101-000000-x-r1: RUNNING' <(echo '{}' | $L); wait $!; rm $later.request.md
# It ends between the two questions: the line says one thing.
mkdir -p /tmp/fake; cat >/tmp/fake/ai-dev-review <<'EOF'
#!/bin/bash
case $1 in --list) echo "$B" ;; --state) echo running; echo '{"state":"ended","started":"2026-01-01T00:00:00Z"}' >"$B.run.json" ;; esac
EOF
chmod +x /tmp/fake/ai-dev-review
ok 'status line: a review that is just ending' grep -qE '^Review 20260101-000000-x-r1: RUNNING, started [0-9]+ min ago$' <(echo '{}' | B=$old PATH=/tmp/fake:$PATH $L)
rm $old.run.json; echo 0 >$old.exit; echo '{"verdict":"pass","summary":"","scope_reviewed":"","limitations":"","findings":[],"previous_findings":[]}' >$old.json
is 'status line: a review from before there were records' "$(echo '{}' | $L | tail -1)" 'Review 20260101-000000-x-r1: old-passed (no statistics)'
# A record of the size that the Manager may write, in Japanese, arrives whole; a longer one is cut between characters.
node -e 'console.log("あ".repeat(6990) + "END")' >$AI_DEV_STATE_DIR/progress.md; ok 'progress.md arrives whole' grep -q 'あEND' <(/usr/local/libexec/ai-dev/session-start)
node -e 'console.log("あ".repeat(7100))' >$AI_DEV_STATE_DIR/progress.md; /usr/local/libexec/ai-dev/session-start >/tmp/out
ok 'or is cut, and says so' grep -q 'truncated; read the whole file' /tmp/out; ok 'between characters' iconv -f UTF-8 -t UTF-8 /tmp/out
kill $servers 2>/dev/null
finish hooks
