# Development Guidelines

These notes describe the internals of the implementation.

> [!TIP]
> The [orchestrator] takes few options.
> All options after a `--` are passed as is to the [runner], which has most of the user-facing options.

  [orchestrator]: ./orchestrator.sh
  [runner]: ./runner.sh

## Signalling Between Processes

With environment isolation, i.e. when `ORCHESTRATOR_ISOLATION` is on,
the processes communicate through a temporary directory.
The orchestrator creates it and stores its path in `ORCHESTRATOR_ENVIRONMENT`.
Each runner loop gets its own sub-directory, in `RUNNER_ENVIRONMENT`, mounted into the microVM at `/_environment`.
This isolates the loops from each other.

A runner is identified by its loop iteration, e.g. `1` or `2`, a dash, and a random string.
With [pools](./docs/CONFIG.md#pools), the iteration is prefixed with the pool name and a dash, e.g. `large-1`.
It counts from 1 in each pool.
This is why pool names cannot contain dashes.

The orchestrator loads the env files of each pool twice:

1. Once in a subshell at start.
   It checks the files, reports their problems, and reads the number of runners and the runtime.
1. Then quietly in the subshell of each loop, right before `runner.sh` replaces it, so that `$!` is its PID.

Loading the files in subshells keeps the settings of a pool away from the orchestrator and from other pools.

The orchestrator waits for a `.tkn` file named after the loop iteration, whatever the random string.
The `entrypoint.sh` script in the microVM writes this token file.
It does so once the runner is registered at GitHub, before the runner starts.
The file holds the output of `token.sh`, i.e. the registration token.
For JIT runners, which `runner.sh` registered before starting the microVM, it holds the marker `jit`.

With `RUNNER_EPHEMERAL=jit`, the default, `runner.sh` registers runners through `lib/jit.sh`.
`lib/jit.sh` calls the GitHub API through `lib/github.sh`.
It creates the JIT configuration of each runner before starting its microVM.
It passes the configuration in `RUNNER_TOKEN`, with `-e jit`, instead of the PAT.
Once the microVM is gone, it removes the runner from GitHub.
After a job, this is a no-op: GitHub already removed the runner.
The name and labels of the runner are set there too, from the name of the image, see `RUNNER_DISTRO`.
The `/etc/os-release` of the image is out of reach before the microVM starts.

Each runner loop in `runner.sh` gets a secret, a random string.
When `entrypoint.sh` catches a termination signal in the microVM, it writes the secret to a `.brk` ("break") file.
That file has the same name and location as the token file.
Once the microVM has ended, the `runner.sh` loop checks whether the `.brk` file exists and holds the secret.
If it does, the loop ends instead of creating another runner.
The secret prevents workflows from ending the runner loop.
It is passed in the `.env` file, which is removed as soon as the microVM has booted and runs `entrypoint.sh`.
Workflows can create files in `/_environment`, but cannot know the secret to put in them.

The same handshake happens when the main runner loop terminates.
A `.trm` ("terminate") file containing the secret is then created in what the VM sees as `/_environment`.
When this file is present, `entrypoint.sh` kills the GitHub runner process and unregisters it.
As for termination signals, it then creates the `.brk` file.

When a runner reaches the lifetime given with `-k`, an `.xpr` ("expire") file is created instead.
`entrypoint.sh` then waits for the runner to be idle, i.e. for its job to end, if any.
It then kills and unregisters the runner.
Idleness is read from the processes of the runner.
A job accepted just as the runner is stopped is therefore still cancelled:
neither the runner nor GitHub can stop accepting jobs first.
No `.brk` file is created, so the `runner.sh` loop starts a new runner.
Without isolation, there is no directory to communicate through.
The microVM is then stopped, even when its runner runs a job.

## Tests

Tests are plain POSIX shell, with no dependencies.
`tests/run.sh` runs all suites.
`tests/run.sh unit`, or `tests/run.sh tests/unit`, runs one suite.
`tests/run.sh tests/smoke/runner.sh` runs a single file.

- `tests/unit/` tests the helpers in `lib/`, and the scripts that run inside the microVMs.
  - `docker/runner/token.sh`, `lib/github.sh` and `lib/jit.sh` run against a fake `curl` in `tests/fixtures/curl`.
  - `docker/runner/entrypoint.sh` runs against a fake runner installation in `tests/fixtures/runner`.
    There, `config.sh` and `Runner.Listener` record how they are called.
    The entrypoint runs as the current user, without a docker daemon.
  - These tests need `jq`, as `token.sh`, `lib/github.sh` and `lib/jit.sh` do.
    Without `jq`, they pass without running.
  - `tests/unit/docker.sh` tests `docker/base/docker.sh`, the docker CLI wrapper of the images,
    against a fake client in `tests/fixtures/docker`.
  - `tests/unit/base.sh` tests `docker/base/base.sh`, the installer of the images.
    It extracts and runs only `install_base`, against package managers that print their arguments.
  - `tests/unit/workflows.sh` tests the workflow helpers in `.github/workflows/helpers`.
    `version.sh` runs against a fake github.com in `tests/fixtures/github`,
    and `build.sh` against a fake registry in `tests/fixtures/registry`.
    It also tests `release.sh` and `tap.sh`.
  - `tests/unit/install.sh` tests the installer, `install/install.sh`.
    It runs against the fake github.com, which serves archives built by the tests,
    and a fake `sudo` in `tests/fixtures/sudo`.
  - Tests that need a read-only directory pass without running as root, since permissions do not apply to root.
- `tests/smoke/` runs the real `runner.sh` and `orchestrator.sh` end to end.
  They run against a fake `podman` and `krun` from `tests/fixtures/bin`.
  - The smoke tests pin the `podman+krun` runtime, so a real `msb` on the host is never picked.
    A fake `msb`, in `tests/fixtures/msb`, is first in the PATH only for the unit tests of the `msb` runtime.
  - The fake podman does what `entrypoint.sh` does in the microVM:
    it consumes the `.env` file and writes the `.tkn` and `.brk` files.
  - The fake `curl` is first in the PATH, so `runner.sh` registers JIT runners without GitHub.
  - Nothing is started, and neither the network nor KVM is needed.
  - `FAKE_VM_MODE` sets what the fake VM does: `ok` (the default), `brk`, `brkbad`, or `long`.
    With `long`, the microVM runs until stopped, or asked to terminate.
    Each test function sets the mode it needs.
    `tests/run.sh` unsets it before every test, so setting it in your shell has no effect.

Each `test_*` function runs in its own subshell, with a fresh `$TEST_TMP` directory.

To skip tests, e.g. ones that cannot work in an environment, set `TESTS_SKIP` to space-separated patterns.
They are matched against the `file:test` of every test, e.g. `TESTS_SKIP='unit/common.sh:test_random_* *:test_foo'`.
The file is relative to `tests/`, or absolute for test files elsewhere.

The scripts under test run with whatever `/bin/sh` is.
CI runs the tests in parallel jobs: with dash and bash on Ubuntu, and with busybox ash in Alpine.
[`helpers/tap.sh`][tap-sh] reads their TAP output.
It adds the results to the summary of each job, with the output of failed tests.
It also annotates failed tests at their definition.
To run the tests with ash locally:

```sh
podman run --rm -v "$PWD:/src:Z,ro" -w /src alpine:3.24 \
  sh -c 'apk add --no-cache jq >/dev/null && sh tests/run.sh'
```

After a merge, and on demand, CI also runs the tests of the host scripts on macOS.
These are `lib/`, `runner.sh`, `orchestrator.sh` and `install/install.sh`.
On macOS, `/bin/sh` is bash 3.2 and the tools are the BSD ones:

```sh
sh tests/run.sh tests/unit/common.sh tests/unit/env.sh tests/unit/github.sh tests/unit/image.sh tests/unit/jit.sh tests/unit/microvm.sh tests/unit/mount.sh tests/unit/pool.sh tests/unit/timer.sh tests/unit/vm.sh tests/unit/install.sh smoke
```

macOS runners are slow to start.
On PRs, CI runs the same tests in a macOS-like Alpine container instead, prepared by [`helpers/macos.sh`][macos-sh].
There, `/bin/sh` is bash 3.2.
The tools are those of [chimerautils], the FreeBSD userland that the macOS tools derive from.
This is close to macOS, but not the same.
The FreeBSD tools are more recent, `ps` comes from procps-ng, and the kernel is Linux.
To run it locally:

```sh
podman run --rm -v "$PWD:/src:Z,ro" -w /src docker.io/library/bash:3.2.57-alpine3.22 \
  sh .github/workflows/helpers/macos.sh
```

  [tap-sh]: ./.github/workflows/helpers/tap.sh
  [macos-sh]: ./.github/workflows/helpers/macos.sh
  [chimerautils]: https://github.com/chimera-linux/chimerautils

## Changes to the Installation Scripts

[`base.sh`][base-sh] and [`install.sh`][install-sh] install both images.
The images put these scripts in a `bin/` directory next to `lib/`.
`docker/lib` is a symbolic link to `lib/`.
The scripts thus find their libraries the same way when run from the repository.

To test changes to these scripts, or to the [`docker.sh`][docker-sh] docker CLI wrapper, you need a new image.
Wait for the [`dev.yml`][dev-yml] workflow to finish and publish the image at the GHCR.
The image is published for amd64 only, with a tag named after the branch.
The "Inspect image" step of the `merge` job prints the fully-qualified name of the image.
Pass that name to the `-i` option of [`runner.sh`][runner].

Changes to the "entrypoints", i.e. the scripts run at microVM initialisation, need no new image.
Pass `-D /local` to [`runner.sh`][runner] instead.
This mounts the repository into the microVM at `/local`,
and runs the scripts of its [`docker/runner`][runner-dir] directory from there.
The `RUNNER_ENTRYPOINT` variable in [`runner.sh`][runner] selects which "entrypoint" to use.

  [base-sh]: ./docker/base/base.sh
  [install-sh]: ./docker/runner/install.sh
  [docker-sh]: ./docker/base/docker.sh
  [dev-yml]: ./.github/workflows/dev.yml
  [runner-dir]: ./docker/runner/

## Releases

Push a `vX.Y.Z` tag, or `vX.Y.Z-suffix` for a pre-release, to make a release:

```bash
git tag v1.2.0
git push origin v1.2.0
```

The [`release.yml`][release-yml] workflow creates a draft release for the tag, with generated notes.
It attaches `krumiru-v1.2.0.tar.gz` and its `SHA256SUMS` to the draft.
[`release.sh`][release-sh] builds the archive and stamps the version in `lib/common.sh`, so that `-V` prints it.
Review the notes of the draft, then publish it on GitHub.

The assets are attached to the draft because no workflow runs while a release is a draft.
Once published, an immutable release refuses new assets.

A release published at once, e.g. from the GitHub UI, also gets its assets,
unless the repository has immutable releases.
The workflow never replaces the assets of a published release.
A rebuilt archive has another checksum, which would break the checks of those who downloaded it.
To rebuild the assets of a draft, e.g. after moving its tag, run:

```bash
gh workflow run release.yml -f tag=v1.2.0
```

The archive only holds the host scripts and their libraries.
`runner.sh -D` needs the [`docker/runner`][runner-dir] directory, so it only works from a clone of the repository.

  [release-yml]: ./.github/workflows/release.yml
  [release-sh]: ./.github/workflows/helpers/release.sh

## Cleanup

Development can leave many images behind.
Remove them with the command for your runtime.

With `msb`, this removes the images that no sandbox uses:

```bash
msb image prune
```

With `krunvm`:

```bash
buildah rmi $(buildah images --format '{{.ID}}')
```

With `podman+krun`:

```bash
podman image rm $(podman images -q)
```

> [!WARNING]
> These commands remove all unused images on your system, not only those of this project.
> Check that no other project needs them first.
> You may need to rebuild the images of this project afterwards.
