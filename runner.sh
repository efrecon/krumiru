#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# This is a readlink -f implementation so this script can (perhaps) run on MacOS
abspath() {
  is_abspath() {
    case "$1" in
      /* | ~*) true;;
      *) false;;
    esac
  }

  if [ -d "$1" ]; then
    ( cd -P -- "$1" && pwd -P )
  elif [ -L "$1" ]; then
    if is_abspath "$(readlink "$1")"; then
      abspath "$(readlink "$1")"
    else
      abspath "$(dirname "$1")/$(readlink "$1")"
    fi
  else
    printf %s\\n "$(abspath "$(dirname "$1")")/$(basename "$1")"
  fi
}

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
RUNNER_ROOTDIR=$( cd -P -- "$(dirname -- "$(command -v -- "$(abspath "$0")")")" && pwd -P )

# shellcheck disable=SC1090 # modules are checked on their own
for module in common env github microvm image mount timer vm; do
  . "$RUNNER_ROOTDIR/lib/$module.sh"
done

# Secrets reach the microVM through the env file or options only: keep them
# away from the commands run from here on, e.g. random_string, podman or msb.
unexport RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET

# Set NAME from the file at NAME_FILE, e.g. a Docker secret, before the defaults
# below. Options are not parsed yet: log as per the environment.
KRUMIRU_LOG=${RUNNER_LOG:-2}
KRUMIRU_VERBOSE=${RUNNER_VERBOSE:-0}
env_from_files "RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET" RUNNER_

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${RUNNER_VERBOSE:=0}"

# Where to send logs
: "${RUNNER_LOG:=2}"

# Name of the OCI image (fully-qualified) to use. You need to have access.
: "${RUNNER_IMAGE:="ghcr.io/efrecon/krumiru-runner-ubuntu:latest"}"

# Seconds between resolutions of the image tag to the digest it points to at the
# registry, when using msb. 0 to resolve before every runner.
: "${RUNNER_REFRESH:="3600"}"

# Number of images (digests) of the repository to keep in the msb cache, when
# the image tag has moved. Older ones are removed, unless still in use. 0 to
# keep all.
: "${RUNNER_KEEP:="2"}"

# Memory to allocate to the VM (in MB). Regular runners use more than the
# default.
: "${RUNNER_MEMORY:="1024"}"

# Number of vCPUs to allocate to the VM. Regular runners use more than the
# default.
: "${RUNNER_CPUS:="2"}"

# DNS to use on the VM. This is the same as the default in krunvm.
: "${RUNNER_DNS:="1.1.1.1"}"

# Host->VM mount points, lines containing pairs of directory mappings separated
# by a colon.
: "${RUNNER_MOUNT:=""}"

# Name of top directory in VM where to host a copy of the root directory of this
# script. When this is set, the runner starter script from that directory will
# be used -- instead of the one already in the OCI image. This option is mainly
# usefull for development and testing.
: "${RUNNER_DIR:=""}"

# GitHub host, e.g. github.com or github.example.com
: "${RUNNER_GITHUB:="github.com"}"

# Group to attach the runner to
: "${RUNNER_GROUP:="Default"}"

# Comma separated list of labels to attach to the runner (good defaults will be used if empty)
: "${RUNNER_LABELS:=""}"

# Pool of the runner, added to its labels: lowercase letters and digits only.
# Set by the orchestrator, from the name of the pool, see ORCHESTRATOR_POOLS.
: "${RUNNER_POOL:=""}"

# Name of the user to run the runner as, defaults to root. User must exist.
: "${RUNNER_USER:="runner"}"

# Scope of the runner, one of: repo, org or enterprise
: "${RUNNER_SCOPE:="repo"}"

# Name of organisation, enterprise or repo to attach the runner to, when
# relevant scope.
: "${RUNNER_PRINCIPAL:=""}"

# PAT to acquire runner token with
: "${RUNNER_PAT:=""}"

# Should the runner auto-update
: "${RUNNER_UPDATE:="0"}"

# Prefix to use for the VM names. The VM name will be $RUNNER_PREFIX-xxx
: "${RUNNER_PREFIX:="krumiru"}"

# Location (at host) where to place environment files for each run.
: "${RUNNER_ENVIRONMENT:=""}"

# How runners are registered: jit for ephemeral runners from a just-in-time
# configuration that this script requests, so the PAT never reaches the microVM.
# 1 (or true) for ephemeral runners that request a registration token with the
# PAT, from the microVM. 0 (or false) for persistent runners, as with 1. There
# is no CLI option for this, since the much preferred behaviour is jit.
: "${RUNNER_EPHEMERAL:="jit"}"

# Distribution of the image, which names runners and labels them, as the
# entrypoint does from the os-release of the image. Defaults to the name of the
# image, e.g. ubuntu for krumiru-runner-ubuntu. jit only.
: "${RUNNER_DISTRO:=""}"

# Number of times to repeat the runner loop
: "${RUNNER_REPEAT:="-1"}"

# Secret to be used to request for loop end. Good default is a random string.
: "${RUNNER_SECRET:="$(random_string)"}"

# Lifetime of each runner, in seconds: terminate it after that long, and start
# a new one. Empty for never, the good default.
: "${RUNNER_TERMINATE:=""}"

# Runtime to use when managing microVMs.
: "${RUNNER_RUNTIME:=""}"


# shellcheck disable=SC2034 # Used in sourced scripts
KRUMIRU_DESCR="Create runners forever in microVMs, the identifier of the runner follows the options"


while getopts ":c:d:D:g:G:i:l:L:m:M:p:k:r:R:s:S:T:u:UVvh" opt; do
  case "$opt" in
    c) # Number of CPUs to allocate to the VM
      RUNNER_CPUS="$OPTARG";;
    d) # DNS server to use in VM
      RUNNER_DNS=$OPTARG;;
    D) # Local top VM directory where to host a copy of the root directory of this script (for dev and testing).
      RUNNER_DIR=$OPTARG;;
    g) # GitHub host, e.g. github.com or github.example.com
      RUNNER_GITHUB="$OPTARG";;
    G) # Group to attach the runner to
      RUNNER_GROUP="$OPTARG";;
    i) # Name of the OCI image (fully-qualified) to use. You need to have access.
      RUNNER_IMAGE="$OPTARG";;
    l) # Where to send logs
      RUNNER_LOG="$OPTARG";;
    L) # Comma separated list of labels to attach to the runner
      RUNNER_LABELS="$OPTARG";;
    m) # Memory to allocate to the VM
      RUNNER_MEMORY="$OPTARG";;
    M) # Mount into the VM <host dir>:<vm dir>[:<options>], add kind=disk for an ext4 disk (msb)
      if [ -z "$RUNNER_MOUNT" ]; then
        RUNNER_MOUNT="$OPTARG"
      else
        RUNNER_MOUNT="$(printf %s\\n%s\\n "$RUNNER_MOUNT" "$OPTARG")"
      fi;;
    p) # Principal to authorise the runner for, name of repo, org or enterprise
      RUNNER_PRINCIPAL="$OPTARG";;
    k) # Lifetime of each runner in seconds, terminate it then and start a new one
      RUNNER_TERMINATE="$OPTARG";;
    r) # Number of times to repeat the runner loop
      RUNNER_REPEAT="$OPTARG";;
    R) # Runtime to use when managing microVMs: msb, podman+krun or krunvm. Empty==first available
      RUNNER_RUNTIME="$OPTARG";;
    s) # Scope of the runner, one of repo, org or enterprise
      RUNNER_SCOPE="$OPTARG";;
    S) # Secret to be used to request for loop end
      RUNNER_SECRET="$OPTARG";;
    T) # Authorization token at the GitHub API to acquire runner token with
      RUNNER_PAT="$OPTARG";;
    u) # User to run the runner as
      RUNNER_USER="$OPTARG";;
    U) # Turn on auto-updating of the runner
      RUNNER_UPDATE=1;;
    V) # Print version and exit
      printf %s\\n "$KRUMIRU_VERSION"; exit 0;;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      RUNNER_VERBOSE=$((RUNNER_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "RUNNER";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUMIRU_LOG=$RUNNER_LOG KRUMIRU_VERBOSE=$RUNNER_VERBOSE

# Identifier of the runner loop, the first argument, e.g. large-1 from the
# orchestrator. It starts the identifiers of the runners, and tags the logs.
RUNNER_LOOP_ID=${1:-"0"}
if [ -n "${RUNNER_LOOP_ID:-}" ]; then
  KRUMIRU_BIN=$(basename "$0")
  KRUMIRU_BIN="${KRUMIRU_BIN%.sh}-$RUNNER_LOOP_ID"
fi

# Name of the root directory in the VM where to map environment and
# synchronisation files.
# shellcheck disable=SC2034 # read by lib/vm.sh
RUNNER_VM_ENVDIR="_environment"

[ -z "$RUNNER_PAT" ] && error "You need to specify a PAT to acquire the runner token with"
check_positive_number "$RUNNER_CPUS" "Number of vCPUs"
check_positive_number "$RUNNER_MEMORY" "Memory (in MB)"
check_number "$RUNNER_REFRESH" "Image refresh period (in seconds)"
check_number "$RUNNER_KEEP" "Number of images to keep"
if [ -n "$RUNNER_TERMINATE" ]; then
  check_positive_number "$RUNNER_TERMINATE" "Runner lifetime (in seconds)"
fi
# Letters spelled out: ranges such as a-z follow the locale, and match uppercase in some, e.g. on macOS.
if glob_match "$RUNNER_POOL" '*[!abcdefghijklmnopqrstuvwxyz0123456789]*'; then
  error "Invalid pool name '%s', only lowercase letters and digits are allowed" "$RUNNER_POOL"
fi
if ! mode=$(ephemeral_mode "$RUNNER_EPHEMERAL"); then
  error "Invalid RUNNER_EPHEMERAL '%s', must be jit, true or false" "$RUNNER_EPHEMERAL"
fi
RUNNER_EPHEMERAL=$mode

# JIT runners are registered from here: their name and labels cannot come from
# the os-release of the image, as when the entrypoint registers them. Resolve
# what does not change between runners once.
if [ "$RUNNER_EPHEMERAL" = "jit" ]; then
  check_command curl
  check_command jq
  if [ -n "${RUNNER_TOKEN:-}" ]; then
    warn "RUNNER_TOKEN is replaced by the JIT configuration of each runner"
  fi
  if [ -z "$RUNNER_DISTRO" ]; then
    # Up to the tag or digest, e.g. ubuntu from ghcr.io/o/krumiru-runner-ubuntu:v1
    image=${RUNNER_IMAGE##*/}
    image=${image%%[:@]*}
    if glob_match "$image" 'krumiru-runner-?*'; then
      RUNNER_DISTRO=${image#krumiru-runner-}
    fi
  fi
  # Same defaults as the entrypoint, and the labels that config.sh would add.
  RUNNER_JIT_LABELS=${RUNNER_LABELS:-"krun${RUNNER_DISTRO:+",$RUNNER_DISTRO"}"}
  if [ -n "$RUNNER_POOL" ] && ! glob_match ",${RUNNER_JIT_LABELS}," "*,${RUNNER_POOL},*"; then
    RUNNER_JIT_LABELS="${RUNNER_JIT_LABELS%,},${RUNNER_POOL}"
  fi
  case "$(uname -m)" in
    x86_64 | amd64) RUNNER_JIT_LABELS="self-hosted,Linux,X64,${RUNNER_JIT_LABELS}";;
    aarch64 | arm64) RUNNER_JIT_LABELS="self-hosted,Linux,ARM64,${RUNNER_JIT_LABELS}";;
    *) RUNNER_JIT_LABELS="self-hosted,Linux,${RUNNER_JIT_LABELS}";;
  esac
  if ! RUNNER_JIT_GROUP=$(github_group_id); then
    error "Cannot resolve runner group %s" "$RUNNER_GROUP"
  fi
  # Identifier at GitHub of the runner of the current microVM, see jit_delete.
  RUNNER_JIT_ID=
