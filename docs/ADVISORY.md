# Security Advisory

Releases up to and including v0.3.4 pass the access token (PAT) to the microVMs, where jobs could read it.
This includes the releases published as `gh-runner-krunvm`.
Exploiting this requires a bad actor: a workflow, or more likely an action or a dependency used in a workflow,
that runs malicious code on one of your runners, and that knows where to look for the PAT.
This is unlikely, and workflows that only run code you trust cannot leak the token.

In these releases, the [runner] script passes the PAT to each microVM,
whose [entrypoint] uses it to request a registration token at start, and a remove token at the end.
Jobs have password-less `sudo` in the microVM, as on GitHub runners.
Code run by a job can therefore read the PAT,
e.g. from the memory of the entrypoint, or from the process table when the remove token is requested.
With `-I` (no isolation), the PAT is even on the command line of the entrypoint.
The PAT stays valid after the microVM is gone, until it expires or is revoked.
Depending on the [scope](TOKEN.md), whoever holds it can register their own runners, remove yours,
or, for a repository, change its settings.

Anyone who can push a workflow, or change an action or a dependency that a workflow runs,
can target your runners through their labels.
Ephemeral runners and pristine microVMs do not help: the token is what a job can take away.

The first release after v0.3.4 fixes this ([#63][issue-63]):
runners are registered [just in time](TOKEN.md) from the host, and the PAT never reaches the microVMs.
If you have run an affected release:

1. Upgrade both the scripts on the host and the runner images,
   see [Runners are registered just in time](CHANGES.md#runners-are-registered-just-in-time).
1. Rotate the PAT, and give the new one an expiry date and the narrowest [permissions](TOKEN.md).
1. Check the runners and the settings of the repository, organisation or enterprise for changes you did not make.
1. Restrict the actions that workflows can use, e.g. to verified creators, and pin them to a commit SHA.

Until you can upgrade, limit who can push workflows, and only use actions you trust.

  [runner]: ../runner.sh
  [entrypoint]: ../docker/runner/entrypoint.sh
  [issue-63]: https://github.com/efrecon/krumiru/issues/63
