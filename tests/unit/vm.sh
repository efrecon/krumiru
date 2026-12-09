#!/bin/sh

# Unit tests for lib/vm.sh, the microVM of a runner, against the fake podman in
# tests/fixtures/bin. Sourced by tests/run.sh.

# shellcheck disable=SC2034 # the RUNNER_* variables are read by lib/vm.sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common env microvm timer vm; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

# The settings of runner.sh that the module reads, see lib/vm.sh. No isolation
# environment: tests that need one set RUNNER_ENVIRONMENT.
setup_runner() {
  RUNNER_GITHUB=github.com RUNNER_GROUP=default RUNNER_LOG=2 RUNNER_LABELS=''
  RUNNER_PRINCIPAL=o/r RUNNER_SCOPE=repo RUNNER_SECRET=s3cr3t RUNNER_PAT=pat
  RUNNER_USER=runner RUNNER_POOL='' RUNNER_EPHEMERAL=1 RUNNER_VERBOSE=0
  RUNNER_IMAGE=ghcr.io/o/i:main RUNNER_IMAGE_RUN=ghcr.io/o/i@sha256:d1
  RUNNER_CPUS=2 RUNNER_MEMORY=2048 RUNNER_DNS=1.1.1.1 RUNNER_PREFIX=krumiru
  RUNNER_ENTRYPOINT=/opt/krumiru/bin/entrypoint.sh RUNNER_DIR='' RUNNER_ROOTDIR=/src
  RUNNER_MOUNT='' RUNNER_ENVIRONMENT='' RUNNER_VM_ENVDIR=_environment RUNNER_TERMINATE=''
  RUNNER_LOOP_ID=0 RUNNER_KEEP=2 RUNNER_REFRESH=3600 RUNNER_REPEAT=-1 RUNNER_RUNTIME=''
  microvm_runtime podman
}

# Create the isolation environment, at $TEST_TMP/env.
use_environment() {
  RUNNER_ENVIRONMENT=$TEST_TMP/env
  mkdir -p "$RUNNER_ENVIRONMENT"
}

# Replace microvm_run: record its arguments on one line to $TEST_TMP/args, keep
# a copy of the env file of runner r1, and exit with $STUB_STATUS (default 0).
microvm_run() {
  printf %s\\n "$*" > "$TEST_TMP/args"
  if [ -n "$RUNNER_ENVIRONMENT" ] && [ -f "$RUNNER_ENVIRONMENT/r1.env" ]; then
    cp "$RUNNER_ENVIRONMENT/r1.env" "$TEST_TMP/env.copy"
  fi
  return "${STUB_STATUS:-0}"
}

test_vm_run_passes_options_without_environment() {
  setup_runner
  RUNNER_POOL=large
  RUNNER_VERBOSE=2
  vm_run r1
  assert_contains "$TEST_TMP/args" "-n krumiru-r1 -e /opt/krumiru/bin/entrypoint.sh"
  assert_contains "$TEST_TMP/args" "-- ghcr.io/o/i@sha256:d1 -v -v -P large -e 1 -g github.com"
  assert_contains "$TEST_TMP/args" "-i r1"
  assert_contains "$TEST_TMP/args" "-S s3cr3t -u runner -T pat"
  assert_not_contains "$TEST_TMP/args" "_environment"
}

test_vm_run_writes_environment() {
  setup_runner
  use_environment
  vm_run r1
  assert_contains "$TEST_TMP/args" "-v $TEST_TMP/env:/_environment"
  assert_contains "$TEST_TMP/args" "-- ghcr.io/o/i@sha256:d1 -k /_environment/r1.tkn -E /_environment/r1.env"
  assert_not_contains "$TEST_TMP/args" "s3cr3t" "secrets only in the env file"
  assert_contains "$TEST_TMP/env.copy" "RUNNER_PAT="
  assert_contains "$TEST_TMP/env.copy" "RUNNER_SECRET="
  for excluded in CPUS DIR DNS ENTRYPOINT ENVIRONMENT IMAGE IMAGE_RUN KEEP LOOP_ID MEMORY MOUNT PREFIX \
      REFRESH REPEAT ROOTDIR RUNTIME TERMINATE VM_ENVDIR; do
    assert_not_contains "$TEST_TMP/env.copy" "RUNNER_$excluded=" "RUNNER_$excluded excluded"
  done
}

# JIT runners get their configuration, in place of the PAT.
test_vm_run_passes_jit_config_without_environment() {
  setup_runner
  RUNNER_EPHEMERAL=jit RUNNER_NAME=ubuntu-krun-r1 RUNNER_TOKEN=Y29uZmln
  vm_run r1
  assert_contains "$TEST_TMP/args" " -e jit "
  assert_contains "$TEST_TMP/args" " -n ubuntu-krun-r1 -t Y29uZmln"
  assert_not_contains "$TEST_TMP/args" "-T "
}

