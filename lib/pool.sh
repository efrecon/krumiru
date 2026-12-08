#!/bin/sh

# This implements the pools of runners of the orchestrator: their env files, and
# the plan of the runner loops to create. Depends on common.sh, env.sh and
# microvm.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Colon-separated directories where to look for the krumiru.d/<pool>.env files.
: "${KRUMIRU_POOL_PATH:=""}"

# Space-separated names that the files of the pools cannot set.
: "${KRUMIRU_POOL_SKIP:=""}"

# The plan, set by pool_plan: one line per pool, see pool_line. Also the total
# number of runner loops, and the space-separated runtimes in use, each once.
: "${KRUMIRU_POOL_PLAN:=""}"
: "${KRUMIRU_POOL_TOTAL:="0"}"
: "${KRUMIRU_POOL_RUNTIMES:=""}"

# One line of the plan, set by pool_line: the number of runners, the runtime,
# the pool as given, or - for the single pool, and its name, empty for it.
: "${KRUMIRU_POOL_COUNT:=""}"
: "${KRUMIRU_POOL_RUNTIME:=""}"
: "${KRUMIRU_POOL_SOURCE:=""}"
: "${KRUMIRU_POOL_NAME:=""}"

# Print the name of the pool $1, a name or the path to its env file, i.e. the
# basename of the file without its .env extension.
pool_name() {
  _pool_base=${1##*/}
  printf %s\\n "${_pool_base%.env}"
  unset _pool_base
}

# Print the env files of the pool $1, one per line, in the order to read them:
# the file at $1 when it is a path, i.e. contains a /, otherwise the
# krumiru.d/$1.env files found in the directories of KRUMIRU_POOL_PATH.
pool_files() {
  if glob_match "$1" '*/*'; then
    if [ -f "$1" ]; then
      printf %s\\n "$1"
    fi
  else
    env_find "$KRUMIRU_POOL_PATH" "krumiru.d/$1.env"
  fi
}

# Load the env files of the pool $1 into the current shell, later files
# overriding earlier ones. They override the env files of the orchestrator, but
# not the environment or the options, see KRUMIRU_POOL_SKIP. They can only set
# the number of runners, the runtime and RUNNER_ variables.
pool_load() {
  _pool_load_files=$(pool_files "$1")
  while IFS= read -r _pool_load_file; do
    [ -n "$_pool_load_file" ] || continue
    env_load "$_pool_load_file" "$KRUMIRU_POOL_SKIP" "RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET" \
      ORCHESTRATOR_RUNNERS ORCHESTRATOR_RUNTIME RUNNER_
  done <<EOF
$_pool_load_files
EOF
  unset _pool_load_files _pool_load_file
}

# Print the number of runners and the runtime of the pool $1 to file descriptor
# 3, once its env files loaded. Run in a subshell: loading the files changes
# the current shell. This also reports problems with the files, once.
_pool_spec() {
  if [ "$1" != "-" ]; then
    pool_load "$1"
  fi
  check_positive_number "$ORCHESTRATOR_RUNNERS" "Number of runners${2:+" in pool $2"}"
  # Probe with storage of its own: the cleanup below removes it, never one
  # inherited from the environment, which the loops use.
  # shellcheck disable=SC2034 # read by microvm_runtime, in lib/microvm.sh
  KRUMIRU_STORAGE=
  microvm_runtime "$ORCHESTRATOR_RUNTIME"
  microvm_cleanup
  printf '%s %s\n' "$ORCHESTRATOR_RUNNERS" "$KRUMIRU_RUNTIME" >&3
}

# Decide which runner loops to create, pool after pool, into KRUMIRU_POOL_PLAN,
# and count them into KRUMIRU_POOL_TOTAL and KRUMIRU_POOL_RUNTIMES. $1 holds the
# pools given with -P, one per line, $2 the space-separated pools to use when
# there are none. Without pools either, plan the single pool without a name.
pool_plan() {
  KRUMIRU_POOL_PLAN=
  KRUMIRU_POOL_TOTAL=0
  KRUMIRU_POOL_RUNTIMES=
  _pool_pools=$1
  _pool_seen=" "

  # Pools are never globbed against files.
  if glob_match "$-" '*f*'; then _pool_glob=-f; else _pool_glob=+f; fi
  set -f
  if [ -z "$_pool_pools" ]; then
    for _pool_pool in $2; do
      line_append _pool_pools "$_pool_pool"
    done
  fi

  _pool_ifs=$IFS; IFS=$KRUMIRU_NL
  for _pool_pool in ${_pool_pools:-"-"}; do
    IFS=$_pool_ifs
    if [ "$_pool_pool" = "-" ]; then
      _pool_name=
    else
      _pool_name=$(pool_name "$_pool_pool")
      # Letters spelled out: ranges such as a-z follow the locale, and match uppercase in some, e.g. on macOS.
      if glob_match "$_pool_name" '' '*[!abcdefghijklmnopqrstuvwxyz0123456789]*'; then
        error "Invalid pool name '%s', only lowercase letters and digits are allowed" "$_pool_name"
      fi
      if glob_match "$_pool_seen" "* $_pool_name *"; then
        error "Pool %s is given more than once" "$_pool_name"
      fi
      _pool_seen="$_pool_seen$_pool_name "
      _pool_files=$(pool_files "$_pool_pool")
      if [ -z "$_pool_files" ]; then
        if glob_match "$_pool_pool" '*/*'; then
          error "No env file for pool %s at %s" "$_pool_name" "$_pool_pool"
        else
          error "No env file for pool %s, looked for krumiru.d/%s.env in %s" "$_pool_name" "$_pool_name" "$KRUMIRU_POOL_PATH"
        fi
      fi
      while IFS= read -r _pool_file; do
        verbose "Reading env file of pool %s: %s" "$_pool_name" "$_pool_file"
        env_check "$_pool_file" RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET
      done <<EOF
$_pool_files
EOF
    fi
    # Logs of the subshell go to the stderr, its result to the descriptor 3.
    _pool_result=$(_pool_spec "$_pool_pool" "$_pool_name" 3>&1 >&2) || exit 1
    if [ -n "$_pool_name" ]; then
      debug "Plan: pool %s, from %s: %s runner(s), runtime %s" "$_pool_name" "$_pool_pool" "${_pool_result%% *}" "${_pool_result#* }"
    else
      debug "Plan: no pool: %s runner(s), runtime %s" "${_pool_result%% *}" "${_pool_result#* }"
    fi
    line_append KRUMIRU_POOL_PLAN "$_pool_result $_pool_pool"
    KRUMIRU_POOL_TOTAL=$((KRUMIRU_POOL_TOTAL+${_pool_result%% *}))
    if ! glob_match " $KRUMIRU_POOL_RUNTIMES " "* ${_pool_result#* } *"; then
      KRUMIRU_POOL_RUNTIMES="${KRUMIRU_POOL_RUNTIMES:+"$KRUMIRU_POOL_RUNTIMES "}${_pool_result#* }"
    fi
  done

  IFS=$_pool_ifs
  set "$_pool_glob"
  debug "Plan: %d runner loop(s) in all, runtimes: %s" "$KRUMIRU_POOL_TOTAL" "$KRUMIRU_POOL_RUNTIMES"
  unset _pool_pools _pool_seen _pool_glob _pool_ifs _pool_pool _pool_name _pool_files _pool_file _pool_result
}

# Split the line of the plan passed as an argument into KRUMIRU_POOL_COUNT,
# KRUMIRU_POOL_RUNTIME, KRUMIRU_POOL_SOURCE and KRUMIRU_POOL_NAME. Split on the
# first two spaces only: the pool can be a path with spaces.
pool_line() {
  KRUMIRU_POOL_COUNT=${1%% *}
  _pool_line=${1#* }
  KRUMIRU_POOL_RUNTIME=${_pool_line%% *}
  KRUMIRU_POOL_SOURCE=${_pool_line#* }
  if [ "$KRUMIRU_POOL_SOURCE" = "-" ]; then
    KRUMIRU_POOL_NAME=
  else
    KRUMIRU_POOL_NAME=$(pool_name "$KRUMIRU_POOL_SOURCE")
  fi
  unset _pool_line
}
