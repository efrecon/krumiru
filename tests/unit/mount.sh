#!/bin/sh

# Unit tests for lib/mount.sh, the translation of mount specifications.
# Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common microvm mount; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

test_mount_msb_volume_drops_selinux_options() {
  assert_eq "--volume /a:/b" "$(_mount_msb_volume /a:/b)"
  assert_eq "--volume /a:/b:ro" "$(_mount_msb_volume /a:/b:ro)"
  assert_eq "--volume /a:/b:rw" "$(_mount_msb_volume /a:/b:Z,rw)"
  assert_eq "--volume /a:/b:ro" "$(_mount_msb_volume /a:/b:z,ro)"
  assert_eq "--volume /a:/b" "$(_mount_msb_volume /a:/b:Z)"
}

test_mount_msb_volume_disk_kinds() {
  : > "$TEST_TMP/seed.raw"
  assert_eq "--mount-named cache:/d:kind=disk,size=1G" \
    "$(_mount_msb_volume cache:/d:kind=disk,size=1G)"
  assert_eq "--mount-disk $TEST_TMP/seed.raw:/seed:fstype=ext4,ro" \
    "$(_mount_msb_volume "$TEST_TMP/seed.raw:/seed:kind=disk,fstype=ext4,ro")"
  assert_eq "--mount-owned /var/lib/docker:kind=disk,size=10G" \
    "$(_mount_msb_volume :/var/lib/docker:kind=disk,size=10G)"
  assert_eq "--mount-owned /d:kind=disk,size=1G" "$(_mount_msb_volume :/d:Z,kind=disk,size=1G)"
}

# A bare name is a named disk volume, even when a file or directory of that
# name exists in the current directory. ./ makes it a host path.
test_mount_msb_volume_disk_names_shadow_local_files() {
  cd "$TEST_TMP"
  mkdir cache
  : > seed.raw
  assert_eq "--mount-named cache:/d:kind=disk,size=1G" "$(_mount_msb_volume cache:/d:kind=disk,size=1G)"
  assert_eq "--mount-named seed.raw:/d:kind=disk,size=1G" "$(_mount_msb_volume seed.raw:/d:kind=disk,size=1G)"
  assert_eq "--mount-disk $TEST_TMP/seed.raw:/d" "$(_mount_msb_volume ./seed.raw:/d:kind=disk)"
  assert_fails _mount_msb_volume ./cache:/d:kind=disk,size=1G
  assert_contains "$TEST_TMP/out" "is a directory"
}

test_mount_msb_volume_rejects_bad_disks() {
  : > "$TEST_TMP/seed.raw"
  assert_fails _mount_msb_volume "$TEST_TMP:/d:kind=disk,size=1G"
  assert_contains "$TEST_TMP/out" "is a directory, it cannot be disk-backed"
  assert_fails _mount_msb_volume "$TEST_TMP/seed.raw:/d:kind=disk,size=1G"
  assert_contains "$TEST_TMP/out" "has a size already"
  assert_fails _mount_msb_volume "$TEST_TMP/missing.raw:/d:kind=disk"
  assert_contains "$TEST_TMP/out" "not found"
  assert_fails _mount_msb_volume /dev/null:/d:kind=disk
  assert_contains "$TEST_TMP/out" "'/dev/null' is not a regular file"
}

test_mount_check_warns_on_shared_disks() {
  use_fake_msb
  microvm_runtime msb
  mount_check cache:/c:kind=disk,size=1G 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "Disk volume 'cache' is mounted read-write"
  for mount in cache:/c:kind=disk,ro :/d:kind=disk,size=1G ./seed.raw:/s:kind=disk cache:/c /a:/b; do
    mount_check "$mount" 2> "$TEST_TMP/err"
    assert_eq "" "$(cat "$TEST_TMP/err")" "no warning for $mount"
  done
  microvm_runtime podman
  mount_check cache:/c:kind=disk,size=1G 2> "$TEST_TMP/err"
  assert_eq "" "$(cat "$TEST_TMP/err")" "no warning without msb"
}

# As with msb, a bare word names a volume, even when a local file has its name.
test_mount_dir_volume_keeps_bare_disk_names() {
  cd "$TEST_TMP"
  : > cache
  assert_eq "cache:/c" "$(_mount_dir_volume cache:/c:kind=disk,size=1G 2>/dev/null)"
}

test_mount_msb_volume_resolves_relative_paths() {
  mkdir -p "$TEST_TMP/cache"
  assert_eq "--volume $TEST_TMP/cache:/opt/cache" "$(_mount_msb_volume cache:/opt/cache)"
  assert_eq "--volume $TEST_TMP/cache:/opt/cache:ro" "$(_mount_msb_volume ./cache:/opt/cache:Z,ro)"
  assert_eq "--volume missing:/opt/x" "$(_mount_msb_volume missing:/opt/x 2> "$TEST_TMP/err")"
  assert_contains "$TEST_TMP/err" "named volume"
}

test_mount_msb_volume_logs_percent_signs() {
  _mount_msb_volume 100%cache:/opt/x 2> "$TEST_TMP/err" >/dev/null
  assert_contains "$TEST_TMP/err" "Mount source '100%cache' is not a host path"
}
