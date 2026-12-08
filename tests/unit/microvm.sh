#!/bin/sh

# Unit tests for lib/microvm.sh, against the fake podman in tests/fixtures/bin.
# Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common microvm mount; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

test_runtime_autodetects_msb() {
  use_fake_msb
  KRUMIRU_RUNTIME=
  microvm_runtime ""
  assert_eq "msb" "$KRUMIRU_RUNTIME"
}

test_runtime_autodetects_podman_krun() {
  # Restrict the PATH to the fixtures and the few host tools the detection
  # needs, so that a real msb installed on the host is not picked up.
  mkdir -p "$TEST_TMP/bin"
  ln -s "$(command -v tr)" "$TEST_TMP/bin/tr"
  _path=$PATH
  PATH="$TESTS_ROOTDIR/fixtures/bin:$TEST_TMP/bin"
  KRUMIRU_RUNTIME=
  microvm_runtime ""
  PATH=$_path
  assert_eq "podman+krun" "$KRUMIRU_RUNTIME"
}

test_runtime_accepts_msb() {
  use_fake_msb
  microvm_runtime "msb"
  assert_eq "msb" "$KRUMIRU_RUNTIME"
}

test_run_builds_msb_command() {
  use_fake_msb
  microvm_runtime msb
  microvm_run -n vm -c 2 -m 512 -d 9.9.9.9 -e /ep -v /a:/b -v /c:/d:ro -- img -x y
  # Create an idle sandbox, run the entrypoint as a detached job, recording its
  # PID, follow its output, get its state and exit status, then stop the
  # sandbox. Checks that the sandbox runs (inspect) are left out.
  # shellcheck disable=SC2016 # Literal command line, as logged
  assert_eq 'create --name vm --dns-nameserver 9.9.9.9 --net public --cpus 2 --memory 512M --volume /a:/b --volume /c:/d:ro img
exec -d --no-stdin vm -- sh -c echo "$$" > "$0" && exec "$@" /run/krumiru.pid /ep -x y
logs -f --job job_fake vm
jobs -a --format json vm
jobs -a --format json vm
stop -f vm' "$(grep -v '^inspect ' "$TEST_TMP/msb.log")"
  assert_eq "vm" "$(cat "$TEST_TMP/msb.state")"
}

test_run_msb_relays_entrypoint_output_and_status() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_EXEC_STATUS=3
  export FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img a b > "$TEST_TMP/out" || status=$?
  assert_eq 3 "$status" "exit status of the entrypoint"
  assert_contains "$TEST_TMP/out" "/run/krumiru.pid /ep a b"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm" "sandbox stopped even on failure"
}

# return only takes 0-255: a larger exit code must not wrap to a success.
test_run_msb_fails_on_exit_codes_above_255() {
  use_fake_msb
  FAKE_MSB_EXEC_STATUS=256
  export FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null 2>&1 || status=$?
  assert_eq 1 "$status" "exit code 256 of the entrypoint"
}

# msb logs interrupted, e.g. ctrl+c: the entrypoint still runs, and must be
# left to the caller to terminate (microvm_stop), so it can clean up.
test_run_msb_leaves_running_entrypoint_when_interrupted() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_LOGS_STATUS=130
  export FAKE_MSB_LOGS_STATUS
  # The entrypoint of the job keeps running.
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  assert_eq 130 "$status" "status of the interrupted msb logs"
  assert_not_contains "$TEST_TMP/msb.log" "stop " "entrypoint must get the chance to clean up"
  assert_eq "vm" "$(cat "$TEST_TMP/msb.entrypoint")"
}

# The state of the job might lag behind the end of its output: an ended
# entrypoint must not be mistaken for an interrupted one.
test_run_msb_job_state_lagging_behind() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_JOB_LAGS=2
  FAKE_MSB_EXEC_STATUS=3
  export FAKE_MSB_JOB_LAGS FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  assert_eq 3 "$status" "exit status of the entrypoint"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm" "ended entrypoint, sandbox stopped"
}

test_run_msb_translates_volumes() {
  use_fake_msb
  microvm_runtime msb
  microvm_run -n vm -e /ep -v /cache:/cache:Z,rw -- img
  assert_contains "$TEST_TMP/msb.log" "--volume /cache:/cache:rw "
  assert_not_contains "$TEST_TMP/msb.log" "Z"
}

