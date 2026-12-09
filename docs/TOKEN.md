# GitHub Token

The [runner] script needs a [PAT][pat] to register the runners at the principal.
With the default `RUNNER_EPHEMERAL=jit`, the token stays on the host.
Before starting each microVM, the [runner] script creates the configuration of a [just-in-time][jit] runner.
Only that configuration reaches the microVM.
It is good for that one runner only, and GitHub removes the runner after its job.
The [runner] script also removes the runners that never got a job, e.g. at the end of their lifetime (`-k`).
For organisations and enterprises, it looks up runner groups (`-G`) by name.
All these requests need the same permissions.
The owner of the token must be an administrator of the principal.
Give the token the following permissions, depending on the scope (`-s`) of the runners.
Nothing else is needed.

| Scope        | Classic token               | Fine-grained token                                              |
|--------------|-----------------------------|-----------------------------------------------------------------|
| `repo`       | `repo`                      | Repository permissions: *Administration*, read and write        |
| `org`        | `admin:org`                 | Organization permissions: *Self-hosted runners*, read and write |
| `enterprise` | `manage_runners:enterprise` | Not supported, use a classic token                              |

With a fine-grained token, choose the organisation or the owner of the repository as the *resource owner*.
Restrict access to the repository with the `repo` scope.
The organisation might have to approve fine-grained tokens before they work.
*Metadata* read access is always included.

Jobs have password-less `sudo`, so they can read whatever reaches their microVM.
This includes the `.env` file or the options of the [entrypoint], the JIT configuration,
and the secret of the termination files.
The JIT configuration registers no other runner.
The secret only lets a job stop its own runner loop, or end its runner early.

`RUNNER_EPHEMERAL` selects how runners are registered.
It has no option: set it in the environment or in a [configuration file][config-files].

- `jit`, the default, registers the runners from the host, as above.
- `1` (or `true`) runs ephemeral runners that register themselves, as in earlier versions.
  The PAT then reaches the microVMs.
  They use it to request a [registration token][register] at start, and a [remove token][remove] when they stop.
  Use this when the JIT API is not available, e.g. on an old GitHub Enterprise Server.
- `0` (or `false`) runs persistent runners, which register themselves as with `1`.

[runner]: ../runner.sh
[pat]: https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens
[jit]: https://docs.github.com/en/rest/actions/self-hosted-runners#create-configuration-for-a-just-in-time-runner-for-a-repository
[entrypoint]: ../docker/runner/entrypoint.sh
[config-files]: CONFIG.md#configuration-files
[register]: https://docs.github.com/en/rest/actions/self-hosted-runners#create-a-registration-token-for-a-repository
[remove]: https://docs.github.com/en/rest/actions/self-hosted-runners#create-a-remove-token-for-a-repository
