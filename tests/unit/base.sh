#!/bin/sh

# Unit tests for docker/base/base.sh, the installer of the base images. The
# script installs a whole system when run, so only install_base is extracted
# and run, against package managers that record their arguments. Sourced by
# tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Print the packages that install_base installs on the distribution passed as
# an argument, one per line.
base_packages() {
  sed -n '/^install_base() {$/,/^}$/p' "$REPO_ROOTDIR/docker/base/base.sh" > "$TEST_TMP/install_base.sh"
  [ -s "$TEST_TMP/install_base.sh" ] || fail "install_base not found in base.sh"
  # shellcheck disable=SC2034,SC2329 # used by the extracted install_base
  (
    verbose() { :; }
    error() { printf '%s\n' "$*" >&2; exit 1; }
    dnf() { printf '%s\n' "$@"; }
    apt_install() { printf '%s\n' "$@"; }
    BASE_DISTRO=$1
    # shellcheck disable=SC1091 # extracted from base.sh at runtime
    . "$TEST_TMP/install_base.sh"
    install_base
  ) | grep -v '^-'
}

# podman runs catatonit for docker run --init, and does not always pull it in.
test_base_installs_catatonit_with_podman() {
  for distro in fedora ubuntu; do
    pkgs=$(base_packages "$distro")
    assert_match "$pkgs" '^podman$' "podman on $distro"
    assert_match "$pkgs" '^catatonit$' "catatonit on $distro"
  done
}

test_base_unsupported_distribution() {
  assert_fails base_packages alpine
  assert_contains "$TEST_TMP/out" "Unsupported distribution: alpine"
}