test_run_msb_disk_mounts() {
  use_fake_msb
  microvm_runtime msb
  microvm_run -n vm -e /ep -v /cache:/cache -v :/var/lib/docker:kind=disk,size=10G -- img
  assert_contains "$TEST_TMP/msb.log" \
    "--volume /cache:/cache --mount-owned /var/lib/docker:kind=disk,size=10G img"
}

test_run_msb_fails_on_bad_disk_mount() {
  use_fake_msb
  microvm_runtime msb
  assert_fails microvm_run -n vm -e /ep -v "$TEST_TMP:/d:kind=disk" -- img
  assert_not_contains "$TEST_TMP/msb.log" "create "
}

test_run_msb_omits_zero_resources() {
  use_fake_msb
  microvm_runtime msb
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_MSB_NET=all
  microvm_run -n vm -e /ep -- img
  log=$TEST_TMP/msb.log
  assert_contains "$log" "create --name vm --dns-nameserver 1.1.1.1 --net all img"
  assert_not_contains "$log" "--cpus"
  assert_not_contains "$log" "--memory"
  assert_not_contains "$log" "--net-rule"
}

test_run_msb_passes_net_rule() {
  use_fake_msb
  microvm_runtime msb
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_MSB_NET_RULE='allow@192.168.1.10:tcp:5000,deny@any:tcp:22'
  microvm_run -n vm -e /ep -- img
  assert_contains "$TEST_TMP/msb.log" \
    "--net public --net-rule allow@192.168.1.10:tcp:5000,deny@any:tcp:22 img"
}

test_msb_list_delete_pull() {
  use_fake_msb
  microvm_runtime msb
  printf 'krumiru-1-a\nkrumiru-2-b\n' > "$TEST_TMP/msb.state"
  assert_eq "krumiru-1-a krumiru-2-b" "$(microvm_list | tr '\n' ' ' | sed 's/ $//')"

  microvm_delete krumiru-1-a
  assert_contains "$TEST_TMP/msb.log" "remove -f krumiru-1-a"
  assert_eq "krumiru-2-b" "$(microvm_list)"

  microvm_pull some/image:tag other/image:tag
  assert_contains "$TEST_TMP/msb.log" "pull some/image:tag"
  assert_contains "$TEST_TMP/msb.log" "pull other/image:tag"
}

# msb stop does not wait for processes to clean up: the entrypoint gets TERM
# first, as with podman stop, and the sandbox is stopped once it has ended.
test_msb_stop_terms_entrypoint_first() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/msb.log" "inspect --format json vm" "machine-readable status"
  assert_contains "$TEST_TMP/msb.log" "exec --no-stdin vm -- sh -c kill -TERM"
  assert_eq "" "$(cat "$TEST_TMP/msb.entrypoint")" "entrypoint should have ended"
  assert_eq "stop -t 10 vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "sandbox stopped last"
  assert_not_contains "$TEST_TMP/err" "did not end"
}

test_msb_stop_gives_up_on_entrypoint_after_timeout() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  FAKE_MSB_ENTRYPOINT_IGNORES_TERM=1
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_MSB_STOP_TIMEOUT=1
  export FAKE_MSB_ENTRYPOINT_IGNORES_TERM
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "did not end within 1s"
  assert_eq "stop -t 1 vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "sandbox stopped anyway"
}

# msb exec boots stopped sandboxes: nothing must be executed in them.
test_msb_stop_and_wait_exec_nothing_in_stopped_sandbox() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.stopped"
  microvm_wait vm
  microvm_stop vm
  assert_not_contains "$TEST_TMP/msb.log" "exec "
}

# The sandbox idles once its entrypoint has ended: wait for the entrypoint,
# then stop the sandbox.
test_msb_wait_waits_for_entrypoint() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  ( sleep 2; : > "$TEST_TMP/msb.entrypoint" ) &
  start=$(date +%s)
  microvm_wait vm
  [ $(( $(date +%s) - start )) -ge 1 ] || fail "microvm_wait returned before the entrypoint ended"
  assert_eq "stop -f vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "idle sandbox stopped"
  assert_eq "vm" "$(cat "$TEST_TMP/msb.stopped")"
}

test_msb_stop_kills_after_timeout() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_STOP_HANGS=1
  export FAKE_MSB_STOP_HANGS
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/msb.log" "stop -t 10 vm"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm"
}

