<div align="center">

# krumiru

<img src="krumiru.svg" alt="krumiru logo: three krumiri biscuits" width="160">

**Ephemeral, fully isolated GitHub runners in fast-booting microVMs.**

</div>

<br>

`krumiru`, short for krun-based microVM runners, was called `gh-runner-krunvm` before.
It creates ephemeral, [self-hosted][self] GitHub [runners] on [libkrun].
Each runner is a fully isolated [microVM][microvm] in your infrastructure.
MicroVMs boot fast, close to the experience of containers.
They boot from the multi-platform OCI images of this project: [ubuntu] (default) or [fedora].
The microVMs run under [msb], [krunvm], or [krun][crun] and [podman].

<p align="right">
  <a href="https://madebyhuman.iamjarl.com"><img src="https://madebyhuman.iamjarl.com/badges/co-created-white.svg" alt="Co-created with AI" height="40"></a>
</p>

<div align="center">

![Demo][demo]

</div>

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

From the root of this project, the following creates two runner loops (`-n`)
for *this* repository, the `efrecon/krumiru` principal.
The `-s` option registers runners at the `organization` or `enterprise` scope instead.
`-T` is an access [token][github-token].
Once a runner has run one job, its loop creates and registers a new, pristine runner.

```bash
# Example only: do not put a real token on the command line.
./orchestrator.sh -v -n 2 -- -T ghp_XXXX -p efrecon/krumiru
```

The defaults are conservative.
The access token never reaches the microVMs, so workflows cannot read it, see [GitHub Token][github-token].
Runners are much smaller than the GitHub [runners]: 1 GiB of memory and 2 vCPUs.
By default, runners are named after their image, e.g. `ubuntu-krun-<id>` for `krumiru-runner-ubuntu`.
They carry the `krun` label and one for the distribution, e.g. `ubuntu`.
Like GitHub runners, they also carry the `self-hosted`, `Linux` and architecture labels, e.g. `X64`.

The `--` separates the options of the [orchestrator] from those of the [runner] script.
Options after `--` go unchanged to every [runner] loop.
All scripts take short options only.
Environment variables set the same values, and options take precedence.
`-h` prints the help and the list of variables.
`ORCHESTRATOR_` variables configure the [orchestrator], `RUNNER_` variables each [runner] loop.
Both can also be kept in `krumiru.env` files, see [Configuration][config].

  [github-token]: docs/TOKEN.md
  [config]: docs/CONFIG.md


## Features

- Fully isolated GitHub [runners] on your [infrastructure][self], in microVMs.
- Close to containers: microVMs boot quickly.
- No special network configuration.
- Ephemeral runners: each starts from a pristine, empty state.
- By default, the access token never reaches the microVMs.
  Runners are registered [just in time](docs/TOKEN.md) from the host.
- Runs on amd64 and arm64, and probably on macOS with [msb].
- Standard, medium-sized OS installations: node, python, PowerShell, dev tools, etc.
- Runs on top of any OCI image: the base OS is separate from the runner installation.
- Registers runners at the repository, organisation or enterprise level.
- Works with github.com and with self-hosted installations of the forge.
- Mounts local directories, e.g. to cache dependencies or tools.
- Compatible with the GitHub [runners]: same user ID, member of the `docker` group, password-less `sudo`, etc.
- Supports [msb] ([microsandbox][msb]), [krunvm], or the [krun][crun] runtime under [podman].
  Without a runtime given, `msb` is preferred when available.
- The [ubuntu] and [fedora] images might also work in container-based solutions, e.g. [sysbox].
  Reports and changes are welcome.
- Relays the logs of the container daemon, to help debug complex workflows.
- [Follows][packages] the releases of the GitHub [runner][gh-runner].
  The `latest` images, the default, have its latest release.