test_vm_run_writes_jit_config_to_environment() {
  setup_runner
  use_environment
  RUNNER_EPHEMERAL=jit RUNNER_NAME=ubuntu-krun-r1 RUNNER_TOKEN=Y29uZmln
  RUNNER_DISTRO=ubuntu RUNNER_JIT_ID=42 RUNNER_JIT_GROUP=1 RUNNER_JIT_LABELS=krun
  vm_run r1
  assert_contains "$TEST_TMP/env.copy" "RUNNER_EPHEMERAL='jit'"
  assert_contains "$TEST_TMP/env.copy" "RUNNER_TOKEN='Y29uZmln'"
  assert_contains "$TEST_TMP/env.copy" "RUNNER_NAME='ubuntu-krun-r1'"
  for excluded in PAT DISTRO JIT_ID JIT_GROUP JIT_LABELS; do
    assert_not_contains "$TEST_TMP/env.copy" "RUNNER_$excluded=" "RUNNER_$excluded excluded"
  done
}

test_vm_run_mounts() {
  setup_runner
  RUNNER_DIR=/local
  RUNNER_MOUNT=$(printf '%s\n' /a:/b "" /c:/d:ro)
  vm_run r1
  assert_contains "$TEST_TMP/args" "-v /c:/d:ro -v /a:/b -v /src:/local -c 2"
}

test_vm_run_returns_status_and_cleans_up() {
  setup_runner
  status=0
  STUB_STATUS=3 vm_run r1 || status=$?
  assert_eq 3 "$status"
  assert_eq "" "$KRUMIRU_VM_PID"
  assert_eq "" "$(set | grep '^_vr_' || true)" "variables of vm_run"
}

# The error of a microVM stopped at the end of its lifetime is expected.
test_vm_run_ignores_error_of_expired_runner() {
  setup_runner
  timer_init
  timer_mark r1
  STUB_STATUS=143 vm_run r1 || fail "error of an expired runner should be ignored"
  timer_cleanup
}

test_vm_request_writes_secret_whole() {
  setup_runner
  use_environment
  vm_request "$TEST_TMP/env/r1.trm"
  assert_eq "s3cr3t" "$(cat "$TEST_TMP/env/r1.trm")"
  assert_eq "r1.trm" "$(ls -A "$TEST_TMP/env")" "no temporary file left"
}

test_vm_terminate_requests_termination() {
  setup_runner
  use_environment
  echo fake-token > "$TEST_TMP/env/r1.tkn"
  vm_terminate r1
  assert_eq "s3cr3t" "$(cat "$TEST_TMP/env/r1.trm")"
  assert_contains "$TEST_TMP/podman.log" "wait krumiru-r1"
  assert_no_file "$TEST_TMP/podman.stopped"
}

# Without a token, the entrypoint is not there to read a request.
test_vm_terminate_stops_without_token() {
  setup_runner
  use_environment
  vm_terminate r1
  assert_no_file "$TEST_TMP/env/r1.trm"
  assert_contains "$TEST_TMP/podman.stopped" "krumiru-r1"
}

test_vm_expire_requests_end_once_idle() {
  setup_runner
  use_environment
  vm_expire r1
  assert_eq "s3cr3t" "$(cat "$TEST_TMP/env/r1.xpr")"
  assert_no_file "$TEST_TMP/podman.stopped"
}

test_vm_expire_marks_and_stops_without_environment() {
  setup_runner
  timer_init
  vm_expire r1
  assert_file "$KRUMIRU_TIMER_DIR/r1"
  assert_contains "$TEST_TMP/podman.stopped" "krumiru-r1"
  timer_cleanup
}

# Stopping an unmarked runner would end its loop without a replacement.
test_vm_expire_keeps_runner_without_mark() {
  setup_runner
  status=0
  vm_expire r1 2>"$TEST_TMP/err" || status=$?
  assert_eq 1 "$status"
  assert_contains "$TEST_TMP/err" "Cannot mark runner r1 as stopped at the end of its lifetime, keeping it"
  assert_no_file "$TEST_TMP/podman.stopped"
}

test_vm_delete_removes_environment_and_microvm() {
  setup_runner
  use_environment
  echo "RUNNER_PAT=pat" > "$TEST_TMP/env/r1.env"
  echo "krumiru-r1" > "$TEST_TMP/podman.state"
  vm_delete r1 2>/dev/null
  assert_no_file "$TEST_TMP/env/r1.env"
  assert_not_contains "$TEST_TMP/podman.state" "krumiru-r1"
}

test_vm_delete_skips_missing_microvm() {
  setup_runner
  vm_delete r1
  assert_not_contains "$TEST_TMP/podman.log" "rm -f"
}
