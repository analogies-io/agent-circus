<p align="center"><img src="docs/assets/logo.svg" alt="agent-circus logo" width="160"></p>

# agent-circus

*A circus for your AI agents, with a very patient ringmaster.*

**Status:** a personal project in daily use by its author. Security hardening is
in progress: treat it as useful, not as audited.

## What it is

You let AI agents write code. Bold of you. **ai-sandbox**, the main
tool here, gives each project its own Docker sandbox for them (Claude Code,
Codex, Gemini CLI / agy), so the monkeys get a cage, not your whole machine.
The sandbox holds no git credentials of yours, so every fetch and push happens on
the host, by you. If you set it up, it may hold a one-hour GitHub App token for the issues of the
repositories you list, which also reads their pull requests and contents and writes no branch or tag
([below](#github-issues-from-a-sandbox)). Around it:

- delegation of small tasks from the main agent to a second model (`ai-delegate`,
  inside the sandbox image; it takes its roles from the knowledge repository below);
- an optional private "shared knowledge" git repository of rules and roles that
  every sandbox reads read-only, changed only by proposals you approve
  ([docs/shared-knowledge.md](docs/shared-knowledge.md));
- a status line for Claude Code showing context use (`tools/context_statusline`);
- secret-scanning git hooks ([below](#git-hooks)).

```mermaid
flowchart LR
  subgraph host[Host - you, git credentials, ~/.ai-sandbox]
    cli[ai-sandbox-* commands]
    kr[(Optional knowledge repository)]
  end
  subgraph sb[Sandbox container - one per project]
    agents[Claude Code / Codex / agy]
    proj[Project directory]
  end
  cli -->|create, enter, stop| sb
  kr -->|rendered, read-only| agents
  agents -->|proposals, approved on host| kr
  agents --- proj
```

## Supported host

The circus has two tested venues.

Ubuntu 22.04 and 24.04 on x86_64 are the tested ones (both used daily by the author). You need Docker Engine with the
`compose` and `buildx` plugins, `git`, `rsync` and `python3`.

## Quick start

The slow part is Docker building the image, not you.

```sh
git clone https://github.com/analogies-io/agent-circus.git
cd agent-circus
bin/ai/ai-sandbox-install
```

The install reads the clone's `origin`, shows it with the revision it would install, and asks once
(it takes only an https URL without a user part, or an ssh URL; the answer `y` also stores it as the hosting remote):

```text
Hosting remote:      https://github.com/analogies-io/agent-circus.git
                     (the origin of the clone /home/you/agent-circus; stored after your yes)
Revision to install: main (from the hosting remote origin)
                     <short id> <date> <subject of the newest commit>
Installed now:       nothing
Files:               <count>
Install it? [y/N]
```

`ai-sandbox-install` adds a block to your `~/.bashrc` that puts `~/.ai-sandbox/bin`
on `PATH`, puts the Claude Code status line and hook into `~/.claude/settings.json`
and, at a terminal, asks how much RAM all running sandboxes together may use
(`Memory budget in GB [15]:`, half of this host's RAM is suggested, Enter takes it; nothing
starts until it is set). The answer goes to `~/.ai-sandbox/config` as
`AI_SANDBOX_MEMORY_BUDGET_GB`. It then runs the first five checks of
`ai-sandbox-doctor` (below). Open a new shell, then create and enter a sandbox from your
project directory:

```sh
cd ~/my-project
create-ai-sandbox.sh      # generates the configuration, builds the image, starts the sandbox
ai-sandbox                # enter it; with arguments, runs a command inside
```

Log in to your agents inside the sandbox; each project keeps its own logins
(`--host-logins` copies yours instead, see `create-ai-sandbox.sh --help`). The
other commands are `ai-sandbox-stop`, `ai-sandbox-restart`, `ai-sandbox-rm`,
`ai-sandbox-account`, `ai-sandbox-gc` and `ai-sandbox-attach`; `create-ai-sandbox.sh --help`
documents all of them and every option (`--display`, `--memory`, `--language`, `--with-docker`, ...).
Update later with `ai-sandbox-install` (default revision: `main`, which may be older than what you run: read the confirmation, which shows the revision and warns when it is older than, not based on, or cannot be compared with the installed one).
After an update the install lists the stopped sandboxes that are stale or outdated and offers
`create-ai-sandbox.sh --outdated` on one yes at a terminal; re-creating replaces each container, so files kept
only inside a container are lost.
A host that installed a revision from before this finish existed has an installer that knows no finish: its update
switches the revision and exits 0 without the checks, the memory question or the re-creation offer. Run
`ai-sandbox-install` once more; the second run says the revision is already installed and then finishes.

## GitHub issues from a sandbox

Optional. Without it a sandbox has no access to GitHub beyond a `gh` login you make inside it, which
a re-creation loses. With it, `gh` inside a sandbox works on the issues of the repositories you list
for that sandbox, as a GitHub App of your own, with nothing to log in to:

- it lists, reads, creates, edits and comments issues, and lists, reads and diffs pull requests; what
  it writes appears under the app's name, not yours. The token can also comment on commits and read
  files, commits, branches, tags, releases, check results and commit statuses;
- it opens no pull request, `gh pr comment` is refused, and it pushes nothing: those still need your
  own login, and `git` itself is not given the token. A `gh` login made by hand inside takes
  precedence over the app;
- the token lives one hour and is renewed while an `ai-sandbox` entry to the sandbox is open. After the
  last entry closes, access ends within the hour and returns with the next one.

The host needs `secret-tool` (Ubuntu: `libsecret-tools`), `openssl`, `curl` and an unlocked session keyring.

Everyone who uses this registers an app of their own. Never install an app someone else registered, the
author's of this harness included: whoever holds an app's private key can issue tokens for every repository
it is installed on.

**Create the app, once, on your own account** (Settings, Developer settings, GitHub Apps, New GitHub App):

- Give it any name and homepage URL.
- Leave the user authorization (OAuth) fields as they are: no callback or redirect URL, device flow off.
- Untick the webhook's "Active".
- Repository permissions, these six and no others: **Issues: Read and write**; **Pull requests**,
  **Contents**, **Checks**, **Commit statuses** and **Metadata: Read-only**.
- "Where can this GitHub App be installed?": **Any account** if any of your repositories belongs to
  another account.

Note the app's **Client ID** and the last part of its public address, `https://github.com/apps/<slug>`.

**Store its key on each host that runs sandboxes.** On the app's page generate a private key (one per
host; keys are not copied between hosts), then:

```sh
secret-tool store --label='ai-sandbox GitHub App key' service ai-sandbox kind github-app-key app <client id> < <downloaded>.private-key.pem
rm <downloaded>.private-key.pem
```

and name the app in `~/.ai-sandbox/git-hosting` (two lines, no quotes, no secret):

```text
GITHUB_APP_CLIENT_ID=<client id>
GITHUB_APP_SLUG=<slug>
```

**Install the app on each account that owns a repository.** Signed in to GitHub as that account (for an
organization, as an owner of it), open `https://github.com/apps/<slug>`, install it and choose
"Only select repositories".

**List a sandbox's repositories**, on the host, in the project directory:

```sh
ai-sandbox-repos add github:<owner>/<repo>               # the project's repository
ai-sandbox-repos add github:<owner>/<repo> --as <dir>    # a further one
ai-sandbox-repos list
ai-sandbox-repos remove <dir>                            # '.' for the project's
```

`add` asks you to confirm that no workflow of the repository acts on the text of an issue or a comment,
or publishes a secret where the token reads; it writes nothing unless you confirm. A running sandbox gets
the token at once; one created by an older revision must be re-created first.

If `gh` inside has no access, `sandbox-doctor` there shows what the host last reported (the `credentials`
line), and `ai-sandbox-repos refresh` on the host asks again. A start of a sandbox that needs a token is
refused while the keyring is locked. Removing a listed repository from the app's installation stops new
tokens for every listed repository of that owner until you also `remove` it.

## Check and repair

`ai-sandbox-doctor` checks the host: 1 the install and your `~/.bashrc` block, 2 the prerequisites (`git`,
`rsync`, `python3`, Docker with `compose` and `buildx`; `secret-tool`, `openssl` and `curl` where git hosting is
used), 3 the memory budget, 4 the Claude Code settings entries, 5 the shared knowledge, 6 your sandboxes, one line
each: running or stopped, configuration (current, outdated, stale, orphaned, ...), image, memory, what is switched
on, container size, last start. Each finding names the command that fixes it; most are `ai-sandbox-install`, which
writes the missing entries again and asks for a missing budget. `ai-sandbox-install` ends with checks 1 to 5 and
exits 4 when it could not repair one. An outdated sandbox (made by another revision's create than the installed
one) is no finding: it starts and works.

With no terminal and no `--yes` the doctor only reports. Otherwise it then asks, one sandbox at a time and
before changing any, whether to update each stopped one that is stale, outdated or on an older image (`--yes`
answers yes). An update needs the network: it may build an image, and with a shared knowledge repository it
syncs, which can ask for your ssh passphrase and, for the integrator's sandbox, whether to push; `--yes` does not
answer those. It **removes the container: packages and files saved only in it are lost**; the next `ai-sandbox`
creates the new one. Last, unused untagged `ai-sandbox` images are removed without a question.
The exit status is 1 when something is still to fix, an update failed or one was refused.
`create-ai-sandbox.sh --outdated` still re-creates all stopped stale or outdated sandboxes at once; it does
not take one whose image alone is older.

Running sandboxes are only named. `ai-sandbox-doctor --force` (`-f`) updates them too:

- it **interrupts the agents working in them**, and a sandbox is down for its whole update, an image build
  included; then it is started again, and you open your sessions again;
- what can be told beforehand to refuse the update or the start is checked before the stop. After a failure it
  cannot foresee, such as a failed image build, it starts the old container again where it can, or says how;
- Ctrl-C ends the run and lists what it stopped and did not start, with the command for each (during a stop it
  first waits up to 20 s);
- a closed terminal or a lost ssh connection says nothing and leaves that sandbox stopped, and no later run
  starts it: run it where the terminal survives (`tmux`, `screen`), or run `ai-sandbox` in the project.

## Reclaiming space

`ai-sandbox-gc` lists old duplicates, stores, revisions and images of the old naming scheme and removes them on
one yes (`--yes` answers it). Then, at a terminal, for each stopped sandbox whose project directory is gone
(deleted or moved), it asks: keep it, remove the container, or remove the container and the data. Removing the data deletes its logins,
conversations, gcloud credentials and caches for good; a non-empty knowledge clone is moved to
`~/.ai-sandbox/orphaned-knowledge/` instead (do not run git in it on the host). A project whose parent
directory is missing or empty (a disk not mounted) is only listed, and so is a running sandbox. A project
directory that itself disappears when its drive is unplugged can look deleted.

`--container-only` or `--container-and-data` answer for every such sandbox and ask nothing; the first list is
then removed only with `--yes`, which by itself never answers for a sandbox. Unused untagged `ai-sandbox`
images go last, without a question, at a terminal, with `--yes` or with one of those two parameters.

Both commands take `--dry-run`: it shows what the same command would do, asks nothing and changes nothing.

## Delegation to agy and codex

Inside a sandbox, Claude Code may call `agy` without asking, directly or through
`ai-delegate`; `codex` is installed as well. Both work only if you log in to them
inside that sandbox, so not logging in is how you keep a project's content away
from them. A sandbox exists so an agent can work
without needless limits; its boundary is the container, not a prompt for every
command. Even a circus needs a fence, not a chaperone for every juggler.

`ai-delegate <scout|writer|second-reviewer> <task-file>` is how the main agent
hands one small task to a second model. It runs in a git repository, prints the
answer on stdout and gives up after 9 minutes. `--runtime` picks the model:

| `--runtime` | Runs | Needs |
|---|---|---|
| `agy` (default) | Gemini, through a headless `agy` | agy signed in (`agy models` answers), the role in `~/.gemini/agents/<role>.md` |
| `codex` | `codex exec` in the repository's top directory | codex signed in (`codex login status`), the role in `~/.codex/agents/<role>.toml` |

- **Roles** come from the shared knowledge repository (see above). Without one
  there are no roles and `ai-delegate` has nothing to hand over.
- **Codex judges itself, but only the big asks.** It runs under its own
  automatic approval ("approve for me"), which `ai-delegate` sets with
  `approval_policy=on-request`, `approvals_reviewer=auto_review` and
  `sandbox_mode=workspace-write`, the same settings a new sandbox's Codex
  starts with. Codex's reviewer judges each request to go beyond codex's own
  sandbox, not every call: a command that sandbox allows, such as a write
  inside the repository, runs without a review. In the sandbox this was tested
  in, codex's own inner sandbox could not start (`bwrap` could not create a
  namespace), so codex retried each failed command without it, and those
  retries are the requests its reviewer is meant to judge (none was refused in
  the runs made). The container is still the fence.
- **Round 2.** A run prints `ai-delegate: conversation_id=<id>` on stderr when the runtime reports an id;
  `--conversation <id>` continues that conversation, with either runtime.
- **Who picks.** The main agent, per task. Nothing falls back by itself: a
  failed run of one runtime never starts the other. Exit 3 means the runtime
  is missing or not signed in (for agy also: it failed or did not answer the
  30-second preflight), and then the agent uses a Claude subagent
  instead, or, for a second review, asks you to sign in.

`ai-delegate --help` has the details.

## Licence

Apache-2.0, see [LICENSE](LICENSE) and [NOTICE](NOTICE). Contributions:
[CONTRIBUTING.md](CONTRIBUTING.md). Vulnerabilities: [SECURITY.md](SECURITY.md).

## Other utilities

Not part of ai-sandbox; they wandered in and nobody has shown them out yet: `bin/cassandra`, `bin/video`,
`bin/collect-sha.sh`, `bin/remove-empty-dirs`, `tools/semantic_docs`,
`bin/ai/ai-sync`, `bin/ai/update-antigravity-ide.sh`.

## Git hooks

`.githooks/` refuses a commit or push that adds a password, API key or token,
using [gitleaks](https://github.com/gitleaks/gitleaks) v8.30.1. Activate it once
per clone (the host and the ai-sandbox share the same `.git`, so one activation
covers both):

    git config core.hooksPath .githooks

- `pre-commit` scans the staged changes; `pre-push` scans every commit being
  pushed, including the whole history of a new branch. Findings name the file
  and line with the secret redacted.
- Fail closed: without `gitleaks` on `PATH` the hooks refuse. On the host,
  install the v8.30.1 release binary from
  <https://github.com/gitleaks/gitleaks/releases/tag/v8.30.1>; the sandbox
  image has it after `create-ai-sandbox.sh` is re-run.
- A known fake is suppressed with a `gitleaks:allow` comment on its line.
- Tests: `bash tests/git-hooks/test-hooks.sh` (needs `gitleaks` on `PATH`).