fi

# Decide which runner.sh implementation (this is the "entrypoint" of the
# microVM) to use: the one from the mount point, or the built-in one.
# shellcheck disable=SC2034 # read by lib/vm.sh
if [ -z "$RUNNER_DIR" ]; then
  RUNNER_ENTRYPOINT=/opt/krumiru/bin/entrypoint.sh
else
  check_command "${RUNNER_ROOTDIR}/docker/runner/entrypoint.sh"
  RUNNER_ENTRYPOINT=${RUNNER_DIR%/}/docker/runner/entrypoint.sh
fi

# Pass the runtime to the microvm script
microvm_runtime "$RUNNER_RUNTIME"

# Check mounts once, not before every runner: they do not change.
if [ -n "$RUNNER_MOUNT" ]; then
  while IFS= read -r mount || [ -n "$mount" ]; do
    if [ -n "$mount" ]; then
      mount_check "$mount"
    fi
  done <<EOF
$(printf %s\\n "$RUNNER_MOUNT")
EOF
fi


# Remove the JIT runner of the last microVM from GitHub, when it never got a job.
# GitHub removes the others after their job: they are already gone.
jit_delete() {
  if [ -n "${RUNNER_JIT_ID:-}" ]; then
    debug "Removing runner %s from GitHub, unless already gone" "$RUNNER_JIT_ID"
    if ! github_runner_delete "$RUNNER_JIT_ID"; then
      warn "Cannot remove runner %s from GitHub" "$RUNNER_JIT_ID"
    fi
    RUNNER_JIT_ID=
  fi
}


