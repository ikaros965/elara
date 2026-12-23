#!/bin/bash
# test-pipefail.sh — why the scripts use `grep -c X >/dev/null` instead of `grep -q X` at the end of a pipe.
# Under `set -o pipefail`, `grep -q` exits at the first match; a producer still writing then dies of SIGPIPE
# (exit 141) and the whole pipeline FAILS although the text matched. `grep -c ... >/dev/null` reads all input,
# so the pipeline's result depends only on whether the text matched (and on the producer's own exit code).
set -uo pipefail
N=${N:-30}; fail=0
producer(){ awk 'BEGIN{print "MATCH-AT-START"; for(i=0;i<200000;i++) print "filler line of output"}'; }   # ~4.4 MB, match on line 1

old_ok=0; new_ok=0
for _ in $(seq 1 "$N"); do
  # shellcheck disable=SC2337  # deliberate: this is the race being demonstrated
  if producer | grep -q MATCH-AT-START; then old_ok=$((old_ok+1)); fi
  if producer | grep -c MATCH-AT-START >/dev/null; then new_ok=$((new_ok+1)); fi
done
echo "large output, match present: grep -q pipeline true $old_ok/$N   grep -c pipeline true $new_ok/$N"
[ "$new_ok" = "$N" ] || { echo "FAIL: grep -c form must always be true"; fail=1; }
[ "$old_ok" -lt "$N" ] && echo "  (the grep -q form failed $((N-old_ok)) times: the race the fix removes)"

# Same truth table as before on small inputs, for each flag combination the scripts use.
t(){ # t <expected 0|1> <input> <grep args...>
  local exp=$1 in=$2; shift 2
  printf '%s\n' "$in" | grep -c "$@" >/dev/null; local got=$?
  [ "$got" = "$exp" ] || { echo "FAIL: input=[$in] args=[$*] expected $exp got $got"; fail=1; }
}
t 0 "active" '^active$';                t 1 "inactive" '^active$'
t 0 "Telegram: running, connected" 'running, connected'; t 1 "Telegram: stopped" 'running, connected'
t 0 "CONNECTED" -i connected;           t 1 "offline" -i connected
t 0 "/dev/zram0 100" -E '^/dev/zram0[[:space:]]+100$'; t 1 "/dev/zram0 50" -E '^/dev/zram0[[:space:]]+100$'
t 0 "x --no-sandbox y" -E -- '(^| )--no-sandbox( |$)'; t 1 "x --no-sandboxed" -E -- '(^| )--no-sandbox( |$)'
# A failing producer still fails the pipeline (unchanged semantics under pipefail):
if { echo "active"; false; } | grep -c '^active$' >/dev/null; then echo "FAIL: producer failure was ignored"; fail=1; fi
[ "$fail" = 0 ] && echo "PASS: test-pipefail" || { echo "FAILED: test-pipefail"; exit 1; }
