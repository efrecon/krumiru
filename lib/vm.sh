#!/bin/sh

# This implements the microVM of a runner: run it with the entrypoint and its
# arguments, request its termination or the end of its lifetime, stop and
# delete it. Depends on common.sh, env.sh, microvm.sh and timer.sh.
#
# This module shares its variables with runner.sh, and only works when sourced
# by it, once they are set: it reads the RUNNER_* settings, RUNNER_VM_ENVDIR,
# RUNNER_ENTRYPOINT, RUNNER_IMAGE_RUN and RUNNER_ROOTDIR, and RUNNER_NAME for JIT
# runners. vm_run also copies every RUNNER_* variable to the isolation
# environment of the entrypoint, except the settings of the host.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# PID of the background process running the microVM, see vm_run.
KRUMIRU_VM_PID=


# Run the microVM of the runner which identifier is passed as an argument, until
# it ends. Return its status, or 0 when the lifetime timer stopped it.
vm_run() {
  _vr_id=$1

  # First prepare the arguments that will be sent to the entrypoint.sh script.
  # When an isolation environment can be constructed, create such a file and
  # pass all relevant content through the file -- and point to the environment
  # file that was created. Whenever this isn't possible, pass all relevant
  # options one-by-one.
  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    # Create an env file with most of the RUNNER_ variables. This works because
    # the `runner.sh` script that will be called uses the same set of variables.
    verbose "Creating isolation environment ${RUNNER_ENVIRONMENT}/${_vr_id}.env"
    # By name, as values can span several lines of the output of set. Skip the
    # settings of the host, which the entrypoint never reads or sets itself.
    for _vr_var in $(env_names RUNNER_); do
      if ! glob_match "$_vr_var" \
          '*_CPUS' '*_DIR' '*_DISTRO' '*_DNS' '*_ENTRYPOINT' '*_ENVIRONMENT' '*_IMAGE' '*_IMAGE_RUN' \
          '*_JIT_GROUP' '*_JIT_ID' '*_JIT_LABELS' '*_KEEP' '*_LOOP_ID' '*_MEMORY' '*_MOUNT' \
          '*_PREFIX' '*_REFRESH' '*_REPEAT' '*_ROOTDIR' '*_RUNTIME' '*_TERMINATE' '*_VM_ENVDIR'; then
        # A JIT runner gets its configuration, in RUNNER_TOKEN, never the PAT.
        if [ "$RUNNER_EPHEMERAL" = "jit" ] && [ "$_vr_var" = "RUNNER_PAT" ]; then
          continue
        fi
        env_assign "$_vr_var" >> "${RUNNER_ENVIRONMENT}/${_vr_id}.env"
      fi
    done

    # Pass the location of the env. file to the runner script
    set -- -E "/${RUNNER_VM_ENVDIR}/${_vr_id}.env"

    # Also pass the location of a file that will contain the token.
    set -- -k "/${RUNNER_VM_ENVDIR}/${_vr_id}.tkn" "$@"
  else
    set -- \
        -e "$RUNNER_EPHEMERAL" \
        -g "$RUNNER_GITHUB" \
        -G "$RUNNER_GROUP" \
        -i "$_vr_id" \
        -l "$RUNNER_LOG" \
        -L "$RUNNER_LABELS" \
        -p "$RUNNER_PRINCIPAL" \
        -s "$RUNNER_SCOPE" \
        -S "$RUNNER_SECRET" \
        -u "$RUNNER_USER"
    if [ "$RUNNER_EPHEMERAL" = "jit" ]; then
      set -- "$@" -n "$RUNNER_NAME" -t "$RUNNER_TOKEN"
    else
      set -- "$@" -T "$RUNNER_PAT"
    fi
    if [ -n "$RUNNER_POOL" ]; then
      set -- -P "$RUNNER_POOL" "$@"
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
  # shellcheck disable=SC2153 # set by runner.sh, see above
  set -- \
    -c "$RUNNER_CPUS" \
    -m "$RUNNER_MEMORY" \
    -d "$RUNNER_DNS" \
    -n "${RUNNER_PREFIX}-$_vr_id" \
    -e "$RUNNER_ENTRYPOINT" \
    "$@"
  if [ -n "${RUNNER_DIR:-}" ]; then
    set -- -v "${RUNNER_ROOTDIR}:${RUNNER_DIR}" "$@"
  fi
  if [ -n "${RUNNER_ENVIRONMENT:-}" ]; then
    set -- -v "${RUNNER_ENVIRONMENT}:/${RUNNER_VM_ENVDIR}" "$@"
  fi
  if [ -n "$RUNNER_MOUNT" ]; then
    while IFS= read -r _vr_mount || [ -n "$_vr_mount" ]; do
      if [ -n "$_vr_mount" ]; then
        set -- -v "$_vr_mount" "$@"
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
  KRUMIRU_VM_PID=$!
  _vr_status=0
  wait "$KRUMIRU_VM_PID" || _vr_status=$?
  KRUMIRU_VM_PID=
  # A microVM stopped by the lifetime timer ends with an error, e.g. 143 for
  # podman: this is expected, and must not end the loop.
  _vr_settled=0
  timer_settle "$_vr_id" "$_vr_status" || _vr_settled=$?
  set -- "$_vr_settled"
  unset _vr_id _vr_var _vr_mount _vr_status _vr_settled
  return "$1"
}


# Remove what is left of the runner which identifier is passed as an argument:
# its isolation env file, and its microVM.
vm_delete() {
  # A safety measure: the entrypoint should already have removed the env file.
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
# for the entrypoint. Write, then rename: the entrypoint polls for the file, and
# would discard a partial secret.
vm_request() {
  _vq_tmp="$(dirname "$1")/.$(basename "$1").$$"
  printf %s\\n "$RUNNER_SECRET" > "$_vq_tmp"
  mv -f "$_vq_tmp" "$1"
  unset _vq_tmp
}

# Terminate the runner which identifier is passed as an argument: request it
# through the .trm file when the entrypoint can read it, and wait for the
# microVM to end. Otherwise, stop the microVM.
vm_terminate() {
  if [ -n "$RUNNER_ENVIRONMENT" ] \
      && [ -f "${RUNNER_ENVIRONMENT}/${1}.tkn" ] \
      && [ -n "${RUNNER_SECRET:-}" ]; then
    verbose "Requesting termination via ${RUNNER_ENVIRONMENT}/${1}.trm"
    vm_request "${RUNNER_ENVIRONMENT}/${1}.trm"
    microvm_wait "${RUNNER_PREFIX}-$1"
  else
    microvm_stop "${RUNNER_PREFIX}-$1"
  fi
}


# Terminate the runner which identifier is passed as an argument at the end of
# its lifetime, from the timer. Ask an isolated runner to stop once idle,
# through .xpr, so no job is cancelled. Otherwise, mark the runner, see
# timer_settle, and stop its microVM. Not marked on .xpr: the mark would turn a
# later failure into a success. An unmarked stop would end the loop instead.
vm_expire() {
  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    verbose "Runner $1 has run for $RUNNER_TERMINATE seconds, terminating it once idle"
    vm_request "${RUNNER_ENVIRONMENT}/${1}.xpr"
  else
    if ! timer_mark "$1"; then
      warn "Cannot mark runner $1 as stopped at the end of its lifetime, keeping it"
      return 1
    fi
    verbose "Runner $1 has run for $RUNNER_TERMINATE seconds, terminating it"
    vm_terminate "$1"
  fi
}
