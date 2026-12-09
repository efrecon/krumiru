# Security Advisory

Releases up to and including v0.3.4 pass the access token (PAT) to the microVMs, where jobs could read it.
This includes the releases published as `gh-runner-krunvm`.
Exploiting this needs malicious code that runs on one of your runners and knows where to look for the PAT.
That code would come from a workflow, or more likely from an action or a dependency of a workflow.
This is unlikely, and workflows that only run code you trust cannot leak the token.

In these releases, the [runner] script passes the PAT to each microVM.
Its [entrypoint] uses the PAT to request a registration token at start, and a remove token at the end.
Jobs have password-less `sudo` in the microVM, as on GitHub runners.
Code run by a job can therefore read the PAT.
It can find it in the memory of the entrypoint, or in the process table when the remove token is requested.
With `-I` (no isolation), the PAT is even on the command line of the entrypoint.
The PAT stays valid after the microVM is gone, until it expires or is revoked.
Depending on its [scope](TOKEN.md), whoever holds it can register their own runners or remove yours.
For a repository, they can also change its settings.

Anyone who can push a workflow can target your runners through their labels.
So can anyone who can change an action or a dependency that a workflow runs.
Ephemeral runners and pristine microVMs do not help: the token is what a job can take away.

The first release after v0.3.4 fixes this ([#63][issue-63]).
With the default `RUNNER_EPHEMERAL=jit`, runners are registered [just in time](TOKEN.md) from the host.
The PAT then never reaches the microVMs.
`RUNNER_EPHEMERAL=1` or `0`, e.g. to keep older images, still passes it to them.
If you have run an affected release:

1. Upgrade both the scripts on the host and the runner images.
   See [Runners are registered just in time](CHANGES.md#runners-are-registered-just-in-time).
1. Rotate the PAT.
   Give the new one an expiry date and the narrowest [permissions](TOKEN.md).
1. Check the runners and the settings of the repository, organisation or enterprise for changes you did not make.
1. Restrict the actions that workflows can use, e.g. to verified creators.
   Pin them to a commit SHA.

Until you can upgrade, limit who can push workflows, and only use actions you trust.

  [runner]: ../runner.sh
  [entrypoint]: ../docker/runner/entrypoint.sh
  [issue-63]: https://github.com/efrecon/krumiru/issues/63
