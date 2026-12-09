#!/bin/sh

# This implements just-in-time (JIT) runners: registered from the host before
# their microVM starts, which only gets their configuration, never the PAT.
# Depends on common.sh and github.sh.
#
# This module shares its variables with runner.sh, and only works when sourced
# by it, once they are set: it reads RUNNER_IMAGE, RUNNER_LABELS, RUNNER_POOL,
# RUNNER_GROUP, RUNNER_TOKEN and RUNNER_WORKDIR, if any, and sets RUNNER_DISTRO.
# jit_register sets RUNNER_NAME and RUNNER_TOKEN for lib/vm.sh. jit_register and
# jit_delete must run in the main shell, never in $(...): they keep the runner
# they registered.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Comma-separated labels of the runners, see jit_init.
KRUMIRU_JIT_LABELS=
# Identifier of the runner group of the runners, see jit_init.
KRUMIRU_JIT_GROUP=
# Identifier at GitHub of the runner of the current microVM, see jit_register.
KRUMIRU_JIT_ID=


# Print the label GitHub gives to the architecture of the host, which is also
# the one of the microVMs. Print nothing for an unknown architecture.
_jit_arch_label() {
  case "$(uname -m)" in
    x86_64 | amd64) printf 'X64\n';;
    aarch64 | arm64) printf 'ARM64\n';;
    arm*) printf 'ARM\n';;
  esac
}

# Resolve what does not change between runners: their distribution, labels and
# runner group. The name and labels cannot come from the os-release of the
# image, as when the entrypoint registers runners: the image cannot be read
# before its microVM starts. Fail when the runner group cannot be resolved.
jit_init() {
  check_command curl
  check_command jq
  if [ -n "${RUNNER_TOKEN:-}" ]; then
    warn "RUNNER_TOKEN is replaced by the JIT configuration of each runner"
  fi

  # The distribution names the runner and labels it: rely on the naming of the
  # images of the project, krumiru-runner-<distro>. Other images get none,
  # unless RUNNER_DISTRO is set.
  if [ -z "$RUNNER_DISTRO" ]; then
    # Last path component, up to the tag or digest, e.g. ubuntu from
    # ghcr.io/o/krumiru-runner-ubuntu:v1
    _ji_image=${RUNNER_IMAGE##*/}
    _ji_image=${_ji_image%%[:@]*}
    if glob_match "$_ji_image" 'krumiru-runner-?*'; then
      RUNNER_DISTRO=${_ji_image#krumiru-runner-}
      trace "Distribution detected from image %s: '%s'" "$RUNNER_IMAGE" "$RUNNER_DISTRO"
    fi
  fi

  # Same defaults as the entrypoint, and the labels that config.sh would add.
  _ji_arch=$(_jit_arch_label)
  KRUMIRU_JIT_LABELS="self-hosted,Linux${_ji_arch:+",$_ji_arch"},$(runner_labels "$RUNNER_LABELS" krun "$RUNNER_DISTRO" "$RUNNER_POOL")"
  debug "JIT runners labelled %s" "$KRUMIRU_JIT_LABELS"

  if ! KRUMIRU_JIT_GROUP=$(github_group_id); then
    unset _ji_image _ji_arch
    return 1
  fi
  unset _ji_image _ji_arch
}

# Register the runner which identifier is passed as an argument at GitHub, and
# set RUNNER_NAME and RUNNER_TOKEN, its JIT configuration, for its microVM. Name
# and work directory as per the entrypoint. Fail when GitHub refuses.
jit_register() {
  RUNNER_NAME="${RUNNER_DISTRO:+"${RUNNER_DISTRO}-"}krun-$1"
  verbose "Registering $RUNNER_SCOPE runner '$RUNNER_NAME' for $RUNNER_PRINCIPAL"
  _jr_work=${RUNNER_WORKDIR:-"/_work/${RUNNER_NAME}"}
  if ! _jr_out=$(github_jitconfig "$RUNNER_NAME" "$KRUMIRU_JIT_LABELS" "$KRUMIRU_JIT_GROUP" "${_jr_work%/}/work"); then
    unset _jr_out _jr_work
    return 1
  fi
  KRUMIRU_JIT_ID=${_jr_out%% *}
  RUNNER_TOKEN=${_jr_out#* }
  unset _jr_out _jr_work
}

# Remove the runner of the last microVM from GitHub, when it never got a job.
# GitHub removes the others after their job: they are already gone. Nothing to
# do when no runner was registered, e.g. when not in jit mode.
jit_delete() {
  if [ -n "$KRUMIRU_JIT_ID" ]; then
    debug "Removing runner %s from GitHub, unless already gone" "$KRUMIRU_JIT_ID"
    if ! github_runner_delete "$KRUMIRU_JIT_ID"; then
      warn "Cannot remove runner %s from GitHub" "$KRUMIRU_JIT_ID"
    fi
    KRUMIRU_JIT_ID=
  fi
}
