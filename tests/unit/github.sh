#!/bin/sh

# Unit tests for lib/github.sh, against the fake curl in tests/fixtures/curl.
# Sourced by tests/run.sh.

# shellcheck disable=SC2034 # the RUNNER_* variables are read by lib/github.sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common github; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

# The settings of runner.sh that the module reads, and the fake curl. The
# module requires jq: pass the test when it is not installed.
setup_github() {
  if ! command -v jq >/dev/null 2>&1; then
    printf 'jq not installed, skipping\n' >&2
    exit 0
  fi
  PATH="$TESTS_ROOTDIR/fixtures/curl:$PATH"
  RUNNER_GITHUB=github.com RUNNER_SCOPE=repo RUNNER_PRINCIPAL=o/r
  RUNNER_GROUP=Default RUNNER_PAT=ghp_secret
}

test_github_api_url() {
  setup_github
  assert_eq "https://api.github.com" "$(github_api_url)"
  RUNNER_GITHUB=ghe.example.com/
  assert_eq "https://ghe.example.com/api/v3" "$(github_api_url)"
}

test_github_base_per_scope() {
  setup_github
  assert_eq "repos/o/r" "$(github_base)"
  RUNNER_SCOPE=org RUNNER_PRINCIPAL=myorg
  assert_eq "orgs/myorg" "$(github_base)"
  RUNNER_SCOPE=Enterprise RUNNER_PRINCIPAL=myent
  assert_eq "enterprises/myent" "$(github_base)"
}

test_github_group_id_without_request() {
  setup_github
  assert_eq 1 "$(github_group_id)" "Default group of repositories"
  RUNNER_GROUP=12
  assert_eq 12 "$(github_group_id)" "identifiers as is"
  RUNNER_GROUP=big
  assert_eq 1 "$(github_group_id 2>"$TEST_TMP/stderr")" "repositories have no groups"
  assert_contains "$TEST_TMP/stderr" "ignoring group big"
  assert_no_file "$TEST_TMP/curl.log"
}

test_github_group_id_by_name() {
  setup_github
  RUNNER_SCOPE=org RUNNER_PRINCIPAL=myorg RUNNER_GROUP=big
  assert_eq 7 "$(github_group_id)"
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/orgs/myorg/actions/runner-groups?per_page=100"
  RUNNER_GROUP=nope
  if github_group_id 2>"$TEST_TMP/stderr"; then fail "unknown groups should fail"; fi
  assert_contains "$TEST_TMP/stderr" "No runner group named nope at myorg"
}

test_github_jitconfig() {
  setup_github
  assert_eq "42 ZmFrZWppdA==" "$(github_jitconfig ubuntu-krun-1 "self-hosted,krun,,big" 1 /_work/x/work)"
  assert_contains "$TEST_TMP/curl.log" "--request POST"
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/repos/o/r/actions/runners/generate-jitconfig"
  assert_eq '{"name":"ubuntu-krun-1","runner_group_id":1,"labels":["self-hosted","krun","big"],"work_folder":"/_work/x/work"}' \
    "$(cat "$TEST_TMP/curl.data")"
}

# The PAT goes through stdin, never on the command line of curl.
test_github_pat_stays_out_of_arguments() {
  setup_github
  github_jitconfig n l 1 w >/dev/null
  assert_not_contains "$TEST_TMP/curl.log" "ghp_secret"
  assert_eq "Authorization: Bearer ghp_secret" "$(cat "$TEST_TMP/curl.stdin")"
}

test_github_jitconfig_errors() {
  setup_github
  # Exported: assignments in front of a function call might not be.
  FAKE_CURL_API_STATUS=422; export FAKE_CURL_API_STATUS
  if github_jitconfig n l 1 w 2>"$TEST_TMP/stderr"; then
    fail "errors from GitHub should fail"
  fi
  assert_contains "$TEST_TMP/stderr" "GitHub API answered 422: Fake error"
  unset FAKE_CURL_API_STATUS
  FAKE_CURL_MODE=fail; export FAKE_CURL_MODE
  if github_jitconfig n l 1 w 2>/dev/null; then
    fail "network errors should fail"
  fi
}

test_github_runner_delete() {
  setup_github
  github_runner_delete 42 || fail "deleting a runner should succeed"
  assert_contains "$TEST_TMP/curl.log" "--request DELETE"
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/repos/o/r/actions/runners/42"
  FAKE_CURL_API_STATUS=404; export FAKE_CURL_API_STATUS
  github_runner_delete 42 || fail "a runner already gone is not an error"
  FAKE_CURL_API_STATUS=500
  if github_runner_delete 42 2>/dev/null; then
    fail "other errors should fail"
  fi
}

# Rate limits and server errors are retried, until the last attempt.
test_github_retries_transient_errors() {
  setup_github
  FAKE_CURL_API_FAILS=2; export FAKE_CURL_API_FAILS
  assert_eq "42 ZmFrZWppdA==" "$(github_jitconfig n l 1 w 2>"$TEST_TMP/stderr")"
  assert_eq 3 "$(count_lines "$TEST_TMP/curl.log")"
  assert_contains "$TEST_TMP/stderr" "failed (503), retrying"
  rm -f "$TEST_TMP/curl.fails" "$TEST_TMP/curl.log"
  KRUMIRU_GITHUB_RETRIES=2
  if github_jitconfig n l 1 w 2>"$TEST_TMP/stderr"; then fail "the last answer should fail"; fi
  assert_eq 2 "$(count_lines "$TEST_TMP/curl.log")"
  assert_contains "$TEST_TMP/stderr" "GitHub API answered 503: Fake unavailable"
}

# Network errors are retried, other errors from GitHub are not.
test_github_retries_network_errors_only() {
  setup_github
  KRUMIRU_GITHUB_RETRIES=3
  FAKE_CURL_MODE=fail; export FAKE_CURL_MODE
  if github_jitconfig n l 1 w 2>/dev/null; then fail "network errors should fail"; fi
  assert_eq 3 "$(count_lines "$TEST_TMP/curl.log")"
  unset FAKE_CURL_MODE
  rm -f "$TEST_TMP/curl.log"
  FAKE_CURL_API_STATUS=422; export FAKE_CURL_API_STATUS
  if github_jitconfig n l 1 w 2>/dev/null; then fail "errors from GitHub should fail"; fi
  assert_eq 1 "$(count_lines "$TEST_TMP/curl.log")"
}

# A runner left by an attempt which answer was lost is replaced, once.
test_github_jitconfig_replaces_existing_runner() {
  setup_github
  FAKE_CURL_JIT_CONFLICT=1; export FAKE_CURL_JIT_CONFLICT
  assert_eq "42 ZmFrZWppdA==" "$(github_jitconfig n l 1 w 2>"$TEST_TMP/stderr")"
  assert_contains "$TEST_TMP/stderr" "Runner n already exists at GitHub, replacing it"
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/repos/o/r/actions/runners?name=n"
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/repos/o/r/actions/runners/41"
  assert_eq 2 "$(grep -c -- '--request POST' "$TEST_TMP/curl.log")"
}

# An answer without the configuration fails, rather than print nothing.
test_github_jitconfig_incomplete_answer() {
  setup_github
  FAKE_CURL_JIT_INCOMPLETE=1; export FAKE_CURL_JIT_INCOMPLETE
  if github_jitconfig n l 1 w >"$TEST_TMP/out"; then fail "incomplete answers should fail"; fi
  assert_eq "" "$(cat "$TEST_TMP/out")"
}
