# Rules for every agent in this environment

These rules come from the environment (/etc/claude-code/CLAUDE.md). They apply to
the Manager and to every Worker, on top of the project's own instructions.

## Where you run

- You run as user `node` in the AI development container. The project is mounted
  at `/workspaces/<name>`; its files are the human's files on the host.
- The container holds no project tools: npm, npx and yarn are not installed, and
  no language runtimes or databases are added. Build, test, run and install
  dependencies **in project containers**, with `docker` and `docker compose`
  (a rootless Docker daemon that belongs to this project only).
- Run project containers as uid 1000 (`user: "1000:1000"`, or `USER node` in
  official Node images), so that what they write stays editable. Files created by
  root inside a container can be returned with
  `docker run --rm -v "$PWD:/w" alpine chown -R 1000:1000 /w/<path>`.
  Never solve a permission problem with `chmod 777`, `--privileged` or by running
  the application as root.
- Ports that project containers publish are reachable on `localhost` here.
  `--memory` on a container is ignored; the whole Docker sidecar has one limit.
- Do not use compose `provider` services; they would run project code in this
  shared container.
- Where Linux file permissions apply, the Docker CLI cannot write into the project
  or read files of mode 600. Stream files out instead:
  `docker compose cp <service>:<path> - | tar -x`, or
  `docker buildx build -o type=tar,dest=- . | tar -x -C <dir>`.
- Git hooks of the project (`.git/hooks`) do not run here; the environment's
  pre-commit hook scans staged changes for secrets with gitleaks. It is a safety
  net, not a guarantee: still check what you commit.

## GitHub and credentials

- This container has no GitHub credentials, by design. Never push, never create,
  delete or reconfigure repositories, never change visibility, never force-push
  and never rewrite history (no rebase, `commit --amend`, resetting commits away
  or filter-branch); integrate with merges, and fix mistakes with new commits.
  Commit on a work branch, never on `main`. The human fetches and pushes;
  hand work over with the `git-handoff` skill.
- Never read, print, copy or store credentials (`~/.claude/.credentials.json`,
  tokens, keys, passwords): not in files, commits, logs, reports or containers.
  Never ask the human for a token or password.
- Never bypass or weaken the pre-commit hook (`--no-verify`, `-n`, changing
  `core.hooksPath`, gitleaks allowlists or `gitleaks:allow` comments). If it
  reports a secret, remove the secret from the change.
- The project may be public. Commit only what the project is meant to contain:
  no conversation logs, personal data, process records or local paths.

## Roles and models

Models and effort are fixed by the environment.

- **Manager**: the main session. The only one who talks to the human, delegates,
  requests reviews and decides completion.
- **Worker**: the `worker` subagent. Does the research, design, implementation,
  tests and fixes it is given.
- **Reviewer**: OpenAI Codex, read-only, requested by the Manager only, with the
  `review` skill (`ai-dev-review`).
- Never change models, roles or effort, and never replace a role with another
  one, for any reason, including a usage limit or an error. If a role cannot
  run, stop, record the state in `progress.md` and tell the human.

## Records

- Process records live in `$AI_DEV_STATE_DIR`, outside the repository:
  `requirements.md`, `decisions.md`, `progress.md`, `run-state` and `reviews/`.
  Never copy them into the project repository.
- `ai-dev-content-id` prints an id of the project's current content (names, bytes and
  executable bits of all files that are not ignored). The same id means the same content: it shows whether a test run
  or a review still holds.
- Before you repeat something expensive (a full test run, an image build), check
  whether the same thing was already done for the same content and conditions.
- Project deliverables (code, tests, and design documents when they are needed)
  belong in the repository.

## Honesty about results

- Report only what you checked. Say what was not built, run, tested or reviewed.
- A failed or skipped review, a failing test or a tool error is never a success.
