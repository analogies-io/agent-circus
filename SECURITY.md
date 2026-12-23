# Security policy

This is a personal project in daily use by its author; security hardening is in
progress. Only the current `main` is supported.

## Reporting a vulnerability

Report privately through GitHub's private vulnerability reporting: the
"Report a vulnerability" button under the repository's Security tab. Please do
not open a public issue for a vulnerability. There is no promised response time.

## In scope

- Anything that lets a process inside a sandbox reach what the sandbox is meant
  to keep out: git credentials, the host's logins (unless `--host-logins` was
  chosen), another project's state, or files outside its project directory and
  its own state. The one git credential a sandbox may hold, if you set it up, is
  a one-hour GitHub App token for the issues of its listed repositories, which
  also reads their pull requests and contents and writes no branch or tag.
  Reaching the app's private key, a token for a repository not listed for that
  sandbox, or one that can do more than that is in scope.
- Anything that lets a sandbox change what the host runs (the installed
  revision under `~/.ai-sandbox`) or the shared rules every sandbox reads.
- Secrets reaching the repository despite the git hooks.

## Out of scope

- Options documented as weakening isolation (`--with-docker`, `--audio`,
  `--display=host`, `--host-logins`).
- Behaviour of the agents themselves (Claude Code, Codex, agy) and their logins.
- Other hosts than the tested ones, and the utilities listed as "Other utilities"
  in the README.
