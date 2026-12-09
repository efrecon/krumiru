# Installation

Each [release][releases] has an archive with the scripts that run on the host,
i.e. the [orchestrator] and the [runner], and their libraries.
The [installer] downloads the archive of a release and checks it against its `SHA256SUMS`.
It then extracts it into a directory, or installs it onto the PATH.
It ends by printing the version of the installed scripts.

  [releases]: https://github.com/efrecon/krumiru/releases
  [orchestrator]: ../orchestrator.sh
  [runner]: ../runner.sh
  [installer]: ../install/install.sh

## Into a directory

Give the target directory as an argument:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- "$HOME/krumiru"
```

The target directory is created when it does not exist.
The installer uses `sudo` when it cannot write there, e.g. for `/opt/krumiru`.
`-n` is a dry run: it downloads and checks the release, but only logs what it would change on disk.
Pass `-r v1.2.0` before the directory to install another release, and `-h` to list all options:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- -r v1.2.0 /opt/krumiru
```

## On the PATH

With `-i`, the directory is optional and the scripts are linked as `krumiru-orchestrator` and `krumiru-runner`.
Set `INSTALL_CMD_PREFIX` to change the `krumiru` prefix.
The installer warns when the PATH does not find the links.
For a user, the release goes to `$XDG_DATA_HOME/krumiru` and the links to `$XDG_BIN_HOME`,
i.e. `~/.local/share/krumiru` and `~/.local/bin` by default.
As root, they go to `/usr/local/share/krumiru` and `/usr/local/bin`, or under `INSTALL_PREFIX`:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- -i
```

When installing with `-i`, use `krumiru-orchestrator` in all [examples](../README.md#example).

## Without the installer

Download the archive and its `SHA256SUMS`, check them, and extract the archive:

```bash
VERSION=v1.0.0  # Replace with the latest release
URL=https://github.com/efrecon/krumiru/releases/download/$VERSION
curl -fsSLO "$URL/krumiru-$VERSION.tar.gz"
curl -fsSLO "$URL/SHA256SUMS"
# On macOS, use shasum -a 256 -c instead of sha256sum -c
sha256sum -c SHA256SUMS && tar -xzf "krumiru-$VERSION.tar.gz"
cd "krumiru-$VERSION"
```

## In a container

[orchestrator.dockerfile][orchestrator-dockerfile] builds an image with the [orchestrator], the [runner]
and [msb], which is then the only runtime.
It is not one of the images that the microVMs boot, which the other dockerfiles under [docker][docker-dir] build.
`msb` runs each microVM as one of its processes, inside the container, and handles their network in userspace.
The container only needs the KVM device of the host:
no `--privileged`, no host network and no access to a container daemon.
The host must be Linux: Docker Desktop on macOS has no `/dev/kvm`.

[compose.yml][compose] is an example that reads the [PAT][github-token] from a file on the host,
through a [Docker secret][docker-secrets] and `RUNNER_PAT_FILE` (see [Configuration Files][config-files]):

```bash
RUNNER_PAT_PATH=$HOME/.config/krumiru.pat \
RUNNER_PRINCIPAL=efrecon/krumiru \
  docker compose up -d
```

This pulls the image `ghcr.io/efrecon/krumiru:latest`, the latest release.
Releases are also tagged with their version, e.g. `v1.2.0`, and `v1.2` follows the latest release of 1.2.
`main` follows the main branch.
Add `--build` to build the image from your clone instead.

Without compose, the arguments of the container are those of the [orchestrator]:

```bash
docker run -d --device /dev/kvm -v msb:/var/lib/microsandbox \
  -v "$HOME/.config/krumiru.env:/etc/krumiru.env:ro" \
  ghcr.io/efrecon/krumiru -v -n 2
```

- `msb` keeps its cache of runner images in `/var/lib/microsandbox`:
  keep it on a volume, or the large runner image is pulled again at every start.
- Stopping the container gives each runner `KRUMIRU_MSB_STOP_TIMEOUT` seconds (default `10`) to stop,
  before it is removed from GitHub.
  Give the container more time than Docker's default 10 seconds, e.g. `docker stop -t 120`
  or `stop_grace_period` in compose, or runners are left registered at GitHub.
- Directories given to `-M` are paths inside the container: mount them from the host into the container first.
- The container runs as root.
  It has not been tested with another user, which would need access to `/dev/kvm`, e.g. with `--group-add`.
- To build the image yourself, run `docker build -f docker/orchestrator.dockerfile -t krumiru .`.
  Build arguments: `MSB_VERSION` picks the release of `msb`, `VERSION` is printed by `-V`.

[orchestrator-dockerfile]: ../docker/orchestrator.dockerfile
[msb]: https://github.com/superradcompany/microsandbox
[docker-dir]: ../docker/
[compose]: ../compose.yml
[github-token]: TOKEN.md
[docker-secrets]: https://docs.docker.com/compose/how-tos/use-secrets/
[config-files]: CONFIG.md#configuration-files

## Version

`./orchestrator.sh -V` and `./runner.sh -V` print the version of the release.
They print `dev` from a clone of this repository.
