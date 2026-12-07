#!/bin/sh

# Unit tests for lib/pool.sh, the pools of runners of the orchestrator, against
# the fake msb. Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common env microvm pool; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

# Write the lines passed as the second and next arguments to the env file at
# $TEST_TMP/$1, creating its directories.
pool_file() {
  _pf_path=$TEST_TMP/$1
  shift
  mkdir -p "$(dirname "$_pf_path")"
  printf %s\\n "$@" > "$_pf_path"
}

# Defaults of the orchestrator, and the fake msb as the runtime.
use_pools() {
  use_fake_msb
  KRUMIRU_POOL_PATH="$TEST_TMP/etc:$TEST_TMP/home"
  KRUMIRU_POOL_SKIP=
  ORCHESTRATOR_RUNNERS=1
  ORCHESTRATOR_RUNTIME=msb
}

test_pool_name() {
  assert_eq "small" "$(pool_name small)"
  assert_eq "large" "$(pool_name /etc/krumiru.d/large.env)"
  assert_eq "gpu" "$(pool_name "/my pools/gpu.env")"
  assert_eq "other" "$(pool_name ./other)"
}

test_pool_files_from_path() {
  use_pools
  pool_file "my pools/gpu.env" "ORCHESTRATOR_RUNNERS=2"
  assert_eq "$TEST_TMP/my pools/gpu.env" "$(pool_files "$TEST_TMP/my pools/gpu.env")"
  assert_eq "" "$(pool_files "$TEST_TMP/my pools/none.env")"
}

test_pool_files_from_name_in_path_order() {
  use_pools
  pool_file home/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=2"
  pool_file etc/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=3"
  assert_eq "$TEST_TMP/etc/krumiru.d/small.env
$TEST_TMP/home/krumiru.d/small.env" "$(pool_files small)"
  assert_eq "" "$(pool_files large)"
}

test_pool_load_sets_runners_runtime_and_runner_variables() {
  use_pools
  pool_file etc/krumiru.d/small.env \
    "ORCHESTRATOR_RUNNERS=2" "ORCHESTRATOR_RUNTIME=krunvm" "RUNNER_LABELS=small" \
    "ORCHESTRATOR_PREFIX=other" "OTHER=1"
  pool_file home/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=3"
  ORCHESTRATOR_PREFIX=krumiru
  pool_load small
  assert_eq 3 "$ORCHESTRATOR_RUNNERS" "later files override earlier ones"
  assert_eq krunvm "$ORCHESTRATOR_RUNTIME"
  assert_eq small "${RUNNER_LABELS:-}"
  assert_eq krumiru "$ORCHESTRATOR_PREFIX" "other orchestrator variables are ignored"
  assert_eq "" "${OTHER:-}" "other variables are ignored"
}

test_pool_load_skips_names() {
  use_pools
  pool_file etc/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=2" "RUNNER_LABELS=small"
  # shellcheck disable=SC2034 # read by pool_load
  KRUMIRU_POOL_SKIP="ORCHESTRATOR_RUNNERS RUNNER_LABELS"
  RUNNER_LABELS=option
  pool_load small
  assert_eq 1 "$ORCHESTRATOR_RUNNERS"
  assert_eq option "$RUNNER_LABELS"
}

test_pool_plan_without_pools() {
  use_pools
  pool_plan "" ""
  assert_eq "1 msb -$KRUMIRU_NL" "$KRUMIRU_POOL_PLAN"
  assert_eq 1 "$KRUMIRU_POOL_TOTAL"
  assert_eq msb "$KRUMIRU_POOL_RUNTIMES"
}

test_pool_plan_counts_pools() {
  use_pools
  pool_file etc/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=2"
  pool_file "my pools/large.env" "ORCHESTRATOR_RUNNERS=3"
  pool_plan "small
$TEST_TMP/my pools/large.env" "ignored"
  assert_eq "2 msb small
3 msb $TEST_TMP/my pools/large.env$KRUMIRU_NL" "$KRUMIRU_POOL_PLAN"
  assert_eq 5 "$KRUMIRU_POOL_TOTAL"
  assert_eq msb "$KRUMIRU_POOL_RUNTIMES" "each runtime once"
}

# The default pools are used when none are given with -P.
test_pool_plan_default_pools() {
  use_pools
  pool_file etc/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=2"
  pool_file etc/krumiru.d/large.env "ORCHESTRATOR_RUNNERS=1"
  pool_plan "" "small large"
  assert_eq "2 msb small
1 msb large$KRUMIRU_NL" "$KRUMIRU_POOL_PLAN"
  assert_eq 3 "$KRUMIRU_POOL_TOTAL"
}

test_pool_plan_invalid_name() {
  use_pools
  pool_file "pools/Big-One.env" "ORCHESTRATOR_RUNNERS=2"
  assert_fails pool_plan "$TEST_TMP/pools/Big-One.env" ""
  assert_contains "$TEST_TMP/out" "Invalid pool name 'Big-One'"
}

test_pool_plan_duplicate() {
  use_pools
  pool_file etc/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=2"
  pool_file pools/small.env "ORCHESTRATOR_RUNNERS=2"
  assert_fails pool_plan "small
$TEST_TMP/pools/small.env" ""
  assert_contains "$TEST_TMP/out" "Pool small is given more than once"
}

test_pool_plan_missing_files() {
  use_pools
  assert_fails pool_plan "small" ""
  assert_contains "$TEST_TMP/out" "No env file for pool small, looked for krumiru.d/small.env in $KRUMIRU_POOL_PATH"
  assert_fails pool_plan "$TEST_TMP/pools/large.env" ""
  assert_contains "$TEST_TMP/out" "No env file for pool large at $TEST_TMP/pools/large.env"
}

test_pool_plan_invalid_runners() {
  use_pools
  pool_file etc/krumiru.d/small.env "ORCHESTRATOR_RUNNERS=many"
  assert_fails pool_plan "small" ""
  assert_contains "$TEST_TMP/out" "in pool small"
}

test_pool_line_single_pool() {
  pool_line "1 msb -"
  assert_eq 1 "$KRUMIRU_POOL_COUNT"
  assert_eq msb "$KRUMIRU_POOL_RUNTIME"
  assert_eq - "$KRUMIRU_POOL_SOURCE"
  assert_eq "" "$KRUMIRU_POOL_NAME"
}

test_pool_line_named_pool() {
  pool_line "2 podman+krun small"
  assert_eq 2 "$KRUMIRU_POOL_COUNT"
  assert_eq podman+krun "$KRUMIRU_POOL_RUNTIME"
  assert_eq small "$KRUMIRU_POOL_SOURCE"
  assert_eq small "$KRUMIRU_POOL_NAME"
}

# The pool is the rest of the line, spaces kept, also leading ones.
test_pool_line_path_with_spaces() {
  pool_line "3 msb  /my pools/large.env"
  assert_eq 3 "$KRUMIRU_POOL_COUNT"
  assert_eq msb "$KRUMIRU_POOL_RUNTIME"
  assert_eq " /my pools/large.env" "$KRUMIRU_POOL_SOURCE"
  assert_eq large "$KRUMIRU_POOL_NAME"
}