test_runtime_os_defaults_to_uname() {
  # shellcheck disable=SC2016 # Expanded by the shell started
  _os=$(KRUMIRU_OS='' sh -c '. "$1" && printf %s "$KRUMIRU_OS"' sh "$REPO_ROOTDIR/lib/microvm.sh")
  assert_eq "$(uname -s)" "$_os"
}

# On macOS, only msb runs microVMs.
test_runtime_macos_rejects_podman_and_krunvm() {
  KRUMIRU_OS=Darwin
  assert_fails microvm_runtime podman
  assert_contains "$TEST_TMP/out" "Runtime podman+krun is not supported on macOS, use msb"
  assert_fails microvm_runtime krunvm
  assert_contains "$TEST_TMP/out" "Runtime krunvm is not supported on macOS, use msb"
}

test_runtime_macos_accepts_msb() {
  use_fake_msb
  KRUMIRU_OS=Darwin
  microvm_runtime msb
  assert_eq "msb" "$KRUMIRU_RUNTIME"
  KRUMIRU_RUNTIME=
  microvm_runtime ""
  assert_eq "msb" "$KRUMIRU_RUNTIME"
}

# Without msb, macOS has no runtime, even when krun is installed.
test_runtime_macos_autodetects_msb_only() {
  mkdir -p "$TEST_TMP/bin"
  ln -s "$(command -v tr)" "$TEST_TMP/bin/tr"
  _path=$PATH
  PATH="$TESTS_ROOTDIR/fixtures/bin:$TEST_TMP/bin"
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_OS=Darwin
  KRUMIRU_RUNTIME=
  assert_fails microvm_runtime ""
  PATH=$_path
  assert_contains "$TEST_TMP/out" "Please install 'msb', the only runtime supported on macOS"
}

test_runtime_normalises_podman() {
  microvm_runtime "podman"
  assert_eq "podman+krun" "$KRUMIRU_RUNTIME"
  microvm_runtime "podman+whatever"
  assert_eq "podman+krun" "$KRUMIRU_RUNTIME"
}

test_runtime_rejects_unknown() {
  assert_fails microvm_runtime "bogus"
  assert_contains "$TEST_TMP/out" "Unknown microVM runtime: bogus"
}

test_run_builds_podman_command() {
  microvm_runtime podman
  microvm_run -n vm -c 2 -m 512 -d 9.9.9.9 -e /ep -v /a:/b -v /c:/d:ro -- img x y
  log=$TEST_TMP/podman.log
  assert_contains "$log" "run "
  assert_contains "$log" "--volume /a:/b:Z,rw"
  assert_contains "$log" "--volume /c:/d:ro"
  assert_contains "$log" "--runtime krun --rm --tty --name vm --cpus 2 --memory 512m --dns 9.9.9.9 --entrypoint /ep img x y"
  assert_eq 1 "$(count_lines "$TEST_TMP/podman.runs")"
}

test_run_podman_falls_back_from_disk_mounts() {
  microvm_runtime podman
  microvm_run -n vm -e /ep -v cache:/c:kind=disk,size=1G -v :/d:kind=disk,size=1G,ro -- img
  log=$TEST_TMP/podman.log
  assert_contains "$log" "--volume cache:/c:Z,rw"
  assert_contains "$log" "--mount type=volume,destination=/d,ro=true "
  assert_not_contains "$log" "/d:"
  assert_not_contains "$log" "kind="
  assert_not_contains "$log" "size="
}

test_run_podman_private_disk_without_options() {
  microvm_runtime podman
  microvm_run -n vm -e /ep -v :/d:kind=disk,size=1G -- img
  assert_contains "$TEST_TMP/podman.log" "--volume /d "
}

test_run_podman_rejects_disk_images() {
  microvm_runtime podman
  : > "$TEST_TMP/seed.raw"
  assert_fails microvm_run -n vm -e /ep -v "$TEST_TMP/seed.raw:/seed:kind=disk" -- img
  assert_contains "$TEST_TMP/out" "can only be mounted with the msb runtime"
}

