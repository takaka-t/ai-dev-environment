#!/bin/bash
# Runs inside the dev container (installed as ai-dev-status; on the host:
# scripts/claude.sh status). Shows what is going on, from processes, Git, and what
# Claude Code's hooks and Codex recorded, not from what the Manager says. Reads only.
#
#   ai-dev-status           the current state
#   ai-dev-status --log [n] the last n (default 6) briefs to Workers and their
#                           reports, shortened, from the Claude Code conversations
#
# What cannot be determined is shown as "unknown".
set -uo pipefail
dir=${AI_DEV_STATE_DIR:-/home/node/.ai-dev-state}
run=${AI_DEV_RUN_DIR:-/tmp/ai-dev-run}
conversations=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects
shopt -s nullglob

# Names and texts from the agents must not control the terminal.
printable() { /usr/local/libexec/ai-dev/printable; }

show_log() {
    local n=$1 files=("$conversations"/*/*.jsonl)
    [ ${#files[@]} -gt 0 ] || { echo "no conversation yet"; return; }
    # The conversation format is not a documented interface; what is not found is left out.
    jq -nRr --argjson n "$n" '
        def short: gsub("\\s+"; " ") | if length > 600 then .[0:600] + " [...]" else . end;
        [inputs | fromjson? | objects | . as $l
         | (select(.type == "assistant") | .message.content[]? | objects | select(.type == "tool_use")
            | if .name == "Agent" then {what: "Manager -> Worker: \(.input.description // "")", text: .input.prompt}
              elif .name == "SendMessage" then {what: "Manager -> Worker \(.input.to // "")", text: .input.message}
              else empty end),
           (select(.type == "user" and .origin.kind? == "peer" and .origin.handback? == true)
            | {what: "Worker \(.origin.from // "") -> Manager", text: .origin.handbackReportText})
         | select(.text | type == "string") | . + {at: ($l.timestamp // "unknown")}]
        | unique_by([.at, .what]) | sort_by(.at) | .[-$n:][]
        | "\(.at[0:19]) \(.what)\n    \(.text | short)\n"' "${files[@]}" 2>/dev/null
}

age() { jq -rn --arg t "$1" '((now - ($t | fromdate)) / 60 | floor) as $m | if $m < 120 then "\($m) min" else "\($m / 60 | floor) h" end' 2>/dev/null || echo unknown; }

show_status() {
    local state name file f started
    echo "== Manager"
    if pgrep -x claude >/dev/null; then echo "session: running"; else echo "session: not running"; fi
    state=$(head -c 64 "$dir/run-state" 2>/dev/null)
    case "$state" in
        interrupted) echo "work state: interrupted by you; tell the Manager how to go on" ;;
        working|awaiting-approval|awaiting-acceptance|on-hold|stopped) echo "work state, as set by the Manager: $state" ;;
        *) echo "work state, as set by the Manager: unknown" ;;
    esac
    if [ -s "$dir/activity.jsonl" ]; then
        jq -nRr '[inputs | fromjson? | objects] | (last(.[] | select(.event == "api-error")) // empty)
            | "last API error: \(.at) (\(.error // "unknown"))"' "$dir/activity.jsonl"
    fi

    echo; echo "== Workers (since the session started)"
    if [ -s "$dir/activity.jsonl" ]; then
        jq -nRr --arg alive "$(pgrep -x claude >/dev/null && echo yes || echo no)" '[inputs | fromjson? | objects] as $all
            | ([$all | to_entries[] | select(.value.event == "session-start" and .value.source != "compact") | .key] | last // 0) as $from
            | ($alive == "no" or any($all[$from:][]; .event == "session-end")) as $over
            | [$all[$from:][] | select(.agent and (.type // "") != "" and (.event | IN("worker-start", "worker-stop")))] | group_by(.agent)
            | if length == 0 then "none" else (.[] | last as $l | "\($l.agent) \($l.type // ""): "
                + (if $l.event == "worker-start" then (if $over then "started at \($l.at), ended with the session" else "running since \($l.at)" end) else "stopped at \($l.at)" end)) end' "$dir/activity.jsonl"
    else
        echo "nothing recorded"
    fi

    echo; echo "== Reviewer"
    local runs=("$dir"/reviews/*.run.json) all
    mapfile -t all < <(ai-dev-review --list)
    local codex=0 active= i
    for i in 1 2; do        # twice: a review may end, or begin, between the two questions
        codex=0; ! ai-dev-review --busy || codex=1
        while read -r f; do     # those cut off say "running" too, so each is asked for
            [ "$(ai-dev-review --state "${f%.run.json}")" != running ] || active=${f%.run.json}
        done < <([ ${#runs[@]} -eq 0 ] || grep -lE '"state": *"running"' "$dir"/reviews/*.run.json)
        [ -z "$active" ] && [ "$codex" -eq 1 ] || break
        sleep 0.5
    done
    [ ${#all[@]} -gt 0 ] || echo "no review yet"
    if [ -n "$active" ]; then
        started=$(jq -r .started "$active.run.json" 2>/dev/null)
        echo "RUNNING: $(basename "$active"), for $(age "$started")"
        [ ! -s "$active.err" ] || echo "  last progress: $(tail -n 1 "$active.err" | cut -c 1-120)"
    elif [ "$codex" -eq 1 ]; then
        echo "Codex still runs for a review whose caller has ended; its result is lost"
    else
        echo "not running"
    fi
    for file in "${all[@]:$((${#all[@]} > 5 ? ${#all[@]} - 5 : 0))}"; do
        name=$(basename "$file")
        state=$(ai-dev-review --state "$file")
        case "$state" in
            running) continue ;;
            not-run) echo "$name: requested, not run"; continue ;;
            cut-off) echo "$name: cut off, NOT REVIEWED"; continue ;;
            failed) state="NOT REVIEWED (exit $(if [ -e "$file.run.json" ]; then jq -r .exit "$file.run.json"; else head -c 4 "$file.exit"; fi 2>/dev/null))" ;;
        esac
        if [ -s "$file.run.json" ]; then
            jq -r --arg n "$name" --arg state "$state" '
                def v: if . == null then "unknown" else . end;
                "\($n): \($state)" + (if .usage_limit then ", usage limit of Codex, resets \(if .usage_limit.resets_at then .usage_limit.resets_at | todate else "unknown" end)" else "" end)
                + (if .review then .review.findings as $f | ", " + ([("critical", "major", "minor", "nit") as $s | "\($s) \([$f[] | select(.severity == $s)] | length)"] | join(", ")) else "" end)
                + "\n    \(.started) to \(.ended) (\(((.ended | fromdate) - (.started | fromdate)) / 60 * 10 | round / 10) min)"
                + ", model \(.model | v), effort \(.effort | v)"
                + "\n    tokens: input \(.tokens.input | v) (cached \(.tokens.cached_input | v)), output \(.tokens.output | v)"
                + (if .limits.five_hours then "; 5-hour limit, last seen \(.limits.observed | v): \(.limits.five_hours.used_percent | v)% used"
                    + (if .limits.five_hours.used_percent_first then ", \(.limits.five_hours.used_percent_first)% when first seen" else "" end) else "" end)' \
                "$file.run.json" 2>/dev/null || echo "$name: $state (statistics unreadable)"
        else
            echo "$name: $state (no statistics)"
        fi
    done

    echo; echo "== Usage limits (each service counts in its own way; do not compare them)"
    if [ -s "$run/claude-limits.json" ]; then
        jq -r 'def w: if . == null then "unknown" else "\(.used_percentage // "unknown")% used, resets \(if .resets_at then .resets_at | todate else "unknown" end)" end;
            "Claude, reported \(.observed):\n  5 hours: \(.limits.five_hour | w)\n  week:    \(.limits.seven_day | w)"' "$run/claude-limits.json"
    else
        echo "Claude: unknown"
    fi
    file=; [ ${#runs[@]} -eq 0 ] || file=$(for f in "${runs[@]}"; do jq -e '.limits' "$f" >/dev/null 2>&1 && echo "$f"; done | tail -n 1)
    if [ -n "$file" ]; then
        jq -r 'def w: if . == null then "unknown" else "\(.used_percent // "unknown")% used, resets \(if .resets_at then .resets_at | todate else "unknown" end)" end;
            "Codex, reported \(.limits.observed // "unknown"):\n  5 hours: \(.limits.five_hours | w)\n  week:    \(.limits.week | w)"
            + (if .limits.has_credits == true then "\n  WARNING: this account holds credits; Codex uses them up once the limit is reached" else "" end)' "$file"
    else
        echo "Codex: unknown"
    fi

    echo; echo "== Repository"
    if name=$(git rev-parse --abbrev-ref HEAD 2>/dev/null); then
        # No "git status": it can run programs that the project's Git settings name.
        echo "branch $name at $(git rev-parse --short HEAD)"
    else
        echo "unknown"
    fi
    echo; echo "== progress.md, written by the Manager (first lines)"
    if [ -s "$dir/progress.md" ]; then head -n 12 "$dir/progress.md" | cut -c 1-300; else echo "none"; fi
}

case "${1:-}" in
    '') [ $# -eq 0 ] || exit 2; show_status | printable ;;
    --log)
        n=${2:-6}; [[ "$n" =~ ^[1-9][0-9]{0,2}$ ]] && [ $# -le 2 ] || { echo "usage: ai-dev-status [--log [n]]" >&2; exit 2; }
        show_log "$n" | printable ;;
    *) echo "usage: ai-dev-status [--log [n]]" >&2; exit 2 ;;
esac