- Reads [configuration files](docs/CONFIG.md#configuration-files), to keep configuration in `git` and secrets apart.
- Several [pools](docs/CONFIG.md#pools) of runners from one orchestrator,
  e.g. with different images, runtimes, vCPUs or memory, each with a label to target it.
- Keeps secrets away from sub-processes.
- [Automated](.github/workflows/release.yml) [releases] with checksums.
- Comes with an [installer](#installation), for a user or the whole host.
- A thorough [test suite][tests], run in CI under dash, bash and busybox ash.
  Pull requests must pass it to be merged.

[sysbox]: https://github.com/nestybox/sysbox
[releases]: https://github.com/efrecon/krumiru/releases
[packages]: https://github.com/efrecon?tab=packages&repo_name=krumiru
[gh-runner]: https://github.com/actions/runner
[tests]: CONTRIBUTING.md#tests


## Security Advisory

Releases up to and including v0.3.4 pass the access token (PAT) to the microVMs, where jobs could read it.
Exploiting this needs malicious code in a workflow, e.g. a rogue action, that knows where to look for the PAT.
Upgrading is still recommended.
See the [Security Advisory][advisory] for details.

  [advisory]: docs/ADVISORY.md


## Installation

Each [release][releases] has an archive with the [orchestrator], the [runner] and their libraries.
[Installation][install] describes three ways to install them:

- **Installer**: the [installer] downloads a release and checks it against its `SHA256SUMS`.
  It extracts it into a directory, or installs it onto the PATH with `-i`:

  ```bash
  curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
    sh -s -- -i
  ```

- **Manual**: download the archive and its `SHA256SUMS`, check them, and extract the archive.
  See [Without the installer][manual].
- **Container**: run the orchestrator in a container, with `msb` as its only runtime.
  The container only needs the KVM device of the host, see [In a container][container].

[orchestrator]: ./orchestrator.sh
[runner]: ./runner.sh
[install]: docs/INSTALL.md
[installer]: ./install/install.sh
[manual]: docs/INSTALL.md#without-the-installer
[container]: docs/INSTALL.md#in-a-container


## Requirements

The project is written in POSIX shell and only tested on Linux.
The images are [built] for amd64 and arm64.
macOS supports [msb] only, on Apple Silicon.
There, podman runs containers in a Linux VM of its own, and [krunvm] runs behind `buildah unshare`, which needs Linux.
CI tests the host scripts on macOS, but no runner has run there yet.
Reports and PRs are welcome.

Besides the standard UNIX utilities, the host needs the following.
Installation is easiest on Fedora; see the original [issue] for older versions.

- `curl`
- `jq`
- A runtime, in order of preference when none is given:
  - [`msb`][msb], the microsandbox CLI, version 0.7.9 or later.
    Avoid versions 0.8.2 and 0.8.3:
    they cannot pull images pinned to the digest of a multi-platform index, as runners are.
  - `krun` and [`podman`][podman].
  - `krunvm`, its [requirements] and `buildah`

`msb` and `krunvm` do not need `podman`.

[msb][msb-doc] tells where to get `msb`, and how it handles the network and mounts of the microVMs.

  [built]: https://github.com/efrecon/krumiru/blob/main/.github/workflows/images.yml
  [issue]: https://github.com/efrecon/krumiru/issues/22
  [requirements]: https://github.com/containers/krunvm#installation
  [msb-doc]: docs/MSB.md


## Configuration

The [orchestrator] reads `ORCHESTRATOR_` and `RUNNER_` variables from `krumiru.env` files,
e.g. `/etc/krumiru.env` or `~/.config/krumiru.env`.
Configuration can then live in `git`, and secrets in files.
The environment takes precedence over the files, and options over both.
One orchestrator can run several [pools](docs/CONFIG.md#pools) of runners, e.g. small and large ones.
Each pool has its own file.
[Configuration][config] describes the files, secrets and pools.


## Breaking Changes

Some releases need action when upgrading, e.g. new image names or another default runtime.
Read [Breaking Changes][changes] before upgrading.

  [changes]: docs/CHANGES.md


## Limitations

- Installation on a Linux host is easiest on Fedora.
- Inside the runners, Docker is not supported.
  `podman` replaces it, in [emulation] mode.
- Inside the runners, Docker networks are not supported.
  Containers only run in host networking mode, i.e. the network of the microVM.
  A docker [shim][docker-sh] works around this, adding `--network host` to the commands that need it.
- Runner groups are looked up by name among the first 100 of the principal.
  Give others by their identifier (`-G`).
- A runner killed mid-job, or left by a killed [runner] script, stays registered offline until GitHub removes it.

[emulation]: https://docs.podman.io/en/latest/markdown/podman-system-service.1.html
[docker-sh]: https://github.com/efrecon/krumiru/blob/main/docker/base/docker.sh


## Architecture and Design

[Architecture and Design][architecture] describes how runner loops, images and microVMs work together.

  [architecture]: docs/ARCHITECTURE.md


## History

This project was written to control my anxiety to face my daughter's newly discovered eating disorder
and start helping her out of it.
It started as a rewrite of [this] project after having failed to run those images
inside the microVMs generated by [krunvm].

  [this]: https://github.com/myoung34/docker-github-actions-runner
