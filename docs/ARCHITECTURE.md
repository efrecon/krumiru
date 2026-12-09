# Architecture and Design

## Runner Loops

The [orchestrator] starts as many loops of ephemeral runners as requested, in one or several [pools].
Each loop is run by the [runner.sh][runner] script.
The script creates a microVM from the image, with the requested memory and vCPUs.
It starts the microVM with `msb`, `krunvm` or `podman`.
The microVM runs an ephemeral GitHub [runner][self], which the [runner] script registers just in time.
Once the runner has run a job, the microVM ends and the loop creates a new one.

  [orchestrator]: ../orchestrator.sh
  [pools]: CONFIG.md#pools
  [runner]: ../runner.sh
  [self]: https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners/about-self-hosted-runners

## Images

The OCI image is built in two parts:

- The base images, [fedora][dockerfile-fedora] and [ubuntu][dockerfile-ubuntu], install a minimal set of packages.
  These run the runner, and give workflows a sane minimal default.
  GitHub [runners] come with many more packages.
- The [main][dockerfile] image installs the runner binaries and scripts.
  It also creates the directory structure that the rest of the project uses.

[dockerfile-fedora]: ../docker/base.fedora.dockerfile
[dockerfile-ubuntu]: ../docker/base.ubuntu.dockerfile
[runners]: https://docs.github.com/en/actions/using-github-hosted-runners/about-github-hosted-runners/about-github-hosted-runners
[dockerfile]: ../docker/runner.dockerfile

## Builds and Tags

Images contain the latest release of the GitHub runner.
They are built:

- at every change to the `main` branch that touches what they are built from,
- at night, as soon as a new runner version is released,
- every week, to pick up security updates of the OS.

They are tagged with:

- `latest` (and `main`): the latest build, i.e. latest runner and latest code.
  `runner.sh` uses `ghcr.io/efrecon/krumiru-runner-ubuntu:latest` by default.
  Each runner pulls its image again before it starts.
  Runners on `latest` thus move to new runner versions on their own.
  With `msb`, the tag is checked again before a runner starts, once `RUNNER_REFRESH` seconds have passed.
- The version of the runner, e.g. `v2.338.2`: the latest build with that runner version.
- The version of the runner and the short commit of this project, e.g. `v2.338.2-1a2b3c4`:
  the latest build of that commit with that runner version.
  Commits that do not change the images only get it from the nightly, weekly or manual builds.
  The tag moves when the same commit is built again, e.g. by the weekly build for OS security updates.

Use `-i` to pick another image or tag.
This can warm up your runners and cut their runtime, see this [example].
Tags move: to pin an exact image, use its digest, e.g. `ghcr.io/efrecon/krumiru-runner-ubuntu@sha256:<digest>`.
Find the digest of a tag with `docker buildx imagetools inspect` or `skopeo inspect`.

  [example]: https://github.com/gpsgate/github-runner

## Docker in the microVM

Docker-in-Docker does not work in krunvm microVMs, so the base image installs podman and its companions.
Podman runs in the background, in compatibility mode, and listens on the standard Docker socket.
The base image also installs the Docker client, with its compose and buildx plugins.
Most workflows thus work without changes.
The microVM can only run containers with `--network host`.
A docker CLI [wrapper][docker-sh] adds this option to all relevant commands.

  [docker-sh]: ../docker/base/docker.sh

## Runner Startup

Before starting the microVM, the [runner] script requests the JIT configuration of its runner from GitHub.
The microVM starts the [entrypoint.sh][entrypoint] script.
The script reads its options from an `.env` file shared by the host.
It sources the file and removes it at once.
The file holds the JIT configuration, never the PAT.
The script then starts the .NET actions runner from that configuration, as the `runner` user.
Once the microVM is gone, the [runner] script removes the runner from GitHub, unless GitHub already did.
With `RUNNER_EPHEMERAL` set to `1` or `0`, the file holds the PAT instead.
The script then [requests][token-sh] a runner token and configures the runner before starting it.
The `runner` user has the same id as on GitHub runners, and is a member of the `docker` group.
As on GitHub runners, the user can `sudo` without a password.

  [entrypoint]: ../docker/runner/entrypoint.sh
  [token-sh]: ../docker/runner/token.sh

## Synchronisation

Once the runner is configured, a token file is written to the directory shared with the host.
It holds a marker for JIT runners, and the registration token otherwise.
The orchestrator loop uses it at start, so that it does not start several runners at once.
The orchestrator removes the token file once it has seen it, and the entrypoint removes it when the runner stops.
Jobs can read the file, as everything else in the microVM.
This is why it holds no secret for JIT runners.
