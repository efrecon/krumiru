<div align="center">

# krumiru

<img src="krumiru.svg" alt="krumiru logo: three krumiri biscuits" width="160">

**Ephemeral, fully isolated GitHub runners in fast-booting microVMs.**

</div>

<br>

krumiru, short for krun-based microVM runners, was called `gh-runner-krunvm` before.
It creates [self-hosted][self] (ephemeral) GitHub [runners] based on [libkrun].
[libkrun] creates [microVMs][microvm], so the project enables fully isolated [runners] inside your infrastruture.
MicroVMs boot fast, providing an experience close to running containers.
[libkrun] creates and starts VMs based on the multi-platform OCI images created for this project --
[ubuntu] (default) or [fedora].
The project will create [microVMs][microvm] using either [msb], [krunvm] or [krun][crun] and [podman].

<a href="https://madebyhuman.iamjarl.com"><img src="https://madebyhuman.iamjarl.com/badges/co-created-white.svg" alt="Co-created with AI" height="40"></a>

![Demo][demo]

  [self]: https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners/about-self-hosted-runners
  [runners]: https://docs.github.com/en/actions/using-github-hosted-runners/about-github-hosted-runners/about-github-hosted-runners
  [libkrun]: https://github.com/containers/libkrun
  [microvm]: https://github.com/infracloudio/awesome-microvm
  [ubuntu]: https://github.com/efrecon/krumiru/pkgs/container/krumiru-runner-ubuntu
  [fedora]: https://github.com/efrecon/krumiru/pkgs/container/krumiru-runner-fedora
  [msb]: https://github.com/superradcompany/microsandbox
  [krunvm]: https://github.com/containers/krunvm
  [crun]: https://github.com/containers/crun
  [podman]: https://github.com/containers/podman
  [demo]: https://raw.githubusercontent.com/efrecon/krumiru/main/demo/demo.gif


## Example

Provided you are at the root directory of this project, the following would create two runner loops (the `-n` option)
that are bound to *this* repository (the `efrecon/krumiru` principal).
Runners can also be registered at the `organization` or `enterprise` scope using the `-s` option.
In the example below, the value of the `-T` option should be an access [token][github-token].
In each loop, as soon as one job has been picked up and executed, a new pristine runner will be created and registered.

```bash
# This is just an example, it would adventure your token.
./orchestrator.sh -v -n 2 -- -T ghp_XXXX -p efrecon/krumiru
```

The project tries to have good default options and behaviour.
For example, the access token never reaches the microVMs, so workflows using your runners cannot read it,
see [GitHub Token][github-token].
The default is to create far-less capable runners than the GitHub [runners], i.e. 1G or memory and 2 vCPUs.
Unless otherwise specified, runners are named after their image, e.g. `ubuntu-krun-<id>` for `krumiru-runner-ubuntu`,
and carry the `krun` label and one with the distribution, e.g. `ubuntu`.
They also carry the `self-hosted`, `Linux` and architecture labels, e.g. `X64`, as GitHub runners do.

In the example above, the double-dash `--` separates options given to the user-facing [orchestrator]
from options to the loop implementation [runner] script.
All options appearing after the `--` will be blindly passed to the [runner] loop and script.
All scripts within the project accepts short options only and can either be controlled through options
or environment variables -- but CLI options have precedence.
Running scripts with the `-h` option will provide help and a list of those variables.
Variables starting with `ORCHESTRATOR_` will affect the behaviour of the [orchestrator],
while variables starting with `RUNNER_` will affect the behaviour of each [runner] (loop).

  [github-token]: docs/TOKEN.md


## Features

