#!/bin/sh

# This implements an API to manage microVMs using msb (microsandbox), krunvm
# and podman. microvm_run with -v mounts also needs mount.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Runtime to use for microVMs: msb, podman+krun, krunvm. When empty, it will be
# automatically selected, in that order of preference.
: "${KRUMIRU_RUNTIME:=""}"

# Network profile passed to `msb create --net` when using the msb runtime. The
# default, public, only lets (possibly untrusted) jobs reach the public
# internet. Use e.g. public,private to also reach LAN hosts, or all to also
# reach the host itself.
: "${KRUMIRU_MSB_NET:="public"}"

# Network rules passed to `msb create --net-rule`, comma-separated, e.g.
# allow@192.168.1.10:tcp:5000. They are evaluated before the rules of the
# profile, so they can widen or narrow it. Empty for none.
: "${KRUMIRU_MSB_NET_RULE:=""}"

# Seconds to wait for the entrypoint to end after TERM, then for the sandbox to
# stop gracefully before killing it, when using the msb runtime. Same as the
# podman default.
: "${KRUMIRU_MSB_STOP_TIMEOUT:="10"}"

# Directory used for VM->PID mapping when using krunvm
: "${KRUMIRU_STORAGE:=""}"

# Operating system of the host, as printed by uname -s. On macOS, i.e. Darwin,
# only msb runs microVMs: podman runs containers in a Linux VM of its own, and
# buildah unshare, used with krunvm, requires Linux user namespaces.
: "${KRUMIRU_OS:="$(uname -s)"}"

# Run krunvm with the provided arguments, behind a buildah unshare.
run_krunvm() {
  debug "Running krunvm $*"
  buildah unshare krunvm "$@"
}

_podman_runtime() {
  _runtime=${KRUMIRU_RUNTIME#podman+}
  [ -z "$_runtime" ] && _runtime="krun"
  printf %s\\n "$_runtime"
}


# Automatically select a microVM runtime based on the available commands. Set
# the KRUMIRU_RUNTIME variable.
_microvm_runtime_auto() {
  if check_command -s -- msb; then
    KRUMIRU_RUNTIME="msb"
  elif [ "$KRUMIRU_OS" = "Darwin" ]; then
    error "No suitable runtime found. Please install 'msb', the only runtime supported on macOS"
  elif check_command -s -- krun; then
    check_command podman
    KRUMIRU_RUNTIME="podman+krun"
  elif check_command -s -- krunvm; then
    check_command buildah
    KRUMIRU_RUNTIME="krunvm"
  else
    error "No suitable runtime found. Please install 'msb', 'krun' or 'krunvm'"
  fi
  info "Automatically selected $KRUMIRU_RUNTIME to handle microVMs"
}


# Fail when the host is macOS, where only msb is supported, see KRUMIRU_OS.
_microvm_runtime_linux() {
  if [ "$KRUMIRU_OS" = "Darwin" ]; then
    error "Runtime $KRUMIRU_RUNTIME is not supported on macOS, use msb"
  fi
}


# Set the microVM runtime to use. When no argument is provided, it will try to
# automatically detect it based on the available commands.
# shellcheck disable=SC2120
microvm_runtime() {
  # Pick runtime provided as an argument, when available.
  [ "$#" -gt 0 ] && KRUMIRU_RUNTIME="$1"

  # When no runtime is provided, try to auto-detect it.
  [ -z "${KRUMIRU_RUNTIME:-""}" ] && _microvm_runtime_auto

  # Enforce podman+krun as soon as anything starting podman is provided.
  [ "${KRUMIRU_RUNTIME#podman}" != "$KRUMIRU_RUNTIME" ] && KRUMIRU_RUNTIME="podman+krun"

  # Check if the runtime is valid.
  case "$KRUMIRU_RUNTIME" in
    msb)
      check_command msb
      # To read the state of sandboxes and jobs, see _msb_job.
      check_command jq
      ;;
    podman*)
      _microvm_runtime_linux
      check_command podman
      check_command "$(_podman_runtime)"
      ;;
    krunvm)
      _microvm_runtime_linux
      check_command krunvm
      check_command buildah
      if [ -z "$KRUMIRU_STORAGE" ]; then
        KRUMIRU_STORAGE="$(mktemp -d)"
      fi
      ;;
    *)
      error "Unknown microVM runtime: $KRUMIRU_RUNTIME"
      ;;
  esac
}


