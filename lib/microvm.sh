#!/bin/sh

# This implements an API to manage microVMs using msb (microsandbox), krunvm
# and podman.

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


# Print the comma-separated mount options passed as the first argument, without
# kind=disk and the options matching any of the other arguments, globs.
_microvm_mount_opts() {
  _mmo_list=$1
  _mmo_kept=
  shift
  for _mmo_opt in $(printf %s\\n "$_mmo_list" | tr ',' ' '); do
    if [ "$_mmo_opt" = "kind=disk" ]; then
      continue
    elif glob_match "$_mmo_opt" "$@"; then
      debug "Dropping unsupported mount option '%s'" "$_mmo_opt"
    else
      _mmo_kept="${_mmo_kept:+"${_mmo_kept},"}$_mmo_opt"
    fi
  done
  printf %s\\n "$_mmo_kept"
  unset _mmo_list _mmo_kept _mmo_opt
}


# Translate a podman-style mount specification, SRC:DEST[:OPTIONS], into the
# msb flag and the specification for it, printed on one line, separated by a
# space. msb accepts ro and rw, but rejects the SELinux relabelling options z
# and Z, which are dropped. msb reads a SRC that is not a path as a named
# volume: relative SRCs that exist on the host are made absolute. The kind=disk
# option opts in for an ext4 disk, mounted over virtio-blk rather than virtiofs,
# e.g. for extended attributes: a disk image when SRC is a path (/, ./ or ../),
# a named disk volume when SRC is a bare name, and a disk private to the sandbox
# when SRC is empty.
_msb_volume() {
  _mv_src=${1%%:*}
  _mv_rest=${1#*:}
  _mv_dst=${_mv_rest%%:*}
  _mv_opts=
  [ "$_mv_rest" != "$_mv_dst" ] && _mv_opts=${_mv_rest#*:}
  _mv_disk=0
  glob_match ",$_mv_opts," '*,kind=disk,*' && _mv_disk=1
  # msb rejects the SELinux relabelling options.
  _mv_opts=$(_microvm_mount_opts "$_mv_opts" z Z)
  # A disk is a host file only when given as a path: a bare word names a
  # volume, even when a file or directory of that name exists here.
  if [ -n "$_mv_src" ] && ! glob_match "$_mv_src" '/*'; then
    if [ "$_mv_disk" = 1 ]; then
      if glob_match "$_mv_src" './*' '../*'; then
        _mv_src="$(pwd -P)/${_mv_src#./}"
      fi
    elif [ -e "$_mv_src" ]; then
      _mv_src="$(pwd -P)/${_mv_src#./}"
    fi
  fi
  # Pick the msb flag from the mount kind, refuse sources that are not images.
  if [ "$_mv_disk" = 0 ]; then
    if ! glob_match "$_mv_src" '/*'; then
      warn "Mount source '%s' is not a host path, msb will use it as a named volume" "$_mv_src"
    fi
    printf -- '--volume %s:%s%s\n' "$_mv_src" "$_mv_dst" "${_mv_opts:+":$_mv_opts"}"
  elif [ -z "$_mv_src" ]; then
    printf -- '--mount-owned %s:kind=disk%s\n' "$_mv_dst" "${_mv_opts:+",$_mv_opts"}"
  elif ! glob_match "$_mv_src" '/*'; then
    printf -- '--mount-named %s:%s:kind=disk%s\n' "$_mv_src" "$_mv_dst" "${_mv_opts:+",$_mv_opts"}"
  elif ! [ -e "$_mv_src" ]; then
    error "Disk image '%s' not found" "$_mv_src"
  elif [ -d "$_mv_src" ]; then
    error "Mount source '%s' is a directory, it cannot be disk-backed" "$_mv_src"
  elif ! [ -f "$_mv_src" ]; then
    error "Mount source '%s' is not a regular file, only disk images can be mounted" "$_mv_src"
  else
    if glob_match ",$_mv_opts," '*,size=*'; then
      error "Disk image '%s' has a size already, remove size= from its mount" "$_mv_src"
    fi
    printf -- '--mount-disk %s:%s%s\n' "$_mv_src" "$_mv_dst" "${_mv_opts:+":$_mv_opts"}"
  fi
  unset _mv_src _mv_rest _mv_dst _mv_opts _mv_disk
}


# Warn about the mount specification passed as an argument, SRC:DEST[:OPTIONS],
# when it is a named disk volume mounted read-write with msb. Disks are block
# devices: sandboxes writing to the same one at once, e.g. the runners of a
# pool, may corrupt its filesystem.
microvm_check_mount() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime
  [ "$KRUMIRU_RUNTIME" = "msb" ] || return 0
  _mcm_src=${1%%:*}
  _mcm_opts=${1#*:}
  if [ "$_mcm_opts" = "${_mcm_opts#*:}" ]; then
    _mcm_opts=
  else
    _mcm_opts=${_mcm_opts#*:}
  fi
  if [ -n "$_mcm_src" ] \
      && ! glob_match "$_mcm_src" '/*' './*' '../*' \
      && glob_match ",$_mcm_opts," '*,kind=disk,*' \
      && ! glob_match ",$_mcm_opts," '*,ro,*'; then
    warn "Disk volume '%s' is mounted read-write: only one runner at a time may use it, add ro to share it" "$_mcm_src"
  fi
  unset _mcm_src _mcm_opts
}


# Print the mount specification passed as an argument, SRC:DEST[:OPTIONS],
# without the options of disk-backed mounts, for runtimes that only mount
# directories. Fail on disk images, which have no directory equivalent.
_microvm_dir_volume() {
  _mdv_src=${1%%:*}
  _mdv_rest=${1#*:}
  _mdv_dst=${_mdv_rest%%:*}
  _mdv_opts=
  [ "$_mdv_rest" != "$_mdv_dst" ] && _mdv_opts=${_mdv_rest#*:}
  _mdv_disk=0
  glob_match ",$_mdv_opts," '*,kind=disk,*' && _mdv_disk=1
  # Directories have no use for the options only disks understand.
  _mdv_opts=$(_microvm_mount_opts "$_mdv_opts" 'size=*' 'format=*' 'fstype=*')
  # Keep directories, refuse image files, mount other disks as directories.
  if [ "$_mdv_disk" = 0 ]; then
    printf %s\\n "$1"
  elif glob_match "$_mdv_src" '/*' './*' '../*' && [ -f "$_mdv_src" ]; then
    error "Disk image '%s' can only be mounted with the msb runtime" "$_mdv_src"
  else
    warn "Disk-backed mounts need the msb runtime, mounting '%s' as a directory" "$_mdv_dst"
    printf %s:%s%s\\n "$_mdv_src" "$_mdv_dst" "${_mdv_opts:+":$_mdv_opts"}"
  fi
  unset _mdv_src _mdv_rest _mdv_dst _mdv_opts _mdv_disk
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
        _mc_vol=$(_msb_volume "$mount") || { unset _mc_vol; return 1; }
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
        _kc_vol=$(_microvm_dir_volume "$mount") || { unset _kc_vol; return 1; }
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
      # Without a terminal, msb run only prints the output of its command once
      # it has ended. msb exec --stream relays output as it comes, but kills
      # its command with SIGKILL when interrupted, e.g. ctrl+c, so the runner
      # cannot unregister. Instead, boot an idle sandbox, and run the entrypoint
      # in it as a detached job, which lives on its own. Relay its output as it
      # comes with msb logs, and get its exit status from msb jobs, as msb wait
      # does not report it.
      _msb_create "$1" || return
      shift
      verbose "Starting entrypoint $KRUMIRU_ENTRYPOINT in sandbox '${KRUMIRU_NAME}'"
      trace "Running: msb exec -d --no-stdin $KRUMIRU_NAME -- $KRUMIRU_ENTRYPOINT $*"
      # Record the PID of the entrypoint, to signal it from microvm_stop. exec
      # keeps the PID of the wrapper shell.
      # shellcheck disable=SC2016 # Expanded by the shell in the sandbox
      _job=$(msb exec -d --no-stdin "$KRUMIRU_NAME" -- \
              sh -c 'echo "$$" > "$0" && exec "$@"' "$_MSB_PIDFILE" \
                "$KRUMIRU_ENTRYPOINT" "$@" </dev/null) || return
      debug "Entrypoint runs as job $_job"
      # Replays output from the start, and ends with the job, or the sandbox.
      _status=0
      msb logs -f --job "$_job" "$KRUMIRU_NAME" || _status=$?
      # The state of the job might lag behind the end of its output: check it
      # a few times before deciding that it still runs. A failed query leaves
      # the state unknown, and is retried as well.
      _tries=0
      _state=$(_msb_job "$KRUMIRU_NAME" "$_job" state) || _state=unknown
      while { [ "$_state" = "running" ] || [ "$_state" = "unknown" ]; } && [ "$_tries" -lt 5 ]; do
        sleep 0.2
        _tries=$((_tries+1))
        _state=$(_msb_job "$KRUMIRU_NAME" "$_job" state) || _state=unknown
      done
      if [ "$_state" = "running" ] || [ "$_state" = "unknown" ]; then
        # msb logs was interrupted, e.g. ctrl+c, or the end of the job cannot
        # be confirmed. Leave the entrypoint running, for the caller to
        # terminate it through microvm_stop or microvm_wait, and let it clean
        # up.
        debug "Entrypoint of sandbox '${KRUMIRU_NAME}' still running, or in an unknown state ($_state)"
        if [ "$_status" = 0 ]; then _status=1; fi
      else
        # The job has ended, or the sandbox was stopped, and the job is gone.
        _code=$(_msb_job "$KRUMIRU_NAME" "$_job" exit_code || true)
        # return only takes 0-255: larger codes could wrap to a success.
        if glob_match "$_code" '' '*[!0-9]*' || ! [ "$_code" -le 255 ] 2>/dev/null; then
          _status=1
        else
          _status=$_code
        fi
        # The sandbox idles once the entrypoint has ended. Stop it, so that it
        # ends as with msb run. Nothing runs in it anymore: there is no need to
        # wait. It might also already be stopped or removed.
        if ! msb stop -f "$KRUMIRU_NAME" >/dev/null 2>&1; then
          debug "Sandbox '${KRUMIRU_NAME}' already stopped"
        fi
      fi
      return "$_status"
      ;;
    podman*)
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
        while IFS= read -r mount || [ -n "$mount" ]; do
          if [ -n "$mount" ]; then
            _mr_vol=$(_microvm_dir_volume "$mount") || { unset _mr_vol _mr_dst _mr_opts; return 1; }
            if glob_match "$_mr_vol" ':*'; then
              # No source: an anonymous volume, which needs no relabelling.
              # podman would read DEST:OPTIONS as SRC:DEST: pass ro through
              # --mount instead.
              _mr_vol=${_mr_vol#:}
              _mr_dst=${_mr_vol%%:*}
              _mr_opts=
              [ "$_mr_vol" != "$_mr_dst" ] && _mr_opts=${_mr_vol#*:}
              if glob_match ",$_mr_opts," '*,ro,*'; then
                set -- --mount "type=volume,destination=${_mr_dst},ro=true" "$@"
              else
                set -- --volume "$_mr_dst" "$@"
              fi
            elif [ -z "$(printf %s\\n "$_mr_vol"|cut -d ':' -f 3)" ]; then
              set -- --volume "${_mr_vol}:Z,rw" "$@"
            else
              set -- --volume "${_mr_vol}" "$@"
            fi
          fi
        done <<EOF
$(printf %s\\n "$KRUMIRU_VOLS")
EOF
        unset _mr_vol _mr_dst _mr_opts
      fi
      verbose "Starting container '${KRUMIRU_NAME}' with entrypoint $KRUMIRU_ENTRYPOINT"
      trace "Running: podman run $*"
      podman run "$@"
      ;;
    krunvm)
      _krunvm_create "$1"
      shift

      verbose "Starting microVM '${KRUMIRU_NAME}' with entrypoint $KRUMIRU_ENTRYPOINT"
      optstate=$(set +o)
      set -m; # Disable job control
      run_krunvm start "$KRUMIRU_NAME" "$KRUMIRU_ENTRYPOINT" -- "$@" </dev/null &
      KRUMIRU_PID=$!
      eval "$optstate"; # Restore options
      printf %d\\n "$KRUMIRU_PID" > "${KRUMIRU_STORAGE}/${KRUMIRU_NAME}.pid"
      verbose "Started microVM '$KRUMIRU_NAME' with PID $KRUMIRU_PID"
      wait "$KRUMIRU_PID"
      KRUMIRU_PID=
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
