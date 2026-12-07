#!/bin/sh

# This implements the translation of podman-style mount specifications for the
# microVM runtimes. Depends on common.sh and microvm.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Print the comma-separated mount options passed as the first argument, without
# kind=disk and the options matching any of the other arguments, globs.
_mount_opts() {
  _mo_list=$1
  _mo_kept=
  shift
  for _mo_opt in $(printf %s\\n "$_mo_list" | tr ',' ' '); do
    if [ "$_mo_opt" = "kind=disk" ]; then
      continue
    elif glob_match "$_mo_opt" "$@"; then
      debug "Dropping unsupported mount option '%s'" "$_mo_opt"
    else
      _mo_kept="${_mo_kept:+"${_mo_kept},"}$_mo_opt"
    fi
  done
  printf %s\\n "$_mo_kept"
  unset _mo_list _mo_kept _mo_opt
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
_mount_msb_volume() {
  _mmv_src=${1%%:*}
  _mmv_rest=${1#*:}
  _mmv_dst=${_mmv_rest%%:*}
  _mmv_opts=
  [ "$_mmv_rest" != "$_mmv_dst" ] && _mmv_opts=${_mmv_rest#*:}
  _mmv_disk=0
  glob_match ",$_mmv_opts," '*,kind=disk,*' && _mmv_disk=1
  # msb rejects the SELinux relabelling options.
  _mmv_opts=$(_mount_opts "$_mmv_opts" z Z)
  # A disk is a host file only when given as a path: a bare word names a
  # volume, even when a file or directory of that name exists here.
  if [ -n "$_mmv_src" ] && ! glob_match "$_mmv_src" '/*'; then
    if [ "$_mmv_disk" = 1 ]; then
      if glob_match "$_mmv_src" './*' '../*'; then
        _mmv_src="$(pwd -P)/${_mmv_src#./}"
      fi
    elif [ -e "$_mmv_src" ]; then
      _mmv_src="$(pwd -P)/${_mmv_src#./}"
    fi
  fi
  # Pick the msb flag from the mount kind, refuse sources that are not images.
  if [ "$_mmv_disk" = 0 ]; then
    if ! glob_match "$_mmv_src" '/*'; then
      warn "Mount source '%s' is not a host path, msb will use it as a named volume" "$_mmv_src"
    fi
    printf -- '--volume %s:%s%s\n' "$_mmv_src" "$_mmv_dst" "${_mmv_opts:+":$_mmv_opts"}"
  elif [ -z "$_mmv_src" ]; then
    printf -- '--mount-owned %s:kind=disk%s\n' "$_mmv_dst" "${_mmv_opts:+",$_mmv_opts"}"
  elif ! glob_match "$_mmv_src" '/*'; then
    printf -- '--mount-named %s:%s:kind=disk%s\n' "$_mmv_src" "$_mmv_dst" "${_mmv_opts:+",$_mmv_opts"}"
  elif ! [ -e "$_mmv_src" ]; then
    error "Disk image '%s' not found" "$_mmv_src"
  elif [ -d "$_mmv_src" ]; then
    error "Mount source '%s' is a directory, it cannot be disk-backed" "$_mmv_src"
  elif ! [ -f "$_mmv_src" ]; then
    error "Mount source '%s' is not a regular file, only disk images can be mounted" "$_mmv_src"
  else
    if glob_match ",$_mmv_opts," '*,size=*'; then
      error "Disk image '%s' has a size already, remove size= from its mount" "$_mmv_src"
    fi
    printf -- '--mount-disk %s:%s%s\n' "$_mmv_src" "$_mmv_dst" "${_mmv_opts:+":$_mmv_opts"}"
  fi
  unset _mmv_src _mmv_rest _mmv_dst _mmv_opts _mmv_disk
}


# Warn about the mount specification passed as an argument, SRC:DEST[:OPTIONS],
# when it is a named disk volume mounted read-write with msb. Disks are block
# devices: sandboxes writing to the same one at once, e.g. the runners of a
# pool, may corrupt its filesystem.
mount_check() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime
  [ "$KRUMIRU_RUNTIME" = "msb" ] || return 0
  _mck_src=${1%%:*}
  _mck_opts=${1#*:}
  if [ "$_mck_opts" = "${_mck_opts#*:}" ]; then
    _mck_opts=
  else
    _mck_opts=${_mck_opts#*:}
  fi
  if [ -n "$_mck_src" ] \
      && ! glob_match "$_mck_src" '/*' './*' '../*' \
      && glob_match ",$_mck_opts," '*,kind=disk,*' \
      && ! glob_match ",$_mck_opts," '*,ro,*'; then
    warn "Disk volume '%s' is mounted read-write: only one runner at a time may use it, add ro to share it" "$_mck_src"
  fi
  unset _mck_src _mck_opts
}


# Print the mount specification passed as an argument, SRC:DEST[:OPTIONS],
# without the options of disk-backed mounts, for runtimes that only mount
# directories. Fail on disk images, which have no directory equivalent.
_mount_dir_volume() {
  _mdv_src=${1%%:*}
  _mdv_rest=${1#*:}
  _mdv_dst=${_mdv_rest%%:*}
  _mdv_opts=
  [ "$_mdv_rest" != "$_mdv_dst" ] && _mdv_opts=${_mdv_rest#*:}
  _mdv_disk=0
  glob_match ",$_mdv_opts," '*,kind=disk,*' && _mdv_disk=1
  # Directories have no use for the options only disks understand.
  _mdv_opts=$(_mount_opts "$_mdv_opts" 'size=*' 'format=*' 'fstype=*')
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