# List all microVMs.
microvm_list() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime
  case "$KRUMIRU_RUNTIME" in
    podman*)
      podman ps -a --format "{{.Names}}"
      ;;
    msb)
      msb list -q
      ;;
    krunvm)
      run_krunvm list
      ;;
  esac
}


# File, inside msb sandboxes, holding the PID of the entrypoint run by
# microvm_run. msb stop powers the sandbox off right after signalling its
# processes, so the entrypoint is signalled through this PID instead, and given
# time to clean up, e.g. unregister the runner.
_MSB_PIDFILE=/run/krumiru.pid

# Succeed when the sandbox passed as an argument is running. msb exec boots
# stopped sandboxes, so check this before executing anything in them. Use the
# JSON output, its text output is meant for humans.
_msb_running() {
  _msb_status=$(msb inspect --format json "$1" 2>/dev/null | jq -r '.status // empty' || true)
  [ "$(to_lower "$_msb_status")" = "running" ]
}

# Print the field passed as the third argument, e.g. state or exit_code, of the
# job passed as the second argument, in the sandbox passed as the first one.
# Print nothing when the job is unknown, e.g. the sandbox was stopped. Fail when
# the jobs cannot be listed: the state of the job is then unknown.
_msb_job() {
  msb jobs -a --format json "$1" 2>/dev/null |
    jq -r --arg id "$2" --arg field "$3" \
      '.items[]? | select(.id == $id) | .[$field] // empty'
}

# Return 0 when a job, i.e. the entrypoint, runs in the sandbox passed as an
# argument, 1 when not, and 2 when unknown, i.e. its jobs cannot be listed. The
# sandbox runs no other jobs.
_msb_entrypoint_running() {
  _msb_running "$1" || return 1
  _msb_jobs=$(msb jobs --format json "$1" 2>/dev/null |
                jq -r '.items[]? | select(.state == "running") | .id') || return 2
  [ -n "$_msb_jobs" ]
}

# Send the signal passed as the second argument, e.g. TERM, to the entrypoint
# of the sandbox passed as the first argument. Succeed when it was signalled.
# Try when it is unknown whether the entrypoint runs.
_msb_signal() {
  _msb_rc=0
  _msb_entrypoint_running "$1" || _msb_rc=$?
  [ "$_msb_rc" = 1 ] && return 1
  msb exec --no-stdin "$1" -- sh -c "kill -$2 \"\$(cat '$_MSB_PIDFILE')\"" >/dev/null 2>&1
}

# Wait for the entrypoint of the sandbox passed as the first argument to end,
# at most the number of seconds passed as the second argument, when given. Fail
# on timeout. Keep waiting while it is unknown whether the entrypoint runs.
_msb_wait_entrypoint() {
  _waited=0
  while :; do
    _msb_rc=0
    _msb_entrypoint_running "$1" || _msb_rc=$?
    [ "$_msb_rc" = 1 ] && return 0
    if [ -n "${2:-}" ] && [ "$_waited" -ge "$2" ]; then
      return 1
    fi
    sleep 1
    _waited=$((_waited+1))
  done
}

