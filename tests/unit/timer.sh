#!/bin/sh

# Unit tests for lib/timer.sh, the lifetime timer of runners. Sourced by
# tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common timer; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

# Count the processes which command line is exactly the one passed as an
# argument.
count_processes() {
  _procs=$(ps -A -o args)
  printf %s\\n "$_procs" | grep -cxF -- "$1" || true
}

# Append the arguments, as a line, to $TEST_TMP/fired.
record() {
  printf %s\\n "$*" >> "$TEST_TMP/fired"
}

# Mark the runner passed as an argument, then exit with the status passed as
# the second argument: a command of the timer that stops the runner.
mark_and_exit() {
  timer_mark "$1"
  return "$2"
}

# Mark the runner passed as an argument, then take some time to stop it.
mark_and_linger() {
  timer_mark "$1"
  sleep 1
  record "stopped $1"
}

# Wait for the file passed as an argument to exist, at most 5 seconds.
wait_for_file() {
  _ticks=50
  until [ -f "$1" ]; do
    _ticks=$((_ticks-1)); [ "$_ticks" -gt 0 ] || fail "$1 never appeared"; sleep 0.1
  done
}

# Put a sleep first in the PATH: it records a delay of 61 seconds, only used
# here, then waits for $TEST_TMP/release instead, so the timer cannot fire before
# the test releases it. Other delays are real. Not a function: the timer must
# run sleep as it does outside the tests.
use_held_sleep() {
  SLEEP_REAL=$(command -v sleep)
  export SLEEP_REAL
  mkdir -p "$TEST_TMP/bin"
  cat > "$TEST_TMP/bin/sleep" <<'EOS'
#!/bin/sh
if [ "$1" = 61 ]; then
  printf '%s\n' "$1" > "$TEST_TMP/delay.tmp"
  mv -f "$TEST_TMP/delay.tmp" "$TEST_TMP/delay"
  until [ -f "$TEST_TMP/release" ]; do "$SLEEP_REAL" 0.05; done
else
  exec "$SLEEP_REAL" "$@"
fi
EOS
  chmod +x "$TEST_TMP/bin/sleep"
  PATH="$TEST_TMP/bin:$PATH"
}

test_timer_runs_command_after_delay() {
  use_held_sleep
  timer_start 61 record fired r1 "with  spaces"
  wait_for_file "$TEST_TMP/delay"
  assert_eq 61 "$(cat "$TEST_TMP/delay")" "requested delay"
  assert_no_file "$TEST_TMP/fired" "not before the delay"
  touch "$TEST_TMP/release"
  # The file exists before the command has written to it: wait for its end.
  wait "$KRUMIRU_TIMER_PID" || fail "timer failed"
  assert_eq "fired r1 with  spaces" "$(cat "$TEST_TMP/fired")"
}

# A cancelled timer neither runs its command, nor leaves its sleep behind. 63 is
# only used here.
test_timer_cancel_before_delay() {
  timer_start 63 record fired
  timer_cancel
  sleep 0.2
  assert_eq 0 "$(count_processes 'sleep 63')" "sleep of the cancelled timer"
  assert_eq "" "$KRUMIRU_TIMER_PID"
  assert_no_file "$TEST_TMP/fired"
}

# Starting a timer cancels the previous one. 64 is only used here.
test_timer_start_replaces_previous_timer() {
  timer_start 64 record first
  timer_start 0.2 record second
  sleep 0.2
  assert_eq 0 "$(count_processes 'sleep 64')" "sleep of the previous timer"
  wait "$KRUMIRU_TIMER_PID" || fail "timer failed"
  assert_eq "second" "$(cat "$TEST_TMP/fired")"
  timer_cancel
}

test_timer_cancel_without_timer() {
  assert_succeeds timer_cancel
}

test_timer_mark_without_init_fails() {
  status=0
  timer_mark r1 || status=$?
  assert_eq 1 "$status"
}

test_timer_settle_without_init_keeps_status() {
  timer_settle r1 0 || fail "status 0 should be kept"
  status=0
  timer_settle r1 143 || status=$?
  assert_eq 143 "$status"
}

