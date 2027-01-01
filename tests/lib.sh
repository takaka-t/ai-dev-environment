# Shared by the suites. ok <text> <command...>: the command must succeed.
checks=0 failed=0
ok() { local text=$1; shift; checks=$((checks + 1)); if "$@" >/tmp/ok.out 2>&1; then :; else failed=$((failed + 1)); echo "FAIL $text"; head -n 5 /tmp/ok.out | sed 's/^/     /'; fi; }
is() { ok "$1: '$2', expected '$3'" [ "$2" = "$3" ]; }
no() { ! "$@"; }
finish() { echo "$1: $checks checks, $failed failed"; [ "$failed" -eq 0 ]; }
