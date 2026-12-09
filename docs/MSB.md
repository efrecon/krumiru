# msb

[`msb`][microsandbox] is the CLI of microsandbox, which runs OCI images as microVMs.
It is the preferred runtime.
When no runtime is given, the scripts pick it first, before `podman+krun` and `krunvm`.
It is also the only runtime that works on macOS, on Apple Silicon.

## Installation

Download `msb` 0.7.9 or later from the [releases][msb-releases] of microsandbox.
Avoid versions 0.8.2 and 0.8.3.
They cannot pull images pinned to the digest of a multi-platform index, which runners are.
`msb` does not need `podman`.

`msb` is the default in a [container]: the image of the orchestrator contains `msb`, as its only runtime.
The container only needs the KVM device of the host.
`msb` handles the network of the microVMs in userspace.

  [microsandbox]: https://github.com/superradcompany/microsandbox
  [msb-releases]: https://github.com/superradcompany/microsandbox/releases
  [container]: INSTALL.md#in-a-container

## Network

With `msb`, sandboxes are created with `--net public`.
Jobs, which may be untrusted, can only reach the public internet.
They cannot reach hosts on private networks, nor the host itself.
To widen this, set the `KRUMIRU_MSB_NET` environment variable to another profile.
For example, `public,private` also reaches LAN hosts such as internal registries.
`all` also exposes the services of the host: avoid it unless you trust all jobs.
For finer control, set `KRUMIRU_MSB_NET_RULE` to [network rules][net-rule], passed to `msb create --net-rule`.
Rules are comma-separated, as `<action>[:<direction>]@<target>[:<proto>[:<ports>]]`.
They are evaluated before the rules of the profile, so they can widen or narrow it.
This example keeps the default profile, adds one registry on the LAN and blocks SSH everywhere:

```sh
KRUMIRU_MSB_NET_RULE='allow@192.168.1.10:tcp:5000,deny@any:tcp:22'
```

Prefer IP or CIDR targets for hosts reached over TLS:
by default, `msb` rejects HTTPS that only a hostname rule allows.

  [net-rule]: https://github.com/superradcompany/microsandbox/blob/main/docs/cli/sandbox-commands.mdx

## Mounts

With `msb`, `-M` mounts go through virtiofs.
virtiofs lacks extended attributes, which e.g. Docker in jobs needs.
Add the `kind=disk` option to a mount to get an ext4 disk instead:

```sh
# A disk private to each runner, removed with it, e.g. for Docker
runner.sh -M :/var/lib/docker:kind=disk,size=10G
# A named disk volume, created on first use and kept
runner.sh -M cache:/cache:kind=disk,size=20G
# An existing disk image on the host
runner.sh -M /srv/seed.qcow2:/seed:kind=disk,format=qcow2,ro
```

These are passed to `msb create --mount-owned`, `--mount-named` and `--mount-disk`.
A disk image is a path that starts with `/`, `./` or `../`.
A bare word always names a disk volume.
Only one runner at a time can write to a named disk volume: with several runners, prefer private disks.
Runners warn at start about named disk volumes mounted without `ro`.
Other runtimes mount named disks as directories, with a warning, and refuse disk images.
podman mounts private disks as anonymous volumes.
krunvm refuses them, as it needs a host directory.
