#!/bin/sh

# This implements the microVM of a runner: run it with the entrypoint and its
# arguments, request its termination or the end of its lifetime, stop and
# delete it. Depends on common.sh, env.sh, microvm.sh and timer.sh.
#
# This module shares its variables with runner.sh, and only works when sourced
# by it, once they are set: it reads the RUNNER_* settings, RUNNER_VM_ENVDIR,
# RUNNER_ENTRYPOINT, RUNNER_IMAGE_RUN and RUNNER_ROOTDIR. vm_run also copies
# every RUNNER_* variable to the isolation environment of the entrypoint.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Call the microvm_run function with the necessary arguments to start a runner
vm_run() {
  _id=$1;  # Remember the ID for later

  # First prepare the arguments that will be sent to the entrypoint.sh script.
  # When an isolation environment can be constructed, create such a file and
  # pass all relevant content through the file -- and point to the environment
  # file that was created. Whenever this isn't possible, pass all relevant
  # options one-by-one.
  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    # Create an env file with most of the RUNNER_ variables. This works because
    # the `runner.sh` script that will be called uses the same set of variables.
    verbose "Creating isolation environment ${RUNNER_ENVIRONMENT}/${_id}.env"
    # By name, as values can span several lines of the output of set.
    for varname in $(env_names RUNNER_); do
      if ! glob_match "$varname" \
          '*ROOTDIR*' '*ENVIRONMENT*' '*IMAGE*' '*MEMORY*' '*CPUS*' '*DNS*' '*MOUNT*' '*DIR*' '*PREFIX*'; then
        env_assign "$varname" >> "${RUNNER_ENVIRONMENT}/${_id}.env"
      fi
    done

    # Pass the location of the env. file to the runner script
    set -- -E "/${RUNNER_VM_ENVDIR}/${_id}.env"

    # Also pass the location of a file that will contain the token.
    set -- -k "/${RUNNER_VM_ENVDIR}/${_id}.tkn" "$@"
  else
    set -- \
        -g "$RUNNER_GITHUB" \
        -G "$RUNNER_GROUP" \
        -i "$_id" \
        -l "$RUNNER_LOG" \
        -L "$RUNNER_LABELS" \
        -p "$RUNNER_PRINCIPAL" \
        -s "$RUNNER_SCOPE" \
        -S "$RUNNER_SECRET" \
        -T "$RUNNER_PAT" \
        -u "$RUNNER_USER"
    if [ -n "$RUNNER_POOL" ]; then
      set -- -P "$RUNNER_POOL" "$@"
    fi
    if is_true "$RUNNER_EPHEMERAL"; then
      set -- -e "$@"
    fi
    for _ in $(seq 1 "$RUNNER_VERBOSE"); do
      set -- -v "$@"
    done
  fi

  # Add image to create from
  set -- -- "$RUNNER_IMAGE_RUN" "$@"

  # Create the VM used for orchestration. Add -v (volumes) options for all
  # necessary mappings, i.e. inheritance of "live" code, environment isolation
  # and all requested mount points.
  set -- \
    -c "$RUNNER_CPUS" \
    -m "$RUNNER_MEMORY" \
    -d "$RUNNER_DNS" \
    -n "${RUNNER_PREFIX}-$_id" \
    -e "$RUNNER_ENTRYPOINT" \
    "$@"
  if [ -n "${RUNNER_DIR:-}" ]; then
    set -- -v "${RUNNER_ROOTDIR}:${RUNNER_DIR}" "$@"
  fi
  if [ -n "${RUNNER_ENVIRONMENT:-}" ]; then
    set -- -v "${RUNNER_ENVIRONMENT}:/${RUNNER_VM_ENVDIR}" "$@"
  fi
  if [ -n "$RUNNER_MOUNT" ]; then
    while IFS= read -r mount || [ -n "$mount" ]; do
      if [ -n "$mount" ]; then
        set -- -v "$mount" "$@"
      fi
    done <<EOF
$(printf %s\\n "$RUNNER_MOUNT")
EOF
  fi

  trace "Running microVM with: $*"
  # Run in the background and wait: a trapped signal interrupts wait at once,
  # whereas it would only be handled once a command in the foreground ends,
  # i.e. the microVM. The EXIT trap then terminates the microVM.
  microvm_run "$@" &
  _vm_pid=$!
  _status=0
  wait "$_vm_pid" || _status=$?
  _vm_pid=
  # A microVM stopped by the lifetime timer ends with an error, e.g. 143 for
  # podman: this is expected, and must not end the loop.
  timer_settle "$_id" "$_status"
}


vm_delete() {
  # This is just a safety measure, the runner script should already have deleted
  # the environment
  if [ -n "$RUNNER_ENVIRONMENT" ] && [ -f "${RUNNER_ENVIRONMENT}/${1}.env" ]; then
    warn "Removing isolation environment ${RUNNER_ENVIRONMENT}/${1}.env"
    rm -f "${RUNNER_ENVIRONMENT}/${1}.env"
  fi
  # Not grep -q: exiting early could kill microvm_list with SIGPIPE, and fail
  # the pipeline under pipefail.
  if microvm_list | grep -E "^${RUNNER_PREFIX}-$1" >/dev/null; then
    verbose "Removing microVM '${RUNNER_PREFIX}-$1'"
    microvm_delete "${RUNNER_PREFIX}-$1"
  fi
}

# Write the secret to the request file passed as an argument, e.g. .trm or .xpr,
# for the entrypoint to read. Write to a temporary file in the same directory,
# then rename it: the entrypoint polls for the file, and would otherwise read an
# empty or partial secret, and discard the request.
request() {
  _tmp="$(dirname "$1")/.$(basename "$1").$$"
  printf %s\\n "$RUNNER_SECRET" > "$_tmp"
  mv -f "$_tmp" "$1"
}

vm_terminate() {
  # Request for termination through .trm file, whenever possible. Otherwise,
  # just stop the VM.
  if [ -n "$RUNNER_ENVIRONMENT" ] \
      && [ -f "${RUNNER_ENVIRONMENT}/${1}.tkn" ] \
      && [ -n "${RUNNER_SECRET:-}" ]; then
    verbose "Requesting termination via ${RUNNER_ENVIRONMENT}/${1}.trm"
    request "${RUNNER_ENVIRONMENT}/${1}.trm"
    microvm_wait "${RUNNER_PREFIX}-$1"
  else
    microvm_stop "${RUNNER_PREFIX}-$1"
  fi
}


# Terminate the runner which identifier is passed as an argument, at the end of
# its lifetime. Run by the timer, in the background, see timer_start. With an
# isolation environment, ask the entrypoint to stop the runner once idle, so
# that a job is not cancelled, through the .xpr file. Otherwise, stop the
# microVM, job or not: mark the runner first, see timer_settle. The mark would
# turn a later failure of a runner stopping by itself into a success.
vm_expire() {
  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    verbose "Runner $1 has run for $RUNNER_TERMINATE seconds, terminating it once idle"
    request "${RUNNER_ENVIRONMENT}/${1}.xpr"
  else
    verbose "Runner $1 has run for $RUNNER_TERMINATE seconds, terminating it"
    timer_mark "$1"
    vm_terminate "$1"
  fi
}
