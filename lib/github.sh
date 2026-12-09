#!/bin/sh

# This implements the calls to the GitHub API that register just-in-time (JIT)
# runners from the host, so the PAT never reaches the microVMs. Depends on
# common.sh, and on curl and jq.
#
# This module shares its variables with runner.sh, and only works when sourced
# by it, once they are set: it reads RUNNER_GITHUB, RUNNER_SCOPE,
# RUNNER_PRINCIPAL, RUNNER_GROUP and RUNNER_PAT.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Maximum time, in seconds, for each request to the GitHub API, connecting
# included.
: "${KRUMIRU_GITHUB_TIMEOUT:="30"}"

# Number of attempts at each request to the GitHub API. Only network errors,
# rate limits (429) and server errors (5xx) are retried.
: "${KRUMIRU_GITHUB_RETRIES:="5"}"

# Seconds to wait before the first retry, doubled at each retry.
: "${KRUMIRU_GITHUB_BACKOFF:="2"}"


# Print the root URL of the API: api.github.com, or /api/v3 at GitHub
# Enterprise Server.
github_api_url() {
  if [ "$RUNNER_GITHUB" = "github.com" ]; then
    printf 'https://api.github.com\n'
  else
    printf 'https://%s/api/v3\n' "${RUNNER_GITHUB%/}"
  fi
}

# Print the path of the principal in the API, as per the scope of the runner.
github_base() {
  case "$(to_lower "$RUNNER_SCOPE")" in
    rep*) printf 'repos/%s\n' "$RUNNER_PRINCIPAL";;
    org*) printf 'orgs/%s\n' "$RUNNER_PRINCIPAL";;
    ent*) printf 'enterprises/%s\n' "$RUNNER_PRINCIPAL";;
    *) error "Invalid scope: %s" "$RUNNER_SCOPE";;
  esac
}

# Send the request $1 (method) to the path $2 of the API, with the JSON body $3,
# if any. Print the body of the answer, then its HTTP status on the last line.
# Fail on network errors only. The PAT goes through stdin, so it stays out of
# the process table.
_github_curl() {
  set -- \
    --silent \
    --show-error \
    --location \
    --connect-timeout "$((KRUMIRU_GITHUB_TIMEOUT < 10 ? KRUMIRU_GITHUB_TIMEOUT : 10))" \
    --max-time "$KRUMIRU_GITHUB_TIMEOUT" \
    --request "$1" \
    --header @- \
    --header "Accept: application/vnd.github+json" \
    --header "X-GitHub-Api-Version: 2022-11-28" \
    --write-out '\n%{http_code}' \
    "$(github_api_url)/$2" \
    ${3:+"--data"} ${3:+"$3"}
  printf 'Authorization: Bearer %s\n' "$RUNNER_PAT" | curl "$@"
}