# Create, and boot, an idle sandbox for the image passed as an argument, from
# the options parsed by microvm_run. The image command is not started.
_msb_create() {
  KRUMIRU_IMAGE=$1
  # Note: reset arguments!
  set -- \
    --name "$KRUMIRU_NAME" \
    --dns-nameserver "$KRUMIRU_DNS" \
    --net "$KRUMIRU_MSB_NET"
  if [ -n "$KRUMIRU_MSB_NET_RULE" ]; then
    set -- "$@" --net-rule "$KRUMIRU_MSB_NET_RULE"
  fi
  if [ "$KRUMIRU_CPUS" != "0" ]; then
    set -- "$@" --cpus "$KRUMIRU_CPUS"
  fi
  if [ "$KRUMIRU_MEM" != "0" ]; then
    set -- "$@" --memory "${KRUMIRU_MEM}M"
  fi
  if [ -n "$KRUMIRU_VOLS" ]; then
    while IFS= read -r mount || [ -n "$mount" ]; do
      if [ -n "$mount" ]; then
        _mc_vol=$(mount_msb_volume "$mount") || { unset _mc_vol; return 1; }
        set -- "$@" "${_mc_vol%% *}" "${_mc_vol#* }"
      fi
    done <<EOF
$(printf %s\\n "$KRUMIRU_VOLS")
EOF
    unset _mc_vol
  fi
  verbose "Creating sandbox '${KRUMIRU_NAME}' from $KRUMIRU_IMAGE"
  trace "Running: msb create $* $KRUMIRU_IMAGE"
  msb create "$@" "$KRUMIRU_IMAGE"
}


_krunvm_create() {
  KRUMIRU_IMAGE=$1
  verbose "Creating microVM '${KRUMIRU_NAME}', $KRUMIRU_CPUS vCPUs, ${KRUMIRU_MEM}M memory"
  # Note: reset arguments!
  set -- \
    --cpus "$KRUMIRU_CPUS" \
    --mem "$KRUMIRU_MEM" \
    --dns "$KRUMIRU_DNS" \
    --name "$KRUMIRU_NAME"
  if [ -n "$KRUMIRU_VOLS" ]; then
    while IFS= read -r mount || [ -n "$mount" ]; do
      if [ -n "$mount" ]; then
        _kc_vol=$(mount_dir_volume "$mount") || { unset _kc_vol; return 1; }
        if glob_match "$_kc_vol" ':*'; then
          error "Mount of '%s' has no source, krunvm needs a host directory" "${_kc_vol#:}"
        fi
        # krunvm has no named volumes: it reads a bare name as a relative path.
        if [ -f "${_kc_vol%%:*}" ]; then
          error "Mount source '%s' is a file, krunvm needs a host directory" "${_kc_vol%%:*}"
        fi
        set -- "$@" --volume "$_kc_vol"
      fi
    done <<EOF
$(printf %s\\n "$KRUMIRU_VOLS")
EOF
    unset _kc_vol
  fi
  run_krunvm create "$KRUMIRU_IMAGE" "$@"
}