test_krunvm_create_disk_mounts() {
  # No krunvm in the fixtures: record its arguments instead.
  # shellcheck disable=SC2329 # Called by _krunvm_create
  run_krunvm() { printf '%s\n' "$*" > "$TEST_TMP/krunvm.args"; }
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_CPUS=1 KRUMIRU_MEM=512 KRUMIRU_DNS=1.1.1.1 KRUMIRU_NAME=vm
  KRUMIRU_VOLS=/a:/b:kind=disk,size=1G
  _krunvm_create img
  assert_contains "$TEST_TMP/krunvm.args" "--volume /a:/b"
  assert_not_contains "$TEST_TMP/krunvm.args" "kind="
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_VOLS=:/d:kind=disk,size=1G
  assert_fails _krunvm_create img
  assert_contains "$TEST_TMP/out" "krunvm needs a host directory"
}

# krunvm reads a bare disk name as a path: a file of that name is refused.
test_krunvm_create_rejects_bare_disk_files() {
  # shellcheck disable=SC2329 # Called by _krunvm_create
  run_krunvm() { printf '%s\n' "$*" > "$TEST_TMP/krunvm.args"; }
  cd "$TEST_TMP"
  : > cache
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_CPUS=1 KRUMIRU_MEM=512 KRUMIRU_DNS=1.1.1.1 KRUMIRU_NAME=vm
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUMIRU_VOLS=cache:/c:kind=disk,size=1G
  assert_fails _krunvm_create img
  assert_contains "$TEST_TMP/out" "is a file, krunvm needs a host directory"
}

test_run_requires_name() {
  microvm_runtime podman
  assert_fails microvm_run -- img
  assert_contains "$TEST_TMP/out" "No name specified"
}

test_run_requires_image() {
  microvm_runtime podman
  assert_fails microvm_run -n vm --
  assert_contains "$TEST_TMP/out" "No image specified"
}

test_list_delete_pull() {
  microvm_runtime podman
  printf 'krumiru-1-a\nkrumiru-2-b\n' > "$TEST_TMP/podman.state"
  assert_eq "krumiru-1-a krumiru-2-b" "$(microvm_list | tr '\n' ' ' | sed 's/ $//')"

  microvm_delete krumiru-1-a
  assert_contains "$TEST_TMP/podman.log" "rm -f krumiru-1-a"
  assert_eq "krumiru-2-b" "$(microvm_list)"

  microvm_pull some/image:tag
  assert_contains "$TEST_TMP/podman.log" "pull some/image:tag"
}

test_msb_pull_fails_on_first_error() {
  use_fake_msb
  microvm_runtime msb
  if microvm_pull bad/image good/image 2>/dev/null; then
    fail "pull should fail when one image cannot be pulled"
  fi
  assert_not_contains "$TEST_TMP/msb.log" "pull good/image"
}

# A failed query of the jobs leaves the state of the entrypoint unknown: never
# stop the sandbox then, the runner might still run, and need to unregister.
test_run_msb_job_query_failure_is_not_completion() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_JOBS_FAILS=100
  export FAKE_MSB_JOBS_FAILS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  [ "$status" != 0 ] || fail "microvm_run should fail when the end cannot be confirmed"
  assert_not_contains "$TEST_TMP/msb.log" "stop " "sandbox must not be stopped"
}

# Transient failures are retried, and the exit status of the job kept.
test_run_msb_job_query_transient_failure() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_JOBS_FAILS=2
  FAKE_MSB_EXEC_STATUS=3
  export FAKE_MSB_JOBS_FAILS FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  assert_eq 3 "$status" "exit status of the entrypoint"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm" "ended entrypoint, sandbox stopped"
}

# Waiting goes on while the state of the entrypoint is unknown.
test_msb_wait_through_job_query_failures() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  FAKE_MSB_JOBS_FAILS=2
  export FAKE_MSB_JOBS_FAILS
  microvm_wait vm
  assert_eq 3 "$(grep -c '^jobs ' "$TEST_TMP/msb.log")" "two failed queries, then not running"
  assert_eq "stop -f vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "idle sandbox stopped"
}

# Stopping still asks the entrypoint to end when its state is unknown.
test_msb_stop_terms_entrypoint_in_unknown_state() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  FAKE_MSB_JOBS_FAILS=1
  export FAKE_MSB_JOBS_FAILS
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/msb.log" "exec --no-stdin vm -- sh -c kill -TERM"
  assert_eq "" "$(cat "$TEST_TMP/msb.entrypoint")" "entrypoint should have ended"
  assert_eq "stop -t 10 vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "sandbox stopped last"
}