# Send a request as _github_curl does, with the same arguments, and print its
# answer. Retry transient failures with an exponential backoff: a runner loop
# should not end on a hiccup. Fail when the last attempt is a network error.
_github_request() {
  _gr_try=1
  _gr_wait=$KRUMIRU_GITHUB_BACKOFF
  while true; do
    if _gr_out=$(_github_curl "$@"); then
      _gr_status=${_gr_out##*"$KRUMIRU_NL"}
      if ! glob_match "$_gr_status" '429' '5??' || [ "$_gr_try" -ge "$KRUMIRU_GITHUB_RETRIES" ]; then
        printf '%s\n' "$_gr_out"
        unset _gr_try _gr_wait _gr_out _gr_status
        return 0
      fi
    else
      _gr_status="network error"
      if [ "$_gr_try" -ge "$KRUMIRU_GITHUB_RETRIES" ]; then
        unset _gr_try _gr_wait _gr_out _gr_status
        return 1
      fi
    fi
    warn "GitHub API %s %s failed (%s), retrying in %ss" "$1" "$2" "$_gr_status" "$_gr_wait"
    sleep "$_gr_wait"
    _gr_wait=$(( _gr_wait * 2 ))
    _gr_try=$(( _gr_try + 1 ))
  done
}

# Split the output of _github_request, $1, into _gh_body and _gh_status. Warn
# about statuses outside of the space-separated list $2, together with the
# message from GitHub, and fail.
_github_answer() {
  _gh_status=${1##*"$KRUMIRU_NL"}
  _gh_body=${1%"$KRUMIRU_NL"*}
  if [ "$_gh_body" = "$1" ]; then
    _gh_body=
  fi
  for _ga_ok in $2; do
    if [ "$_gh_status" = "$_ga_ok" ]; then
      unset _ga_ok
      return 0
    fi
  done
  warn "GitHub API answered %s: %s" "$_gh_status" \
    "$(printf %s "$_gh_body" | jq -r '.message // empty' 2>/dev/null || true)"
  unset _ga_ok
  return 1
}

# Print the identifier of the runner group RUNNER_GROUP: as is when a number,
# 1 (Default) for repository runners, looked up by name otherwise.
github_group_id() {
  if ! glob_match "$RUNNER_GROUP" '' '*[!0123456789]*'; then
    printf '%s\n' "$RUNNER_GROUP"
    return 0
  fi
  if glob_match "$(to_lower "$RUNNER_SCOPE")" 'rep*'; then
    if [ "$(to_lower "$RUNNER_GROUP")" != "default" ]; then
      warn "Repository runners have no groups, ignoring group %s" "$RUNNER_GROUP"
    fi
    printf '1\n'
    return 0
  fi
  _ggi_out=$(_github_request GET "$(github_base)/actions/runner-groups?per_page=100") || return 1
  if ! _github_answer "$_ggi_out" 200; then
    unset _ggi_out _gh_status _gh_body
    return 1
  fi
  _ggi_id=$(printf %s "$_gh_body" |
              jq -r --arg name "$RUNNER_GROUP" \
                'first(.runner_groups[]? | select(.name == $name) | .id) // empty')
  unset _ggi_out _gh_status _gh_body
  if [ -z "$_ggi_id" ]; then
    warn "No runner group named %s at %s" "$RUNNER_GROUP" "$RUNNER_PRINCIPAL"
    unset _ggi_id
    return 1
  fi
  printf '%s\n' "$_ggi_id"
  unset _ggi_id
}

# Create the configuration of a JIT runner named $1, with the comma-separated
# labels $2, in the runner group $3 (an identifier), working in the directory
# $4. Print the identifier of the runner and its encoded configuration,
# separated by a space.
github_jitconfig() {
  _gj_data=$(jq -cn \
                --arg name "$1" \
                --arg labels "$2" \
                --argjson group "$3" \
                --arg work "$4" \
                '{name: $name,
                  runner_group_id: $group,
                  labels: ($labels | split(",") | map(select(length > 0))),
                  work_folder: $work}')
  _gj_out=$(_github_request POST "$(github_base)/actions/runners/generate-jitconfig" "$_gj_data") || {
    unset _gj_data _gj_out
    return 1
  }
  # A runner already has this name, e.g. created by an attempt which answer was
  # lost before a retry: replace it, once.
  if [ "${_gj_out##*"$KRUMIRU_NL"}" = 409 ]; then
    warn "Runner %s already exists at GitHub, replacing it" "$1"
    if _gj_id=$(github_runner_id "$1") && github_runner_delete "$_gj_id"; then
      _gj_out=$(_github_request POST "$(github_base)/actions/runners/generate-jitconfig" "$_gj_data") || {
        unset _gj_data _gj_out _gj_id
        return 1
      }
    fi
    unset _gj_id
  fi
  if ! _github_answer "$_gj_out" 201; then
    unset _gj_data _gj_out _gh_status _gh_body
    return 1
  fi
  # Fail, rather than print null, when the answer misses a field.
  _gj_status=0
  printf %s "$_gh_body" |
    jq -er 'select(.runner.id and .encoded_jit_config) | "\(.runner.id) \(.encoded_jit_config)"' ||
    _gj_status=$?
  set -- "$_gj_status"
  unset _gj_data _gj_out _gj_status _gh_status _gh_body
  return "$1"
}

# Print the identifier of the runner named $1. Fail when there is none.
github_runner_id() {
  _gri_out=$(_github_request GET "$(github_base)/actions/runners?name=$1") || {
    unset _gri_out
    return 1
  }
  if ! _github_answer "$_gri_out" 200; then
    unset _gri_out _gh_status _gh_body
    return 1
  fi
  _gri_id=$(printf %s "$_gh_body" |
              jq -r --arg name "$1" 'first(.runners[]? | select(.name == $name) | .id) // empty')
  unset _gri_out _gh_status _gh_body
  if [ -z "$_gri_id" ]; then
    warn "No runner named %s at %s" "$1" "$RUNNER_PRINCIPAL"
    unset _gri_id
    return 1
  fi
  printf '%s\n' "$_gri_id"
  unset _gri_id
}

# Remove the runner which identifier is $1 from GitHub. A runner already gone,
# e.g. removed by GitHub after its job, is not an error.
github_runner_delete() {
  _grd_out=$(_github_request DELETE "$(github_base)/actions/runners/$1") || {
    unset _grd_out
    return 1
  }
  if ! _github_answer "$_grd_out" "204 404"; then
    unset _grd_out _gh_status _gh_body
    return 1
  fi
  unset _grd_out _gh_status _gh_body
}