# Run the image passed as the first argument in a msb sandbox, with the other
# arguments passed to the entrypoint, as set by microvm_run. Without a
# terminal, msb run only prints the output of its command once it has ended.
# msb exec --stream relays output as it comes, but kills its command with
# SIGKILL when interrupted, e.g. ctrl+c, so the runner cannot unregister.
# Instead, boot an idle sandbox, and run the entrypoint in it as a detached job,
# which lives on its own. Relay its output as it comes with msb logs, and get
# its exit status from msb jobs, as msb wait does not report it.
_msb_run() {
  _msb_create "$1" || return
  shift
  verbose "Starting entrypoint $KRUMIRU_ENTRYPOINT in sandbox '${KRUMIRU_NAME}'"
  trace "Running: msb exec -d --no-stdin $KRUMIRU_NAME -- $KRUMIRU_ENTRYPOINT $*"
  # Record the PID of the entrypoint, to signal it from microvm_stop. exec
  # keeps the PID of the wrapper shell.
  # shellcheck disable=SC2016 # Expanded by the shell in the sandbox
  _msr_job=$(msb exec -d --no-stdin "$KRUMIRU_NAME" -- \
              sh -c 'echo "$$" > "$0" && exec "$@"' "$_MSB_PIDFILE" \
                "$KRUMIRU_ENTRYPOINT" "$@" </dev/null) || { set -- "$?"; unset _msr_job; return "$1"; }
  debug "Entrypoint runs as job $_msr_job"
  # Replays output from the start, and ends with the job, or the sandbox.
  _msr_status=0
  msb logs -f --job "$_msr_job" "$KRUMIRU_NAME" || _msr_status=$?
  # The state of the job might lag behind the end of its output: check it a few
  # times before deciding that it still runs. A failed query leaves the state
  # unknown, and is retried as well.
  _msr_tries=0
  _msr_state=$(_msb_job "$KRUMIRU_NAME" "$_msr_job" state) || _msr_state=unknown
  while { [ "$_msr_state" = "running" ] || [ "$_msr_state" = "unknown" ]; } && [ "$_msr_tries" -lt 5 ]; do
    sleep 0.2
    _msr_tries=$((_msr_tries+1))
    _msr_state=$(_msb_job "$KRUMIRU_NAME" "$_msr_job" state) || _msr_state=unknown
  done
  if [ "$_msr_state" = "running" ] || [ "$_msr_state" = "unknown" ]; then
    # msb logs was interrupted, e.g. ctrl+c, or the end of the job cannot be
    # confirmed. Leave the entrypoint running, for the caller to terminate it
    # through microvm_stop or microvm_wait, and let it clean up.
    debug "Entrypoint of sandbox '${KRUMIRU_NAME}' still running, or in an unknown state ($_msr_state)"
    if [ "$_msr_status" = 0 ]; then _msr_status=1; fi
  else
    # The job has ended, or the sandbox was stopped, and the job is gone.
    _msr_code=$(_msb_job "$KRUMIRU_NAME" "$_msr_job" exit_code || true)
    # return only takes 0-255: larger codes could wrap to a success.
    if glob_match "$_msr_code" '' '*[!0-9]*' || ! [ "$_msr_code" -le 255 ] 2>/dev/null; then
      _msr_status=1
    else
      _msr_status=$_msr_code
    fi
    # The sandbox idles once the entrypoint has ended. Stop it, so that it ends
    # as with msb run. Nothing runs in it anymore: there is no need to wait. It
    # might also already be stopped or removed.
    if ! msb stop -f "$KRUMIRU_NAME" >/dev/null 2>&1; then
      debug "Sandbox '${KRUMIRU_NAME}' already stopped"
    fi
  fi
  set -- "$_msr_status"
  unset _msr_job _msr_status _msr_tries _msr_state _msr_code
  return "$1"
}

