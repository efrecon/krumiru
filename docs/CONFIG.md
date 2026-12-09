# Configuration

## Configuration Files

The [orchestrator] reads `ORCHESTRATOR_` and `RUNNER_` variables from env files before parsing its options.
It looks for `krumiru.env`, then `.krumiru.env`, in each of these directories, in order:
`/etc`, `/usr/local/etc`, `$XDG_CONFIG_HOME` (default `~/.config`) and `$HOME`.
It reads all files found, and later files override earlier ones.
The environment takes precedence over the files, and options over both.
Variables read from the files are exported, so the [runner] loops see them too.
Secrets are an exception, wherever they come from: `RUNNER_PAT`, `RUNNER_TOKEN` and `RUNNER_SECRET`.
Only the [runner] loops get them, not the other commands the scripts run, e.g. `podman` or `msb`.
With `-I` (no isolation), they are options of the entrypoint, so they appear on the command line of the runtime.

Files contain `KEY=VALUE` lines, with optional `export`, quotes and `#` comments.
Values are never evaluated: `$HOME` stays `$HOME`.
Other variables are ignored, with a warning.

```bash
# ~/.config/krumiru.env
ORCHESTRATOR_RUNNERS=2
RUNNER_PRINCIPAL=efrecon/krumiru
RUNNER_PAT=ghp_XXXX
```

- A variable ending with `_FILE` sets the variable without the suffix to the content of the file it points to.
  Trailing newlines are removed.
  This is meant for [Docker secrets][docker-secrets], e.g. `RUNNER_PAT_FILE=/run/secrets/github_pat`.
  It works in the environment and in the files.
  In a file, relative paths are relative to the file itself.
  The rules above apply to the name without the suffix.
  So `RUNNER_PAT_FILE` reads a secret, and a `RUNNER_PAT` in the environment wins over a `RUNNER_PAT_FILE` in a file.
  When both are in the environment, `RUNNER_PAT` wins with a warning, even when it is empty.
  [`runner.sh`][runner] also reads `RUNNER_` variables ending with `_FILE` from its environment.
- Restrict access to files that hold a token, e.g. `chmod 600`.
  The [orchestrator] warns when others can read a file that sets `RUNNER_PAT`, `RUNNER_TOKEN` or `RUNNER_SECRET`.
  It also warns when others can write to a file, or when a file is owned by neither you nor root.
  The same goes for files these secrets are read from, e.g. through `RUNNER_PAT_FILE`:
  it warns when others can read or write them.
- To change where files are looked for, set `ORCHESTRATOR_PATH` and `ORCHESTRATOR_ENVFILES` in the environment.
  The first holds colon-separated directories, the second space-separated names.
  They cannot be set from the files, nor through `ORCHESTRATOR_PATH_FILE` or `ORCHESTRATOR_ENVFILES_FILE`.
- The [orchestrator] sets `RUNNER_PREFIX`, `RUNNER_VERBOSE`, `RUNNER_LOG` and `RUNNER_RUNTIME`
  from their `ORCHESTRATOR_` counterparts: set those instead.
  It also sets `RUNNER_POOL`, see [Pools](#pools).
- Files are read before options are parsed, so `-v` does not log which files are read.
  Set `ORCHESTRATOR_VERBOSE=1` in the environment for that.

[orchestrator]: ../orchestrator.sh
[runner]: ../runner.sh
[docker-secrets]: https://docs.docker.com/compose/how-tos/use-secrets/

## Pools

By default, all runner loops are alike.
*Pools* run different types of runners on the same host, e.g. small and large ones, or another image or runtime.
List them in `ORCHESTRATOR_POOLS`, or with the repeatable `-P` option.
`-P` replaces the pools of the files and of the environment.
Each pool has its own env file, `krumiru.d/<pool>.env`, looked up in the same directories as `krumiru.env`.
A pool can also be the path to its env file, e.g. `-P ./gpu.env`, for a pool called `gpu`.
Pool names are made of lowercase letters and digits only.

```bash
# /etc/krumiru.env: common to all pools
RUNNER_SCOPE=org
RUNNER_PRINCIPAL=acme
RUNNER_PAT_FILE=/etc/krumiru.pat
ORCHESTRATOR_POOLS="small large fedora"

# /etc/krumiru.d/small.env
ORCHESTRATOR_RUNNERS=4
RUNNER_CPUS=2
RUNNER_MEMORY=2048

# /etc/krumiru.d/large.env
ORCHESTRATOR_RUNNERS=1
RUNNER_CPUS=8
RUNNER_MEMORY=16384

# /etc/krumiru.d/fedora.env
ORCHESTRATOR_RUNNERS=2
ORCHESTRATOR_RUNTIME=podman+krun
RUNNER_IMAGE=ghcr.io/efrecon/krumiru-runner-fedora:latest
```

Runners always carry the name of their pool as an extra label.
Workflows pick a pool with it, e.g. `runs-on: [self-hosted, large]`.
Loops, their microVMs and their runners are named after their pool, e.g. `krumiru-large-1-xxxx`.
Loops of all pools are started one after the other, in the order of the pools.

- The files of a pool follow the format and rules of the [configuration files](#configuration-files).
  They can only set `ORCHESTRATOR_RUNNERS`, `ORCHESTRATOR_RUNTIME` and `RUNNER_` variables.
  Other `ORCHESTRATOR_` variables apply to all pools: they are ignored, with a warning.
- They override `krumiru.env`, but not the environment nor options, which apply to all pools.
  `-n` sets the number of runners of every pool, and options after `--` go to every [runner] loop.
  Keep what differs between pools out of the environment, e.g. out of the `environment` of compose.
  This includes secrets: a pool can have its own `RUNNER_PAT`, e.g. for another principal,
  unless `RUNNER_PAT` is in the environment.
- Pools can use different runtimes.
  When stopped, the [orchestrator] removes the microVMs of all of them.
- Pools are not checked against the resources of the host.
  All runners together can use more vCPUs and memory than the host has.
- With `msb`, every loop removes old images of its repository, keeping `RUNNER_KEEP`, see [runner].
  Pools that run different tags of the same repository can remove each other's images.
  These images are then pulled again.
  Images in use are never removed.
  Increase `RUNNER_KEEP` for these pools, or use different repositories.
- The [runner] script adds the pool label when it registers runners [just in time](TOKEN.md).
  With `RUNNER_EPHEMERAL` set to `1` or `0`, the `entrypoint.sh` of the runner images adds it.
  Only images built from the version that introduced pools do this.
  Older images ignore it, except with `-I`, where they fail on the unknown `-P` option.

In a container, [compose.yml][compose] can carry the files of the pools as [configs][compose-configs]:

```yaml
services:
  orchestrator:
    environment:
      ORCHESTRATOR_POOLS: small large
    configs:
      - source: small
        target: /etc/krumiru.d/small.env
      - source: large
        target: /etc/krumiru.d/large.env

configs:
  small:
    content: |
      ORCHESTRATOR_RUNNERS=2
      RUNNER_CPUS=2
  large:
    content: |
      ORCHESTRATOR_RUNNERS=1
      RUNNER_CPUS=8
      RUNNER_MEMORY=16384
```

Then remove `ORCHESTRATOR_RUNNERS` from the `environment` of the example.
It would win over the files of the pools.

  [compose]: ../compose.yml
  [compose-configs]: https://docs.docker.com/reference/compose-file/configs/