cleanup() {
  # Reset the EXIT trap to avoid recursive calls during cleanup
  trap '' EXIT
  timer_cancel

  # If there is a VM, terminate and delete it.
  if [ -n "${RUNNER_ID:-}" ]; then
    # Terminate the VM gracefully, giving it a chance to stop on its own.
    vm_terminate "$RUNNER_ID"

    # The microVM runs in the background, see vm_run. Now that it has been
    # terminated, wait for that process to end, at most 30 seconds, so it
    # does not outlive this script, e.g. printing after it has exited.
    if [ -n "${KRUMIRU_VM_PID:-}" ]; then
      ( sleep 30; kill "$KRUMIRU_VM_PID" 2>/dev/null ) &
      _watchdog=$!
      wait "$KRUMIRU_VM_PID" 2>/dev/null || true
      kill_background "$_watchdog"
    fi

    # Ensure the microVM has been deleted before continuing.
    vm_delete "$RUNNER_ID"
  fi
  jit_delete

  timer_cleanup
  microvm_cleanup
}

# Arrange to clean up the runner and its microVM on script exit.
trap cleanup EXIT

# Exit on signals, so the EXIT trap runs.
trap 'exit 130' INT
trap 'exit 143' TERM

# With a lifetime, create the directory where the timer marks the runners it
# stops, see timer_settle. Create it after setting the EXIT trap, since the
# trap removes it.
if [ -n "$RUNNER_TERMINATE" ]; then
  timer_init
