# Installation

Each [release][releases] has an archive with the scripts that run on the host:
the [orchestrator], the [runner] and their libraries.
The [installer] downloads the archive of a release and checks it against its `SHA256SUMS`.
It extracts it into a directory, or installs it onto the PATH.
It then prints the version of the installed scripts.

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

The installer creates the directory when it does not exist.
It uses `sudo` when it cannot write there, e.g. for `/opt/krumiru`.
`-n` is a dry run: it downloads and checks the release, and only logs what it would change on disk.
`-h` lists all options.
`-r v1.2.0` before the directory installs another release:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- -r v1.2.0 /opt/krumiru
```

## On the PATH

With `-i`, the directory is optional.
The scripts are linked as `krumiru-orchestrator` and `krumiru-runner`.
`INSTALL_CMD_PREFIX` changes the `krumiru` prefix.
The installer warns when the PATH does not find the links.
For a user, the release goes to `$XDG_DATA_HOME/krumiru` and the links to `$XDG_BIN_HOME`.
These default to `~/.local/share/krumiru` and `~/.local/bin`.
As root, they go to `/usr/local/share/krumiru` and `/usr/local/bin`, or under `INSTALL_PREFIX`:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- -i
```

When installing with `-i`, use `krumiru-orchestrator` in all [examples](../README.md#example).

## Without the installer

Download the archive and its `SHA256SUMS`, check the archive, and extract it:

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

[orchestrator.dockerfile][orchestrator-dockerfile] builds an image with the [orchestrator], the [runner] and [msb].
`msb` is then the only runtime.
This image is not one that the microVMs boot: the other dockerfiles under [docker][docker-dir] build those.
`msb` runs each microVM as one of its processes, inside the container.
It handles their network in userspace.
The container only needs the KVM device of the host:
no `--privileged`, no host network and no access to a container daemon.
The host must be Linux: Docker Desktop on macOS has no `/dev/kvm`.

[compose.yml][compose] is an example that reads the [PAT][github-token] from a file on the host.
It goes through a [Docker secret][docker-secrets] and `RUNNER_PAT_FILE`, see [Configuration Files][config-files]:

```bash
RUNNER_PAT_PATH=$HOME/.config/krumiru.pat \
RUNNER_PRINCIPAL=efrecon/krumiru \
  docker compose up -d
```

This pulls `ghcr.io/efrecon/krumiru:latest`, the latest release.
Releases are also tagged with their version, e.g. `v1.2.0`.
`v1.2` follows the latest release of 1.2, and `main` follows the main branch.
Add `--build` to build the image from your clone instead.

Without compose, the container takes the arguments of the [orchestrator]:

```bash
docker run -d --device /dev/kvm -v msb:/var/lib/microsandbox \
  -v "$HOME/.config/krumiru.env:/etc/krumiru.env:ro" \
  ghcr.io/efrecon/krumiru -v -n 2
```

- `msb` keeps its cache of runner images in `/var/lib/microsandbox`.
  Keep it on a volume, or the large runner image is pulled again at every start.
- When the container stops, each runner gets `KRUMIRU_MSB_STOP_TIMEOUT` seconds (default `10`) to stop.
  The [runner] script then removes it from GitHub.
  With `RUNNER_EPHEMERAL=1` or `0`, the runner must unregister itself within that time.
  Give the container more than Docker's default 10 seconds, or runners stay registered at GitHub.
  Use e.g. `docker stop -t 120`, or `stop_grace_period` in compose.
- Directories given to `-M` are paths inside the container.
  Mount them from the host into the container first.
- The container runs as root.
  It is untested with another user, which would need access to `/dev/kvm`, e.g. with `--group-add`.
- To build the image yourself, run `docker build -f docker/orchestrator.dockerfile -t krumiru .`.
  `MSB_VERSION` picks the release of `msb`, and `-V` prints the `VERSION` build argument.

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
