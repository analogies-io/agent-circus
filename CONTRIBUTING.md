# Contributing

Issues and pull requests are welcome; there is no promise of a reply or a merge.

## Git hooks

Activate the secret-scanning hooks once per clone (needs `gitleaks` on `PATH`,
see the README):

    git config core.hooksPath .githooks

## Tests

Plain bash and Python, no framework to install; the ai-sandbox suite needs
`ast-grep` on `PATH` and fails without it:

    bash tests/ai-sandbox/run-tests.sh              # every ai-sandbox suite
    bash tests/ai-sandbox/test-<name>.sh            # one suite
    bash tests/git-hooks/test-hooks.sh              # needs gitleaks
    bash tests/ai-sync/test-sync.sh
    python3 -m unittest tools.context_statusline.test_statusline

Run suites one at a time. The ai-sandbox suites use stubs for Docker, so they need
no running containers. Python is formatted with the `ruff` pinned in
`requirements-dev.txt`.
