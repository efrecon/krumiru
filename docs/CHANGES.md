# Breaking Changes

Changes that need action when upgrading, most recent first.

## Runners are registered just in time

The [runner] script registers runners from the host, and passes only their JIT configuration to the microVMs,
see [GitHub Token][github-token].
When upgrading, check the following.

- **Images**: the [runner] script needs runner images with the new [entrypoint], which runs JIT runners.
  Pull the latest images, and rebuild custom images.
  To keep older images, set `RUNNER_EPHEMERAL=1`, with isolation only:
  without it (`-I`), older entrypoints cannot parse the `-e 1` they receive.
- **Names and labels**: the distribution comes from the name of the image, e.g. `ubuntu` in `krumiru-runner-ubuntu`,
  instead of the `/etc/os-release` of the image.
  For a custom image named otherwise, set `RUNNER_DISTRO`.
  Without it, runners are named `krun-<id>`, and only carry the `krun` label besides the standard ones.
- **Entrypoint**: its `-e` option takes a value, `jit`, `1` or `0`, instead of being a flag.
  With `-e jit`, `-t` is the JIT configuration.
- **Permissions**: the PAT also removes runners, and looks up runner groups.
  Both need the permissions it already had.

[runner]: ../runner.sh
[github-token]: TOKEN.md
[entrypoint]: ../docker/runner/entrypoint.sh

## The project is now called krumiru

The project was called `gh-runner-krunvm`, and lives at [efrecon/krumiru][repo].
Nothing of the old name is kept: when upgrading from v0.2.0 or earlier, check the following.

- **Installer**: the scripts are linked as `krumiru-orchestrator` and `krumiru-runner`,
  instead of `ghr-orchestrator` and `ghr-runner`.
  The default target is `krumiru` in the data directory, e.g. `~/.local/share/krumiru`.
  Previous installations are left in place: remove the `ghr-*` links and the `gh-runner-krunvm` directory by hand.
  The installer cannot install releases before v0.3.0, as their archives are named `gh-runner-krunvm-<version>.tar.gz`.
  Download those [without the installer](INSTALL.md#without-the-installer).
- **Configuration files**: the [orchestrator] reads `krumiru.env` and `.krumiru.env`,
  e.g. `~/.config/krumiru.env` or `/etc/krumiru.env`.
  Rename existing `gh-runner-krunvm.env` files, or keep the old names through `ORCHESTRATOR_ENVFILES`.
- **Environment variables**: `KRUNVM_RUNNER_MSB_NET`, `KRUNVM_RUNNER_MSB_STOP_TIMEOUT`
  and the other `KRUNVM_RUNNER_` variables are now `KRUMIRU_MSB_NET`, `KRUMIRU_MSB_STOP_TIMEOUT`, and so on.
  The old names are ignored.
- **Images**: the images are published under new names, and the old ones are no longer updated.

  | Before | Now |
  | --- | --- |
  | `ghcr.io/efrecon/runner-krunvm` | `ghcr.io/efrecon/krumiru` |
  | `ghcr.io/efrecon/runner-krunvm-<distro>` | `ghcr.io/efrecon/krumiru-runner-<distro>` |
  | `ghcr.io/efrecon/runner-krunvm-base-<distro>` | `ghcr.io/efrecon/krumiru-runner-base-<distro>` |

  The scripts are installed under `/opt/krumiru` in the images, instead of `/opt/gh-runner-krunvm`.
  As a result, the scripts only work with the new images.
  Rebuild custom runner images `FROM` a `krumiru-runner-base-<distro>` image,
  and update any `RUNNER_IMAGE` pointing to an old image.
- **Compose**: the project is called `krumiru`.
  Run `docker compose -p gh-runner-krunvm down` before upgrading.
  The cache of runner images starts empty, in the new `krumiru_msb` volume.
  Remove the old `gh-runner-krunvm_msb` volume.
- **microVM names**: microVMs are named `krumiru-<loop>-<id>` instead of `GH-runner-<loop>-<id>`.
  Set `ORCHESTRATOR_PREFIX`, or `RUNNER_PREFIX`, to `GH-runner` to keep the old names.
  The orchestrator no longer cleans up `GH-runner-*` microVMs left behind, e.g. by a crash: remove them by hand.
  The names of the runners at GitHub and their `krun` label do not change.

[orchestrator]: ../orchestrator.sh
[repo]: https://github.com/efrecon/krumiru

## `msb` is the preferred runtime

When no runtime is given (no `-R` option, the default), the scripts now pick [`msb`][msb] first,
before `podman+krun` and `krunvm`.
Hosts that have `msb` installed, even for other purposes, switch to it on upgrade.
The log says which runtime was selected: look for `Automatically selected msb`.

To keep the previous behaviour, pass the runtime explicitly, e.g. `-R podman` to [`orchestrator.sh`][orchestrator]
or [`runner.sh`][runner], or set `ORCHESTRATOR_RUNTIME=podman` or `RUNNER_RUNTIME=podman`.

To migrate to `msb`, check the following:

- **Network**: contrary to `podman+krun` and `krunvm`, jobs can only reach the public internet by default.
  Jobs that reach internal hosts, e.g. private registries, need a wider profile in `KRUMIRU_MSB_NET`,
  or rules in `KRUMIRU_MSB_NET_RULE`,
  see [Network][msb-net].
- **Mounts**: `-M` mounts are passed to `msb create --volume`, unless they opt in for a disk with `kind=disk`.
  The SELinux relabelling options `z` and `Z` are not supported by `msb` and are dropped; `ro` and `rw` are kept.
  Relative host directories that exist are made absolute.
  Any other source that is not an absolute path, e.g. `cache` when there is no `./cache`, is a named `msb` volume,
  and a warning is logged.
- **Images**: `msb` keeps its own image cache.
  The first run pulls the runner image again.
  Clean it with `msb image prune` rather than through `podman`.
  `msb` never refreshes a tag it already has in its cache.
  Instead, the image tag is resolved to the digest it points to at the registry,
  and runners are started from `image@sha256:...`, so a new version is only downloaded when the tag has moved.
  The tag is resolved again every `RUNNER_REFRESH` seconds (default `3600`, `0` for before every runner).
  When the tag has moved, older digests of the image are removed from the cache,
  except the `RUNNER_KEEP` (default `2`, `0` to keep all) most recently pulled ones, and the ones still in use.
  When the registry cannot be queried, e.g. a private image, the tag is used as is.
- **Stopping**: `msb stop` powers sandboxes off without giving their processes time to clean up.
  Instead, the entrypoint gets `TERM` first, so the runner can unregister from GitHub,
  and the sandbox is stopped once it has ended, or after `KRUMIRU_MSB_STOP_TIMEOUT` seconds (default `10`).
  A sandbox that does not stop within the same time is killed.
  The entrypoint runs as a detached `msb` job: interrupting the scripts, e.g. with `ctrl+c`,
  does not kill it before it has unregistered.

[msb]: https://github.com/superradcompany/microsandbox
[msb-net]: MSB.md#network