# Run the image passed as the first argument in a podman container, with the
# other arguments passed to the entrypoint, as set by microvm_run.
_podman_run() {
  set -- \
    --runtime "$(_podman_runtime)" \
    --rm \
    --tty \
    --name "$KRUMIRU_NAME" \
    --cpus "$KRUMIRU_CPUS" \
    --memory "${KRUMIRU_MEM}m" \
    --dns "$KRUMIRU_DNS" \
    --entrypoint "$KRUMIRU_ENTRYPOINT" \
    "$@"
  if [ -n "$KRUMIRU_VOLS" ]; then
    while IFS= read -r _pr_mount || [ -n "$_pr_mount" ]; do
      if [ -n "$_pr_mount" ]; then
        _pr_vol=$(mount_dir_volume "$_pr_mount") || { unset _pr_mount _pr_vol _pr_dst _pr_opts; return 1; }
        if glob_match "$_pr_vol" ':*'; then
          # No source: an anonymous volume, which needs no relabelling. podman
          # would read DEST:OPTIONS as SRC:DEST: pass ro through --mount
          # instead.
          _pr_vol=${_pr_vol#:}
          _pr_dst=${_pr_vol%%:*}
          _pr_opts=
          [ "$_pr_vol" != "$_pr_dst" ] && _pr_opts=${_pr_vol#*:}
          if glob_match ",$_pr_opts," '*,ro,*'; then
            set -- --mount "type=volume,destination=${_pr_dst},ro=true" "$@"
          else
            set -- --volume "$_pr_dst" "$@"
          fi
        elif [ -z "$(printf %s\\n "$_pr_vol"|cut -d ':' -f 3)" ]; then
          set -- --volume "${_pr_vol}:Z,rw" "$@"
        else
          set -- --volume "${_pr_vol}" "$@"
        fi
      fi
    done <<EOF
$(printf %s\\n "$KRUMIRU_VOLS")
EOF
    unset _pr_mount _pr_vol _pr_dst _pr_opts
  fi
  verbose "Starting container '${KRUMIRU_NAME}' with entrypoint $KRUMIRU_ENTRYPOINT"
  trace "Running: podman run $*"
  podman run "$@"
}

# Run the image passed as the first argument in a krunvm microVM, with the
# other arguments passed to the entrypoint, as set by microvm_run. The PID of
# krunvm is kept in KRUMIRU_PID, and in the storage, for microvm_stop.
_krunvm_run() {
  _krunvm_create "$1"
  shift

  verbose "Starting microVM '${KRUMIRU_NAME}' with entrypoint $KRUMIRU_ENTRYPOINT"
  _kr_optstate=$(set +o)
  set -m; # Disable job control
  run_krunvm start "$KRUMIRU_NAME" "$KRUMIRU_ENTRYPOINT" -- "$@" </dev/null &
  KRUMIRU_PID=$!
  eval "$_kr_optstate"; # Restore options
  unset _kr_optstate
  printf %d\\n "$KRUMIRU_PID" > "${KRUMIRU_STORAGE}/${KRUMIRU_NAME}.pid"
  verbose "Started microVM '$KRUMIRU_NAME' with PID $KRUMIRU_PID"
  wait "$KRUMIRU_PID"
  KRUMIRU_PID=
}


microvm_run() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime

  OPTIND=1
  KRUMIRU_CPUS=0
  KRUMIRU_MEM=0
  KRUMIRU_DNS="1.1.1.1"
  KRUMIRU_NAME=""
  KRUMIRU_VOLS=""
  KRUMIRU_ENTRYPOINT=""
  while getopts ":c:d:e:m:n:v:" _opt; do
    case "$_opt" in
      c) # Number of CPUs
        KRUMIRU_CPUS="$OPTARG";;
      d) # DNS Server
        KRUMIRU_DNS="$OPTARG";;
      e) # Entrypoint
        KRUMIRU_ENTRYPOINT="$OPTARG";;
      m) # Memory in Mb
        KRUMIRU_MEM="$OPTARG";;
      n) # Name of container/VM
        KRUMIRU_NAME="$OPTARG";;
      v) # Volumes to mount
        if [ -z "$KRUMIRU_VOLS" ]; then
          KRUMIRU_VOLS="$OPTARG"
        else
          KRUMIRU_VOLS="$(printf %s\\n%s\\n "$KRUMIRU_VOLS" "$OPTARG")"
        fi;;
      ?)
        error "-%s is an unrecognised option, or misses its argument" "$OPTARG";;
    esac
  done
  shift $((OPTIND-1))
  if [ "$#" -lt 1 ]; then
    error "No image specified"
  fi
  [ -z "$KRUMIRU_NAME" ] && error "No name specified for microVM"

  case "$KRUMIRU_RUNTIME" in
    msb)
      _msb_run "$@"
      ;;
    podman*)
      _podman_run "$@"
      ;;
    krunvm)
      _krunvm_run "$@"
      ;;
    *)
      error "Unknown microVM runtime: $KRUMIRU_RUNTIME"
      ;;
  esac
}


