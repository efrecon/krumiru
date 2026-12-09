#!/bin/sh

# Unit tests for lib/jit.sh, against the fake curl in tests/fixtures/curl.
# Sourced by tests/run.sh.

# shellcheck disable=SC2034 # the RUNNER_* variables are read by lib/jit.sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common github jit; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

# The settings of runner.sh that the module reads, and the fake curl. The
# module requires jq: pass the test when it is not installed.
setup_jit() {
  if ! command -v jq >/dev/null 2>&1; then
    printf 'jq not installed, skipping\n' >&2
    exit 0
  fi
  PATH="$TESTS_ROOTDIR/fixtures/curl:$PATH"
  RUNNER_GITHUB=github.com RUNNER_SCOPE=repo RUNNER_PRINCIPAL=o/r
  RUNNER_GROUP=Default RUNNER_PAT=ghp_secret RUNNER_TOKEN=''
  RUNNER_IMAGE=ghcr.io/efrecon/krumiru-runner-ubuntu:latest RUNNER_DISTRO=''
  RUNNER_LABELS='' RUNNER_POOL=''
}

test_jit_init_detects_distribution() {
  setup_jit
  jit_init
  assert_eq ubuntu "$RUNNER_DISTRO"
  RUNNER_DISTRO='' RUNNER_IMAGE=my/krumiru-runner-fedora@sha256:d1
  jit_init
  assert_eq fedora "$RUNNER_DISTRO" "up to the digest"
  RUNNER_DISTRO='' RUNNER_IMAGE=localhost:5000/runner:v1
  jit_init
  assert_eq "" "$RUNNER_DISTRO" "other images"
  RUNNER_DISTRO=debian RUNNER_IMAGE=ghcr.io/efrecon/krumiru-runner-ubuntu:latest
  jit_init
  assert_eq debian "$RUNNER_DISTRO" "set by the user"
}

# The labels config.sh would add, then the same as the entrypoint.
test_jit_init_labels() {
  setup_jit
  RUNNER_POOL=big
  jit_init
  assert_match "$KRUMIRU_JIT_LABELS" '^self-hosted,Linux,(X64|ARM64|ARM),krun,ubuntu,big$'
  RUNNER_LABELS=a,b
  jit_init
  assert_match "$KRUMIRU_JIT_LABELS" '^self-hosted,Linux,(X64|ARM64|ARM),a,b,big$'
}

test_jit_init_resolves_group() {
  setup_jit
  jit_init
  assert_eq 1 "$KRUMIRU_JIT_GROUP" "Default group of repositories"
  RUNNER_SCOPE=org RUNNER_PRINCIPAL=myorg RUNNER_GROUP=big
  jit_init
  assert_eq 7 "$KRUMIRU_JIT_GROUP"
  RUNNER_GROUP=nope
  if jit_init 2>/dev/null; then fail "unknown groups should fail"; fi
}

test_jit_init_warns_about_token() {
  setup_jit
  RUNNER_TOKEN=mytoken
  jit_init 2>"$TEST_TMP/stderr"
  assert_contains "$TEST_TMP/stderr" "RUNNER_TOKEN is replaced"
}

test_jit_register_and_delete() {
  setup_jit
  jit_init
  jit_register 0-abc
  assert_eq ubuntu-krun-0-abc "$RUNNER_NAME"
  assert_eq ZmFrZWppdA== "$RUNNER_TOKEN"
  assert_eq 42 "$KRUMIRU_JIT_ID"
  assert_contains "$TEST_TMP/curl.data" '"work_folder":"/_work/ubuntu-krun-0-abc/work"'
  RUNNER_WORKDIR=/scratch/
  jit_register 0-def
  assert_contains "$TEST_TMP/curl.data" '"work_folder":"/scratch/work"' "as the entrypoint creates it"
  unset RUNNER_WORKDIR
  jit_delete
  assert_eq "" "$KRUMIRU_JIT_ID"
  assert_contains "$TEST_TMP/curl.log" "--request DELETE"
  assert_contains "$TEST_TMP/curl.log" "/repos/o/r/actions/runners/42"
}

test_jit_register_failure() {
  setup_jit
  jit_init
  FAKE_CURL_API_STATUS=403; export FAKE_CURL_API_STATUS
  if jit_register 0-abc 2>/dev/null; then fail "registration should fail"; fi
  assert_eq "" "$KRUMIRU_JIT_ID" "nothing to delete"
}

# Without a registered runner, e.g. when not in jit mode, nothing happens.
test_jit_delete_without_runner() {
  setup_jit
  jit_delete
  assert_no_file "$TEST_TMP/curl.log"
}

# A runner GitHub cannot remove is kept, with a warning: the loop goes on.
test_jit_delete_failure_warns() {
  setup_jit
  KRUMIRU_JIT_ID=42
  FAKE_CURL_API_STATUS=500; export FAKE_CURL_API_STATUS
  jit_delete 2>"$TEST_TMP/stderr"
  assert_contains "$TEST_TMP/stderr" "Cannot remove runner 42 from GitHub"
  assert_eq "" "$KRUMIRU_JIT_ID"
}
