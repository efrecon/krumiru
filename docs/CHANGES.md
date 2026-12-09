# Breaking Changes

Changes that need action when upgrading, most recent first.

## Runners are registered just in time

The [runner] script registers runners from the host.
The microVMs only get their JIT configuration, see [GitHub Token][github-token].
When upgrading, check the following.

- **Images**: the [runner] script needs runner images with the new [entrypoint], which runs JIT runners.
  Pull the latest images, and rebuild custom images.
  To keep older images, set `RUNNER_EPHEMERAL=1` and keep isolation.
  Without isolation (`-I`), older entrypoints cannot parse the `-e 1` they receive.
- **Names and labels**: with JIT registration, the distribution comes from the image name,
  e.g. `ubuntu` in `krumiru-runner-ubuntu`.
  The `/etc/os-release` of the image is no longer read.
  For a custom image named otherwise, set `RUNNER_DISTRO`.
  Without it, runners are named `krun-<id>`.
  Besides the standard labels, they only carry `krun`.
  With `RUNNER_EPHEMERAL=1` or `0`, the entrypoint still names and labels runners from `/etc/os-release`.
- **Entrypoint**: its `-e` option takes a value, `jit`, `1` or `0`, instead of being a flag.
  With `-e jit`, `-t` is the JIT configuration.
- **Permissions**: the PAT also removes runners and looks up runner groups.
  Both need the permissions it already had.

[runner]: ../runner.sh
[github-token]: TOKEN.md
[entrypoint]: ../docker/runner/entrypoint.sh

## The project is now called krumiru

The project was called `gh-runner-krunvm`, and lives at [efrecon/krumiru][repo].
Nothing of the old name is kept.
When upgrading from v0.2.0 or earlier, check the following.

- **Installer**: the scripts are linked as `krumiru-orchestrator` and `krumiru-runner`,
  instead of `ghr-orchestrator` and `ghr-runner`.
  The default target is `krumiru` in the data directory, e.g. `~/.local/share/krumiru`.
  Previous installations are left in place.
  Remove the `ghr-*` links and the `gh-runner-krunvm` directory by hand.
  The installer cannot install releases before v0.3.0: their archives are named `gh-runner-krunvm-<version>.tar.gz`.
  Download those [without the installer](INSTALL.md#without-the-installer).
- **Configuration files**: the [orchestrator] reads `krumiru.env` and `.krumiru.env`,
  e.g. `~/.config/krumiru.env` or `/etc/krumiru.env`.
  Rename existing `gh-runner-krunvm.env` files, or keep the old names through `ORCHESTRATOR_ENVFILES`.
- **Environment variables**: the `KRUNVM_RUNNER_` variables are now `KRUMIRU_` variables.
  For example, `KRUNVM_RUNNER_MSB_NET` is now `KRUMIRU_MSB_NET`.
  The old names are ignored.
- **Images**: the images have new names.
  The old ones are no longer updated.

  | Before | Now |
  | --- | --- |
  | `ghcr.io/efrecon/runner-krunvm` | `ghcr.io/efrecon/krumiru` |
  | `ghcr.io/efrecon/runner-krunvm-<distro>` | `ghcr.io/efrecon/krumiru-runner-<distro>` |
  | `ghcr.io/efrecon/runner-krunvm-base-<distro>` | `ghcr.io/efrecon/krumiru-runner-base-<distro>` |

  The images install the scripts under `/opt/krumiru` instead of `/opt/gh-runner-krunvm`.
  The scripts therefore only work with the new images.
  Rebuild custom runner images `FROM` a `krumiru-runner-base-<distro>` image.
  Update any `RUNNER_IMAGE` that points to an old image.
- **Compose**: the project is called `krumiru`.
  Run `docker compose -p gh-runner-krunvm down` before upgrading.
  The cache of runner images starts empty, in the new `krumiru_msb` volume.
  Remove the old `gh-runner-krunvm_msb` volume.
- **microVM names**: microVMs are named `krumiru-<loop>-<id>` instead of `GH-runner-<loop>-<id>`.
  To keep the old names, set `ORCHESTRATOR_PREFIX` or `RUNNER_PREFIX` to `GH-runner`.
  The orchestrator no longer cleans up `GH-runner-*` microVMs left behind, e.g. by a crash.
  Remove them by hand.
  Runner names at GitHub and their `krun` label do not change.

[orchestrator]: ../orchestrator.sh
[repo]: https://github.com/efrecon/krumiru

## `msb` is the preferred runtime

When no runtime is given (no `-R` option), the scripts now pick [`msb`][msb] first,
before `podman+krun` and `krunvm`.
Hosts with `msb` installed, even for other purposes, switch to it on upgrade.
The log names the selected runtime: look for `Automatically selected msb`.

To keep the previous behaviour, pass the runtime explicitly.
For example, give `-R podman` to [`orchestrator.sh`][orchestrator] or [`runner.sh`][runner].
Or set `ORCHESTRATOR_RUNTIME=podman` or `RUNNER_RUNTIME=podman`.

To migrate to `msb`, check the following.

- **Network**: by default, jobs can only reach the public internet, unlike with `podman+krun` and `krunvm`.
  Jobs that reach internal hosts, e.g. private registries, need a wider profile in `KRUMIRU_MSB_NET`.
  Rules in `KRUMIRU_MSB_NET_RULE` also work, see [Network][msb-net].
- **Mounts**: `-M` mounts are passed to `msb create --volume`.
  Mounts with `kind=disk` get a disk instead.
  `msb` does not support the SELinux relabelling options `z` and `Z`, so they are dropped.
  `ro` and `rw` are kept.
  Relative host directories that exist are made absolute.
  Any other source that is not an absolute path is a named `msb` volume, and a warning is logged.
  For example, `cache` is a volume when there is no `./cache`.
  With `kind=disk`, a bare word such as `cache` always names a disk volume, without a warning.
- **Images**: `msb` keeps its own image cache, so the first run pulls the runner image again.
  Clean it with `msb image prune`, not through `podman`.
  `msb` never refreshes a tag it already has in its cache.
  Instead, the scripts resolve the tag to its digest at the registry, and start runners from `image@sha256:...`.
  A new version is only downloaded when the tag has moved.
  The tag is resolved again every `RUNNER_REFRESH` seconds: default `3600`, `0` for before every runner.
  When the tag has moved, older digests of the image are removed from the cache.
  The `RUNNER_KEEP` most recently pulled digests are kept (default `2`, `0` to keep all), as are those in use.
  When the registry cannot be queried, e.g. for a private image, the tag is used as is.
- **Stopping**: `msb stop` powers sandboxes off without giving their processes time to clean up.
  Instead, the entrypoint gets `TERM` first, so the runner can unregister from GitHub.
  The sandbox is stopped once the entrypoint has ended, or after `KRUMIRU_MSB_STOP_TIMEOUT` seconds (default `10`).
  A sandbox that does not stop within the same time is killed.
  The entrypoint runs as a detached `msb` job.
  Interrupting the scripts, e.g. with `ctrl+c`, does not kill it before it has unregistered.

[msb]: https://github.com/superradcompany/microsandbox
[msb-net]: MSB.md#network
