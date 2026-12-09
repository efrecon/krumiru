# Architecture and Design

## Runner Loops

The [orchestrator] creates as many loops of ephemeral runners as requested, in one or several [pools].
These loops are implemented as part of the [runner.sh][runner] script:
the script will create a microVM based on the default image (see below), memory and vCPU requirement.
It will then start that microVM using `msb`, `krunvm` or `podman`
and the VM will start an ephemeral GitHub [runner][self], registered just in time by the [runner] script.
As soon as a job has been executed on that runner, the microVM will end and a new will be created.

  [orchestrator]: ../orchestrator.sh
  [pools]: CONFIG.md#pools
  [runner]: ../runner.sh
  [self]: https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners/about-self-hosted-runners

## Images

The OCI image is built in two parts:

- The base images -- [fedora][dockerfile-fedora] and [ubuntu][dockerfile-ubuntu] -- install a minimal set of binaries
  and packages, both the ones necessary to execute the runner, but also a sane minimal default for workflows.
  Regular GitHub [runners] have a wide number of installed packages.
  The base images have much less.
- The [main][dockerfile] installs the runner binaries and scripts
  and creates a directory structure that is used by the rest of the project.

[dockerfile-fedora]: ../docker/base.fedora.dockerfile
[dockerfile-ubuntu]: ../docker/base.ubuntu.dockerfile
[runners]: https://docs.github.com/en/actions/using-github-hosted-runners/about-github-hosted-runners/about-github-hosted-runners
[dockerfile]: ../docker/runner.dockerfile

## Builds and Tags

Images contain the latest release of the GitHub runner.
They are built at every change to the `main` branch that touches what they are built from,
at night as soon as a new runner version is released,
and every week to pick up security updates of the OS.
They are tagged with:

- `latest` (and `main`): the latest build, i.e. latest runner and latest code.
  `runner.sh` uses `ghcr.io/efrecon/krumiru-runner-ubuntu:latest` by default.
  Each runner pulls its image again before it starts, so runners on `latest` move to new runner versions on their own.
  With `msb`, this happens at most `RUNNER_REFRESH` seconds after the image is published.
- The version of the runner, e.g. `v2.338.2`: the latest build with that runner version.
- The version of the runner and the short commit of this project, e.g. `v2.338.2-1a2b3c4`:
  the latest build of that commit with that runner version.
  Commits that do not change the images get it only from the nightly, weekly or manual builds.
  This tag still moves when the same commit is built again, e.g. by the weekly build for OS security updates.

Use `-i` to pick another image or tag.
You can use this to warm up your runners and minimize runtime, for [example].
Tags move: to pin an exact image, use its digest instead, e.g. `ghcr.io/efrecon/krumiru-runner-ubuntu@sha256:<digest>`.
Find the digest of a tag with `docker buildx imagetools inspect` or `skopeo inspect`.

  [example]: https://github.com/gpsgate/github-runner

## Docker in the microVM

As Docker-in-Docker does not work in krunvm microVMs, the base image installs podman and associated binaries.
This should be transparent to the workflows as podman will be run in the background, in compatibility mode,
and listening to the Docker socket at its standard location.
The Docker client (and compose and buildx plugins) are however installed on the base image.
This is to ensure that most workflows should work without changes.
The microVM also limits to running containers with the `--network host` option.
This is made transparent through a docker CLI [wrapper][docker-sh]
that will automatically add this option to all (relevant) commands.

  [docker-sh]: ../docker/base/docker.sh

## Runner Startup

Before starting the microVM, the [runner] script requests the JIT configuration of its runner from GitHub.
When the microVM starts, the [entrypoint.sh][entrypoint] script will be started.
This script will pick its options using an `.env` file, shared from the host.
The file will be sourced and removed at once.
The file holds the JIT configuration, never the PAT.
The script then starts the actions runner .NET implementation from that configuration, under the `runner` user.
Once the microVM is gone, the [runner] script removes the runner from GitHub, unless GitHub already did after its job.
With `RUNNER_EPHEMERAL` set to `1` or `0`, the file holds the PAT instead,
and the script will [request][token-sh] a runner token and configure the runner before starting it.
The `runner` user shares the same id as the one at GitHub and is also a member of the `docker` group.
Similarily to GitHub runners, the user is capable of `sudo` without a password.

  [entrypoint]: ../docker/runner/entrypoint.sh
  [token-sh]: ../docker/runner/token.sh

## Synchronisation

Once the runner is configured, a token file is written to the directory that is shared with the host.
It holds a marker for JIT runners, and the registration token otherwise.
This is used during initial synchronisation,
to avoid starting up several runners at the same time from the main orchestrator loop.
The orchestrator removes the token file once it has seen it, and the entrypoint when the runner stops.
Jobs can read the file, as everything else in the microVM.
This is why it holds no secret for JIT runners.