- Fully isolated GitHub [runners] on your [infrastructure][self], through microVM.
- container-like experience: microVMs boot quickly.
- No special network configuration
- Ephemeral runners, i.e. will start from a pristine "empty" state at each run.
- The access token never reaches the microVMs: runners are registered [just in time](docs/TOKEN.md) from the host,
  see the [security advisory](#security-advisory) for earlier releases.
- Run on amd64 and arm64 platforms, probably able to run on macOS with [msb].
- Standard "medium-sized" base OS installations (node, python, PowerShell, dev tools, etc.)
- Run on top of any OCI image -- base "OS" separated from runner installation.
- Support for registration at the repository, organisation and enterprise level.
- Support for github.com, but also local installations of the forge.
- Ability to mount local directories to cache local runner-based requirements or critical software tools.
- Good compatibility with the regular GitHub [runners]: same user ID, member of the `docker` group,
  password-less `sudo`, etc.
- Supports [msb] ([microsandbox][msb]), [krunvm] or the [krun][crun] runtime under [podman].
  When no runtime is specified, `msb` is preferred when available.
- In theory, the main [ubuntu] and [fedora] images should be able to be used
  in more traditional container-based solutions -- perhaps [sysbox]?
  Reports and/or changes are welcome.
- Relaying of the container daemon logs to provide for improved debugging of complex workflows.
- [Follows][packages] the release pace of the main [runner][gh-runner] project.
  The `latest` images (the default) will be the latest release of the runner.
- Reads [configuration](docs/CONFIG.md#configuration-files) to store configuration in `git` and/or hide secrets.
- Several [pools](docs/CONFIG.md#pools) of runners from a single orchestrator,
  e.g. with different images, runtimes, vCPUs or memory, each with a label to target it.
- Prevents secrets to leak into sub-processes.
- [Automated](.github/workflows/release.yml) [releases] with download checksums.
- Comes with an [installer](#installation), user- or host- level.

[sysbox]: https://github.com/nestybox/sysbox
[releases]: https://github.com/efrecon/krumiru/releases
[packages]: https://github.com/efrecon?tab=packages&repo_name=krumiru
[gh-runner]: https://github.com/actions/runner


## Security Advisory

Releases up to and including v0.3.4 pass the access token (PAT) to the microVMs, where jobs could read it.
Exploiting this needs malicious code in a workflow, e.g. a rogue action, that knows where to look for the PAT.
Upgrading is still recommended: read the [Security Advisory][advisory] for the details.

  [advisory]: docs/ADVISORY.md


## Installation

Each [release][releases] has an archive with the [orchestrator], the [runner] and their libraries.
Install them in one of these ways, all described in [Installation][install]:

- **Installer**: the [installer] downloads a release, checks it against its `SHA256SUMS`,
  and extracts it into a directory, or installs it onto the PATH with `-i`:

  ```bash
  curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
    sh -s -- -i
  ```

- **Manual**: download the archive of a release and its `SHA256SUMS`, check them, and extract the archive,
  see [Without the installer][manual].
- **Container**: run the orchestrator in a container, with `msb` as its only runtime,
  and only the KVM device of the host, see [In a container][container].

[orchestrator]: ./orchestrator.sh
[runner]: ./runner.sh
[install]: docs/INSTALL.md
[installer]: ./install/install.sh
[manual]: docs/INSTALL.md#without-the-installer
[container]: docs/INSTALL.md#in-a-container


## Requirements

This project is coded in pure POSIX shell and has only been tested on Linux.
The images are automatically [built] both for amd64 and arm64.
On macOS, only [msb] is supported, on Apple Silicon: podman runs containers in a Linux VM of its own,
and [krunvm] is used behind `buildah unshare`, which requires Linux.
CI runs the tests of the scripts that run on the host on macOS, but no runner has been run there yet.
Reports and PRs are welcome.

Apart from the standard UNIX binary utilities, you will need the following installed on the host.
Installation is easiest on Fedora (see original [issue] for installation on older versions).

- `curl`
- `jq`
- A compatible runtime, i.e. either (in order of preference when auto-detecting):
  - [`msb`][msb], the microsandbox CLI, version 0.7.9 or later.
    Avoid versions 0.8.2 and 0.8.3:
    they cannot pull images pinned to the digest of a multi-platform index, as runners are.
  - `krun` and [`podman`][podman].
  - `krunvm`, its [requirements] and `buildah`

Note: When opting for `msb` or `krunvm`, you do not need `podman`.

Read [msb][msb-doc] for where to get `msb`, and for how it handles the network and the mounts of the microVMs.

  [built]: https://github.com/efrecon/krumiru/blob/main/.github/workflows/images.yml
  [issue]: https://github.com/efrecon/krumiru/issues/22
  [requirements]: https://github.com/containers/krunvm#installation
  [msb-doc]: docs/MSB.md


## Configuration

The [orchestrator] reads `ORCHESTRATOR_` and `RUNNER_` variables from `krumiru.env` files,
e.g. `/etc/krumiru.env` or `~/.config/krumiru.env`, so configuration can be kept in `git` and secrets in files.
The environment takes precedence over the files, and options over both.
Several [pools](docs/CONFIG.md#pools) of different runners, e.g. small and large ones,
can run from a single orchestrator, each configured by its own file.
Read [Configuration][config] for the format of the files, how secrets are handled, and how to set up pools.

  [config]: docs/CONFIG.md


## Breaking Changes

Some releases need action when upgrading, e.g. new image names or a different default runtime.
Read [Breaking Changes][changes] before upgrading.

  [changes]: docs/CHANGES.md


## Limitations

- Linux host installation easiest on Fedora
- Inside the runners: Docker not supported.
  Replaced by `podman` in [emulation] mode.
- Inside the runners: No support for docker network,
  containers run in "host" (but: inside the microVM) networking mode only.
  This is alleviated by a docker [shim][docker-sh]
- Runner groups are looked up by name among the first 100 of the principal: give others by their identifier (`-G`).
- A runner killed mid-job, or left by a killed [runner] script, stays registered offline until GitHub removes it.

[emulation]: https://docs.podman.io/en/latest/markdown/podman-system-service.1.html
[docker-sh]: https://github.com/efrecon/krumiru/blob/main/docker/base/docker.sh


## Architecture and Design

Read [Architecture and Design][architecture] for how runner loops, images and microVMs work together.

  [architecture]: docs/ARCHITECTURE.md


## History

This project was written to control my anxeity to face my daughter's newly discovered eating disorder
and start helping her out of it.
It started as a rewrite of [this] project after having failed to run those images
inside the microVMs generated by [krunvm].

  [this]: https://github.com/myoung34/docker-github-actions-runner