test_timer_settle_cleans_up() {
  timer_init
  timer_mark r1
  timer_settle r1 143 || fail "error of a stopped runner should be ignored"
  assert_eq "" "$(set | grep '^_timer_[a-z_]*=' || true)" "variables of timer_settle"
  timer_cleanup
}

test_timer_settle_without_mark_keeps_status() {
  timer_init
  timer_settle r1 0 || fail "status 0 should be kept"
  status=0
  timer_settle r1 143 || status=$?
  assert_eq 143 "$status"
  timer_cleanup
}

# The error of a microVM stopped by a timer that succeeded is ignored, once.
test_timer_settle_ignores_error_of_stopped_runner() {
  timer_init
  timer_start 0 mark_and_exit r1 0
  wait_for_file "$KRUMIRU_TIMER_DIR/r1"
  timer_settle r1 143 || fail "error of a stopped runner should be ignored"
  assert_no_file "$KRUMIRU_TIMER_DIR/r1" "mark consumed"
  assert_eq "" "$KRUMIRU_TIMER_PID"
  status=0
  timer_settle r1 143 || status=$?
  assert_eq 143 "$status" "mark used once"
  timer_cleanup
}

# A timer that failed to stop the runner is a failure, which the error of the
# microVM takes precedence over.
test_timer_settle_reports_failure_of_timer() {
  timer_init
  timer_start 0 mark_and_exit r1 125
  wait_for_file "$KRUMIRU_TIMER_DIR/r1"
  status=0
  timer_settle r1 0 2>"$TEST_TMP/err" || status=$?
  assert_eq 125 "$status"
  assert_contains "$TEST_TMP/err" "Could not stop runner r1 at the end of its lifetime, status: 125"

  timer_start 0 mark_and_exit r2 125
  wait_for_file "$KRUMIRU_TIMER_DIR/r2"
  status=0
  timer_settle r2 143 2>/dev/null || status=$?
  assert_eq 143 "$status"
  timer_cleanup
}

# The timer might still be stopping the runner: settling waits for it.
test_timer_settle_waits_for_timer() {
  timer_init
  timer_start 0 mark_and_linger r1
  wait_for_file "$KRUMIRU_TIMER_DIR/r1"
  timer_settle r1 143 || fail "error of a stopped runner should be ignored"
  assert_eq "stopped r1" "$(cat "$TEST_TMP/fired")" "timer ended before settling"
  timer_cleanup
}

# A mark that cannot be removed fails settling, even for a microVM that succeeded.
test_timer_settle_fails_on_stuck_mark() {
  [ "$(id -u)" != 0 ] || return 0 # root ignores the permissions of the directory
  timer_init
  timer_mark r1
  chmod a-w "$KRUMIRU_TIMER_DIR"
  status=0
  timer_settle r1 0 2>"$TEST_TMP/err" || status=$?
  chmod u+w "$KRUMIRU_TIMER_DIR"
  assert_eq 1 "$status"
  assert_contains "$TEST_TMP/err" "Cannot remove the lifetime mark of runner r1"
  assert_eq "" "$(set | grep '^_timer_[a-z_]*=' || true)" "variables of timer_settle"
  timer_cleanup
}

# 65 is only used here.
test_timer_cleanup_removes_directory_and_timer() {
  timer_init
  dir=$KRUMIRU_TIMER_DIR
  [ -d "$dir" ] || fail "directory not created"
  timer_start 65 record fired
  timer_cleanup
  sleep 0.2
  [ ! -e "$dir" ] || fail "directory left behind: $dir"
  assert_eq "" "$KRUMIRU_TIMER_DIR"
  assert_eq 0 "$(count_processes 'sleep 65')" "sleep of the timer"
}

test_timer_init_keeps_directory() {
  timer_init
  dir=$KRUMIRU_TIMER_DIR
  timer_init
  assert_eq "$dir" "$KRUMIRU_TIMER_DIR"
  timer_cleanup
}
