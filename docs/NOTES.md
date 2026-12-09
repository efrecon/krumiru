# Notes

## krunvm

### Installation

To install [krunvm] on Fedora, follow its [instructions].

  [krunvm]: https://github.com/containers/krunvm
  [instructions]: https://github.com/containers/krunvm?tab=readme-ov-file#fedora

### Running

Running requires [adding] `buildah unshare` in front of all examples.
The `create` command explains why.

krunvm creates micro VMs from any OCI image, e.g. ubuntu, but `docker` cannot run in them.
Prefer Fedora images and `podman`, which emulates `docker`.

The following command prepares a VM from the `fedora` image.
`dnf` needs 1024M of memory to install packages.
The `-p` option maps ports.

```bash
buildah unshare \
  krunvm create fedora:latest \
    --cpus 2 \
    --mem 1024 \
    --name fedora \
    -v /home/emmanuel/tmp:/efr_tmp
```

The following command runs a micro VM from the one prepared above, called `fedora`.
`/bin/bash` gives a decent prompt, the default is `/bin/sh`.
`start` can change the number of vCPUs or the memory, but not map ports.
Ports can only be mapped at creation.

```bash
buildah unshare \
  krunvm start fedora \
    /bin/bash
```

A micro VM is like a container.
It ends as soon as its process ends, e.g. `/bin/bash`.

  [adding]: https://aur.archlinux.org/packages/krunvm-git

### Podman

At the Fedora prompt, inside a running micro VM, install `podman`:

```bash
dnf -y install podman
```

To create containers, [edit] `/etc/containers/containers.conf` and give it the following content:

```ini
[containers]
netns="host"
```

You can then create containers with the `podman` CLI, e.g.

```bash
podman run hello-world
```

  [edit]: https://github.com/containers/krunvm/issues/30#issuecomment-1214048495

## Runner

### Docker Images

The [project] publishes several docker [images].
They contain docker-in-docker, which does not work in micro VMs.

These images have `podman` installed, but miss packages: `podman info` fails.
`podman` usually works better on Fedora, which is probably a better base for the runners.

  [project]: https://github.com/myoung34/docker-github-actions-runner
  [images]: https://hub.docker.com/r/myoung34/github-runner

#### Base Image

The images are built from a [base] image, derived from Debian.
The GitHub workflow changes the `FROM` image to build them on top of Debian or Ubuntu.
The base image contains, among others:

- `git` at its latest version, with LFS.
- The `aws-cli`, downloaded as a `zip`, so `unzip` must be present.
- The entire `docker`.
  `docker-compose` is an alias to the `compose` plugin with the `--compatibility` flag.
- `podman`, `buildah` and `skopeo`.
- The `gh` (GitHub) CLI, at its latest version.
- `yq`.
- PowerShell (`pwsh`), at its latest version.

The image creates a `runner` user that can `sudo`.
The user is a member of the `docker` group, so it can create containers.

  [base]: https://github.com/myoung34/docker-github-actions-runner/blob/master/Dockerfile.base

#### Main Image

The [main] image adds the runner and the scripts of the project.
It ends by running the [entrypoint], which prepares the environment and runs the runner.
In most cases, the runner runs as the `runner` user.

  [main]: https://github.com/myoung34/docker-github-actions-runner/blob/master/Dockerfile
  [entrypoint]: https://github.com/myoung34/docker-github-actions-runner/blob/master/entrypoint.sh

## Organisation of the GitHub Runners

The logged in user is called `runner`, with user id `1001` and group `127`.
Its main group is `docker`.
Its home directory is `/home/runner`.
Repositories are checked out under its `work` directory by default.

The home directory also holds a `runners` directory.
It contains a `tgz` file per runner version that has existed on the machine, e.g. `2.313.0.tgz`.
It also contains a directory per version with the installation files, e.g. `2.313.0`.
These hold the scripts to configure and run the runner, e.g. `config.sh` and `run.sh`.
They also hold hidden files with the configuration, including the live configuration of the runner.
For example, `.runner` seems to hold part of the configuration.
`.path` and `.env` seed, or are, the files that `GITHUB_PATH` and `GITHUB_ENV` point to.

The hosted tool cache is at `/opt/hostedtoolcache`, owned by `runner:docker`.
`/opt/actionarchivecache` has the same owner.