fi


iteration=0
# Image (reference) to run, and when it was last resolved, see RUNNER_REFRESH.
RUNNER_IMAGE_RUN=$RUNNER_IMAGE
resolved=
# Image for which old images were last removed, see RUNNER_KEEP.
pruned=
while true; do
  # msb never refreshes a cached tag: run the image by its digest, resolved
  # from time to time, so new versions of the tag get downloaded.
  if [ "$KRUMIRU_RUNTIME" = "msb" ]; then
    now=$(date +%s)
    if [ -z "$resolved" ] || [ "$((now - resolved))" -ge "$RUNNER_REFRESH" ]; then
      image=$(image_resolve "$RUNNER_IMAGE")
      if [ "$image" != "$RUNNER_IMAGE_RUN" ]; then
        verbose "Running $RUNNER_IMAGE as $image"
      fi
      RUNNER_IMAGE_RUN=$image
      # Only wait for the next refresh period when resolution succeeded, i.e.
      # retry before next runner when falling back to the (cached) tag.
      if glob_match "$image" '*@sha256:*'; then
        resolved=$now
      fi
    fi
  fi

  # Prefetch, since this might take time and we want to be ready to count away
  # download time from the termination setting.
  microvm_pull "$RUNNER_IMAGE_RUN"

  # Once a new image has been pulled, remove old ones, keeping the latest.
  # Failing to list images is not an error: pruning is retried at next loop.
  if [ "$RUNNER_IMAGE_RUN" != "$pruned" ] && image_prune "$RUNNER_IMAGE_RUN" "$RUNNER_KEEP"; then
    pruned=$RUNNER_IMAGE_RUN
  fi

  RUNNER_ID="${RUNNER_LOOP_ID}-$(random_string)"

  # Register the runner from here, and only pass its configuration to the
  # microVM, in place of the PAT. Name and work directory as per the entrypoint.
  if [ "$RUNNER_EPHEMERAL" = "jit" ]; then
    RUNNER_NAME="${RUNNER_DISTRO:+"${RUNNER_DISTRO}-"}krun-${RUNNER_ID}"
    verbose "Registering $RUNNER_SCOPE runner '$RUNNER_NAME' for $RUNNER_PRINCIPAL"
    if ! jit=$(github_jitconfig "$RUNNER_NAME" "$RUNNER_JIT_LABELS" "$RUNNER_JIT_GROUP" "/_work/${RUNNER_NAME}/work"); then
      error "Cannot create the JIT configuration of runner %s" "$RUNNER_NAME"
    fi
    RUNNER_JIT_ID=${jit%% *}
    RUNNER_TOKEN=${jit#* }
    jit=
  fi

  # Terminate the runner in xx seconds, the loop then starts a new one. This
  # keeps runners waiting for jobs "warm" and actualised (as per the pull
  # above), and is used for demo purposes. Start the timer once the identifier
  # of the runner is known, and cancel it when the runner ends before.
  if [ -n "$RUNNER_TERMINATE" ]; then
    verbose "Terminating runner in $RUNNER_TERMINATE seconds"
    timer_start "$RUNNER_TERMINATE" vm_expire "$RUNNER_ID"
  fi

  # Run the runner until its microVM ends, cancel its lifetime timer, and remove
  # the microVM.
  vm_run "${RUNNER_ID}"
  timer_cancel
  vm_delete "${RUNNER_ID}"
  jit_delete

  # Remember the ID for the break file check below.
  last_id=$RUNNER_ID
  RUNNER_ID=

  # Stop the loop when the entrypoint left a .brk file holding the secret, e.g.
  # after a termination signal in the microVM.
  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    brkfile="${RUNNER_ENVIRONMENT}/${last_id}.brk"
    # Remove a lifetime request the runner ended before handling.
    rm -f "${RUNNER_ENVIRONMENT}/${last_id}.xpr"
    if [ -f "$brkfile" ]; then
      break=$(cat "$brkfile")
      rm -f "$brkfile"
      if [ "$break" = "$RUNNER_SECRET" ]; then
        verbose "Break file found, stopping runner loop"
        break
      else
        warn "Break file found at $brkfile, but it does not match the secret"
      fi
    fi
  fi

  # Continue iterating until the maximum number of iterations is reached.
  if [ "$RUNNER_REPEAT" -gt 0 ]; then
    iteration=$((iteration+1))
    if [ "$iteration" -ge "$RUNNER_REPEAT" ]; then
      verbose "Reached maximum number of iterations ($RUNNER_REPEAT)"
      break
    fi
  fi
done
