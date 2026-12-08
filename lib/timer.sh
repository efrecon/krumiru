#!/bin/sh

# This implements the lifetime timer of runners: a command run in the
# background after a delay, which marks the runners it stops, so the error of
# their microVM can be told from a failure. Depends on common.sh.
#
# There is a single timer at a time. timer_start, timer_cancel and timer_settle
# must run in the main shell, never in $(...) or a pipeline: the timer must be
# a child of the shell that waits for it, or kills it.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# PID of the running timer, if any, see timer_start.
KRUMIRU_TIMER_PID=
# Directory where timers mark the runners they stop, see timer_init.
KRUMIRU_TIMER_DIR=

# Create the directory where timers mark the runners they stop. Not in the
# isolation environment: it is shared with the microVMs. Call once the EXIT
# trap removes it, see timer_cleanup.
timer_init() {
  if [ -z "$KRUMIRU_TIMER_DIR" ]; then
    KRUMIRU_TIMER_DIR=$(mktemp -d)
  fi
}

# Sleep for the seconds passed as the first argument, then run the command
# passed as the remaining arguments. Run in the background by timer_start.
_timer_run() {
  sleep "$1"
  shift
  "$@"
}

# Run the command passed as the second and next arguments after the number of
# seconds passed as the first, in the background. Cancel any previous timer
# first.
timer_start() {
  timer_cancel
  _timer_delay=$1
  shift
  _timer_run "$_timer_delay" "$@" &
  KRUMIRU_TIMER_PID=$!
  unset _timer_delay
}

# Mark the runner which identifier is passed as an argument as being stopped by
# the timer, see timer_settle. Called by the command of the timer, before it
# stops the runner. Fail without a directory of marks, see timer_init.
timer_mark() {
  [ -n "$KRUMIRU_TIMER_DIR" ] || return 1
  true > "${KRUMIRU_TIMER_DIR}/$1"
}

# Cancel the timer, if any. kill_background only signals it while it is a child
# of this shell: it might have ended long ago, e.g. after requesting the end of
# a busy runner, and its PID been reused.
timer_cancel() {
  if [ -n "$KRUMIRU_TIMER_PID" ]; then
    kill_background "$KRUMIRU_TIMER_PID"
    KRUMIRU_TIMER_PID=
  fi
}

# Return the final status of the runner which identifier is passed as the first
# argument, and which microVM ended with the status passed as the second. A
# microVM stopped by the timer ends with an error, e.g. 143 for podman.
timer_settle() {
  _timer_status=$2
  # Only a marked runner was stopped by the timer, the mark is used once.
  if [ -n "$KRUMIRU_TIMER_DIR" ] && [ -f "${KRUMIRU_TIMER_DIR}/$1" ]; then
    # A mark left behind would turn a later failure of the runner into success.
    if ! rm -f "${KRUMIRU_TIMER_DIR}/$1"; then
      warn "Cannot remove the lifetime mark of runner $1"
      set -- "$_timer_status"
      unset _timer_status
      [ "$1" != 0 ] || set -- 1
      return "$1"
    fi
    _timer_wait=0
    # The timer might still be stopping the microVM: its status says if it did.
    if [ -n "$KRUMIRU_TIMER_PID" ]; then
      wait "$KRUMIRU_TIMER_PID" || _timer_wait=$?
      KRUMIRU_TIMER_PID=
    fi
    # The timer failed to stop the runner: a failure of the runner.
    if [ "$_timer_wait" != 0 ]; then
      warn "Could not stop runner $1 at the end of its lifetime, status: $_timer_wait"
      # The error of the microVM takes precedence over the one of the timer.
      if [ "$_timer_status" = 0 ]; then _timer_status=$_timer_wait; fi
    # The timer stopped the runner: the error of its microVM is expected.
    elif [ "$_timer_status" != 0 ]; then
      debug "Runner $1 stopped at the end of its lifetime, status: $_timer_status"
      _timer_status=0
    fi
    unset _timer_wait
  fi
  set -- "$_timer_status"
  unset _timer_status
  return "$1"
}

# Cancel the timer, if any, and remove the directory of marks.
timer_cleanup() {
  timer_cancel
  if [ -n "$KRUMIRU_TIMER_DIR" ]; then
    rm -rf "$KRUMIRU_TIMER_DIR"
    KRUMIRU_TIMER_DIR=
  fi
}