microvm_wait() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No name specified"
  fi

  case "$KRUMIRU_RUNTIME" in
    msb)
      # The sandbox idles once its entrypoint has ended, and only microvm_run
      # stops it then, which might have been interrupted. Wait for the
      # entrypoint instead, and stop the sandbox once it has ended.
      _msb_wait_entrypoint "$1"
      if _msb_running "$1"; then
        msb stop -f "$1" >/dev/null 2>&1 || true
      fi;;
    podman*)
      podman wait "$1";;
    krunvm)
      KRUMIRU_PID=$(cat "${KRUMIRU_STORAGE}/$1.pid")
      if [ -n "$KRUMIRU_PID" ]; then
        # shellcheck disable=SC2046 # We want to wait for all children
        waitpid $(ps_tree "$KRUMIRU_PID"|tac)
        KRUMIRU_PID=
      fi
      ;;
    *)
      error "Unknown microVM runtime: $KRUMIRU_RUNTIME"
      ;;
  esac
}


# NOTE: we won't be using this much, since we terminate through the .trm file in most cases.
microvm_stop() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No name specified"
  fi

  case "$KRUMIRU_RUNTIME" in
    msb)
      # msb stop powers the sandbox off right after signalling its processes,
      # so they have no time to clean up. As podman stop, send TERM to the
      # entrypoint, and give it some time to end, e.g. unregister the runner.
      if _msb_signal "$1" TERM; then
        verbose "Waiting up to ${KRUMIRU_MSB_STOP_TIMEOUT}s for the entrypoint of sandbox '$1' to end"
        if ! _msb_wait_entrypoint "$1" "$KRUMIRU_MSB_STOP_TIMEOUT"; then
          warn "Entrypoint of sandbox '$1' did not end within ${KRUMIRU_MSB_STOP_TIMEOUT}s, stopping the sandbox"
        fi
      fi
      # Without a timeout, msb stop waits forever. Give the sandbox the same
      # grace period as podman, then kill it.
      if ! msb stop -t "$KRUMIRU_MSB_STOP_TIMEOUT" "$1"; then
        warn "Sandbox '$1' did not stop within ${KRUMIRU_MSB_STOP_TIMEOUT}s, killing it"
        msb stop -f "$1"
      fi;;
    podman*)
      # TODO: Specify how long to wait between TERM and KILL?
      podman stop "$1";;
    krunvm)
      KRUMIRU_PID=$(cat "${KRUMIRU_STORAGE}/$1.pid")
      if [ -n "$KRUMIRU_PID" ]; then
        kill_tree "$KRUMIRU_PID"
        # shellcheck disable=SC2046 # We want to wait for all children
        microvm_wait "$1"
        rm -f "${KRUMIRU_STORAGE}/$1.pid" || true
      fi
      ;;
    *)
      error "Unknown microVM runtime: $KRUMIRU_RUNTIME"
      ;;
  esac
}

microvm_delete() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No name specified"
  fi

  case "$KRUMIRU_RUNTIME" in
    msb)
      verbose "Removing sandbox '$1'"
      msb remove -f "$1";;
    podman*)
      verbose "Removing container '$1'"
      podman rm -f "$1";;
    krunvm)
      verbose "Removing microVM '$1'"
      run_krunvm delete "$1"
      ;;
    *)
      error "Unknown microVM runtime: $KRUMIRU_RUNTIME"
      ;;
  esac
}

microvm_pull() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No image name specified"
  fi

  verbose "Pulling image(s) '$*'"
  case "$KRUMIRU_RUNTIME" in
    msb)
      # msb pull takes a single reference. Fail on the first error, as podman.
      for _img; do
        msb pull "$_img" || return
      done;;
    podman*)
      podman pull "$@";;
    krunvm)
      buildah pull "$@";;
    *)
      error "Unknown microVM runtime: $KRUMIRU_RUNTIME"
      ;;
  esac
}

microvm_cleanup() {
  # Use if/then: a bare `[ ] && rm` would return non-zero when there is no
  # storage (podman runtime), and become the exit code of the calling scripts.
  if [ -n "$KRUMIRU_STORAGE" ]; then
    rm -rf "$KRUMIRU_STORAGE"
  fi
}
