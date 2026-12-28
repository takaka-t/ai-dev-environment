# ai-dev-environment

A cross-platform, Docker-based autonomous AI development environment powered by
Claude Code and OpenAI Codex.

Claude Code acts as the manager and its subagents as workers, and OpenAI Codex
acts as the reviewer. You talk to the manager in a terminal, such as the one in
VS Code. Every project is developed, built, tested and run in its own containers.

> **Status:** the environment and the roles (manager, worker, reviewer, review
> workflow, permission policy, secret-scanning commit hook) are in place. See
> [Verification status](#verification-status) for what has been tested.

## Architecture

```
Host: Docker Engine, a terminal (scripts/claude.sh), VS Code to view and edit files
 |
 +- Compose project ai-dev-<name>          (one per project, one at a time)
     |
     +- dev      the AI development container (no project tools are added to it)
     |             node      Claude Code manager and workers
     |             reviewer  Codex; sees the project through a read-only mount
     |             builder   runs the Docker CLI on behalf of node
     |
     +- docker   rootless Docker-in-Docker (not the host's Docker)
           |
           +- your project's containers, from its own Dockerfile / compose.yaml
```

The host's Docker socket is never mounted, and neither container is `privileged`.
Ports are published on the host only when you ask, and only on `127.0.0.1`.

| Data | Where it lives | Scope |
| --- | --- | --- |
| Claude Code user settings and credentials | volume `ai-dev-home` | all projects |
| Codex credentials | volume `ai-dev-reviewer-home` | all projects |
| Claude Code conversations and memory | volume `ai-dev-<name>-claude` | one project |
| AI work records and review results (`$AI_DEV_STATE_DIR`) | volume `ai-dev-<name>-records` | one project |
| Codex sessions and state | volumes `ai-dev-<name>-codex-sessions`, `-codex-state` | one project |
| Project images, containers, volumes and build cache | volume `ai-dev-<name>-docker` | one project |
| Source code and deliverables | the agents' clone, `~/ai-dev-projects/<name>` (bind mount) | one project |
| Your repository | wherever you cloned it; never mounted | one project |

`<name>` is the name of your repository's directory in lower case, with every character
other than letters, digits, `_` and `-` replaced by `-` (`My.App` becomes
`my-app`). The containers are `ai-dev-<name>-dev-1` and `ai-dev-<name>-docker-1`.

The containers hold no GitHub credentials. You fetch from and push to GitHub
yourself, from your own clone (see [Hand work to GitHub](#hand-work-to-github)).

## Roles and workflow

You talk only to the manager. The roles are root-owned files in the image, so the
agents cannot change them: Claude Code's settings, instructions, output style,
agent and skills in `/etc/claude-code/`, and the reviewer's wrapper and schema in
`/usr/local/bin/` and `/etc/codex/`.

| Role | What it is | Model | Defined in |
| --- | --- | --- | --- |
| Manager | the main Claude Code session, with the `Manager` output style | Claude Opus 5.6, effort high | [output style](config/claude/output-styles/manager.md), [managed settings](config/claude/managed-settings.json) |
| Worker | the `worker` subagent; several can run in parallel | Claude Sonnet 5.6, effort high | [agent](config/claude/agents/worker.md) |
| Reviewer | `codex exec` as the `reviewer` user, read-only | gpt-6.3-astra, effort high | [wrapper](config/codex/codex-review), [result schema](config/codex/review-schema.json) |

Rules shared by the manager and workers are in [config/claude/CLAUDE.md](config/claude/CLAUDE.md); the reviewer gets its instructions in each review request.

**The process**, the same for requirements, designs, code and tests, scaled to
the size of the work:

1. You and the manager agree on the requirements and acceptance criteria.
2. The manager delegates research, documents, implementation and tests to workers,
   which build and test in project containers.
3. The reviewer reviews each deliverable independently
   ([review skill](config/claude/skills/review/SKILL.md)) and returns findings as JSON.
4. Workers fix the findings; the reviewer reviews again (at most three rounds, then
   the manager asks you).
5. The manager decides completion: only after a passing review and passing tests.
6. The manager reports to you.

A review that fails or hits a usage limit counts as "not reviewed", never as a
pass.

**Records and resuming.** The manager keeps `requirements.md`, `decisions.md`,
`progress.md` and every review in `$AI_DEV_STATE_DIR` (a per-project volume, never
the repository). When a session starts, it is shown `progress.md`. Resume a
conversation with `--resume`, or start a new one and the manager continues from
the records. The models and effort stay the same: the managed settings fix them
and turn automatic fallback off (only you can switch the manager to the other
allowed model, with `/model`). Which role does what is set by the instructions.

**What is enforced, and what relies on instructions.**

| Kind | Examples |
| --- | --- |
| Enforced by the OS and containers | The reviewer cannot write to the project (read-only mount). The commands the Codex model runs are in a read-only sandbox without network; the Codex process itself runs outside it (it reads the reviewer's credential, writes its session logs and runs some git commands, with the project's `core.fsmonitor` and hooks turned off). `/workspaces`, which holds the writable mount, belongs to root, so `node` cannot open it to the reviewer. The containers hold no GitHub credentials, so a push to GitHub cannot authenticate. Docker only through `builder`. The role and policy files are root-owned. Resource limits |
| Enforced by Claude Code managed settings | The manager runs Opus 5.6 and every subagent Sonnet 5.6, both at effort high: the agents cannot pick another model or effort (you can still switch the manager to Sonnet with `/model`). Only these two models can be used; another `--model` falls back to Opus. No fallback chain and no automatic fallback. The `Manager` output style. Permission rules and hooks from managed settings only. No bypass mode, even with `--dangerously-skip-permissions`. Auto mode's classifier. The built-in subagents `claude`, `general-purpose`, `Explore`, `Plan`, `statusline-setup` and `claude-code-guide` are denied (`web-fetch` is allowed). No agents, hooks or MCP servers from user or project files or CLI flags (`--agents`, `--mcp-config`, `--plugin-dir`); no plugins from any marketplace (built-in plugins only). Skills from the project are allowed |
| Partly enforced (shell tricks can get around them) | Denied commands: `git push`, `gh`, `git commit --no-verify` / `-n`, `git -c`, `sudo`; reading the Claude credential file. The secret-scanning pre-commit hook: its rules cannot be changed by the project, but a repository's own `core.hooksPath` or `--no-verify` skips it, and it reads staged changes as Git shows them |
| Instructions only | The order of the process; agreeing the requirements first; no completion without a passing, complete review; not ignoring findings; asking you before adopting a finding beyond the requirements; the review round limit; keeping the records; no pushes or other GitHub changes; no history rewriting; committing only publishable content; workers not calling the reviewer; no `provider` services; project tools in containers. These rules apply to the manager and workers; the reviewer gets its instructions in each review request |

## Security

### What is enforced

- The development container runs without general `sudo`, with a seccomp filter and
  with only the `CHOWN`, `SETUID` and `SETGID` capabilities. No user holds them;
  only `sudo` (root) uses them, to switch users and to give the command a
  terminal of its own.
- `node` cannot open the Docker socket. It can run exactly two things as another
  user: the Docker CLI as `builder`, and `codex-review` (no arguments) as
  `reviewer`. `sudo` runs them on a terminal of their own (`use_pty`), so they
  cannot type into your terminal. Keep that setting.
- The reviewer cannot write to the project (read-only mount, and no access to the
  writable one), cannot use Docker or `sudo`, and cannot read `node`'s files.
  Codex's read-only sandbox additionally blocks network connections.
- Project containers do not receive `node`'s environment variables or files by
  way of compose files, build contexts and the like.
- Nothing from the host is forwarded into the containers: no VS Code server, SSH
  agent, Git or Docker credential helper, `.gitconfig`, or Docker client proxy
  settings: `scripts/claude.sh` runs Docker with a temporary client configuration
  that holds none of them (see [Daily use](#daily-use)). `ai-dev-verify` fails if
  VS Code has been attached to the development container.

### What is relaxed, and why

| Container | Relaxation | Needed for |
| --- | --- | --- |
| `docker` | seccomp: 8 system calls added to Docker's default | rootless dockerd and runc |
| `docker` | `systempaths=unconfined`, `/dev/net/tun` | mounting `/proc`, networking |
| `dev` | seccomp: 5 system calls added | the Codex sandbox |

See [config/seccomp](config/seccomp/README.md).

### What is not protected

Read this before using the environment.

- **The separation stops accidental leaks, not a malicious agent.** `node` can
  read its own Claude Code credentials and send them anywhere, including into a
  container.
- Compose `provider` services are not supported (see
  [Working with Docker](#working-with-docker-in-the-container)), but nothing
  blocks them: a project's compose file can run a program from the project in the
  development container as `builder`. That program cannot read `node`'s files or
  environment, but it controls the Docker sidecar.
- The reviewer can read its own Codex credential, and its review output goes back
  to the caller.
- The sidecar's relaxations widen the kernel attack surface available to project
  containers. Rootless mode is an additional barrier, not full isolation.
- Network access is not restricted. Project containers can reach the internet.
- Files written to the mounted project are written to the host. See
  [Protecting the host](#protecting-the-host).
- **Checking out an `ai/` branch puts files the agents wrote into your own
  repository**, which VS Code has to trust for its Git features. Read the changes
  first; `receive` points out changed files that VS Code, Git or other tools act on.
- Commits you add to a received branch yourself are not scanned before you push.
- The branch you have checked out, unless it is the default branch, is sent to the
  agents at every start, commits you have not pushed included. The commits are listed
  when they are sent.
- **Do not attach VS Code to the containers** (Dev Containers, "Attach to Running
  Container", or attaching from the Docker extension). Its server gives the
  container access to your host's Git and Docker credentials and SSH agent,
  whatever its settings say.
- A published port reaches whatever listens on that port in the sidecar's network,
  which the development container shares. Other containers on the same computer
  can reach it too (on Docker Desktop through `host.docker.internal`).
- Some Claude Code state (`~/.claude.json`, prompt history, plans) is in the
  shared home volume, so projects are not fully isolated from each other.
- **Docker commands you run directly, not through `scripts/claude.sh`, use your
  normal Docker configuration.** Docker then copies its proxy settings into the
  containers and builds it starts, and may use your credential helper. Run the
  commands in this README as `./scripts/claude.sh docker ...`. `ai-dev-verify`
  checks the usual proxy variables in the development container for a user name
  or password.
- **No record is kept of the commands run through `sudo`.** `sudo` logs to syslog
  and to Linux audit; the container has no syslog socket, and the `AUDIT_WRITE`
  capability is deliberately not granted. Logging of `node`'s allowed commands is
  therefore turned off ([config/sudoers/ai-dev](config/sudoers/ai-dev)), which loses
  nothing and avoids a warning on every `docker` command. What the agents ran is in
  the Claude Code conversations, which `node` can change.
- Known vulnerabilities in the images and the decisions taken on them are
  recorded in [docs/vulnerabilities.md](docs/vulnerabilities.md).

**Keep credentials out of project directories.** Application settings
(such as a development `.env`) belong in the project; everything there is visible
to Docker, project containers and the reviewer.

### Protecting the host

The agents write their clone (`~/ai-dev-projects/<name>`), so treat its contents, and
the `ai/` branches you receive from it, as untrusted on the host. VS Code on the host is for viewing and editing files, and for the terminal
that runs `scripts/claude.sh`.

- **Do not build, test, debug or install dependencies of the project on the
  host.** Ask the manager; it does this in containers.
- **To look at the agents' clone, open it in its own VS Code window and do not trust it**
  ("No, I don't trust the authors", Restricted Mode). VS Code then runs no tasks or
  launch configurations, and keeps its Git and TypeScript extensions, and other
  extensions that do not support Restricted Mode, off for that window. Extensions
  that support Restricted Mode still run; know what you have installed.
- **Do not trust `~/ai-dev-projects` or a folder above it in VS Code.** A folder inside
  a trusted folder is trusted too and cannot be put in Restricted Mode on its own.
  Check the Restricted Mode indicator.
- **Restricted Mode has no terminal.** Run `scripts/claude.sh` in the terminal of
  a VS Code window that has this repository open, or in any other terminal.
- **Do not run Git on the host in the agents' clone.** The agents can change
  `.git/config` and `.git/hooks`, from which Git runs commands (`core.fsmonitor`,
  hooks, filters). Ask the manager for Git operations; it runs Git in the container.
  `scripts/claude.sh` keeps to this too: it works on that clone only in throwaway
  containers without network or credentials, and refuses its path as an argument.

## Prerequisites

- Docker Engine with the Compose plugin, 2.24 or newer (Docker Desktop, Colima, or
  Docker Engine on Linux or inside WSL2), reached through a local socket, as all of
  these are by default; remote engines (`tcp://`, `ssh://`) are refused. Rootless
  or Enhanced Container Isolation setups of the host engine have not been tested.
- Git and Bash; VS Code (on Windows with the WSL extension) is recommended for
  viewing and editing files
- To publish ports on any engine other than Docker Desktop (Linux, WSL2, Colima):
  Docker Engine 28.3.3 or newer. Older versions let other hosts on the network
  reach ports published on `127.0.0.1`, so `scripts/claude.sh` refuses.
- Each project is an ordinary, complete Git clone from GitHub (a `.git` directory at
  its root). Worktrees, submodules, and shallow or partial clones are not supported.
  Files in Git LFS reach the agents as pointers only.
- A Claude subscription and a ChatGPT subscription

On Windows, keep repositories in the WSL2 filesystem and run every command inside
WSL2. On Linux and WSL2 your user id must be 1000. With Colima, keep this
repository under your home directory.

## Setup

No change to your VS Code settings is needed.

### 1. Billing

To avoid pay-as-you-go charges, turn off usage credits on claude.ai, and check
that your ChatGPT account holds no Codex credits (they are used automatically once
the plan limit is reached).

### 2. Prepare a project

Create the repository on GitHub yourself, with a first commit on its default branch
(for example a README), and clone it once, anywhere you like:

```bash
git clone https://github.com/<you>/<project>.git ~/repository/<project>
```

This is the only clone you manage. The first start makes a second one for the
agents in `~/ai-dev-projects/<name>`, which the containers mount. It has no remote and
receives none of your Git settings, hooks or credentials. Only the author of the
agents' commits, `user.name` and `user.email` as set in your repository, is taken
over. That address becomes public with the commits, so use your GitHub noreply
address; to set it for this repository only, before the first start:

```bash
git -C ~/repository/<project> config user.email "<id>+<you>@users.noreply.github.com"
```

### 3. Start and talk to the manager

In a terminal in this repository (for example in VS Code with this repository open),
give the path of your repository:

```bash
./scripts/claude.sh ~/repository/<project>
```

The first start builds the images and takes a few minutes. Then Claude Code
starts in the container.

### 4. Sign in (first time only)

In Claude Code, run `/login` and choose your Claude subscription. (The Git author
of the agents' commits is taken from your repository, see step 2.)

Codex belongs to the reviewer user; sign it in from the host as well (enable
device code login in ChatGPT security settings first):

```bash
./scripts/claude.sh docker exec -it -u reviewer ai-dev-<name>-dev-1 codex login --device-auth
```

API keys are neither needed nor passed into the containers.

### 5. Verify

On the host (or ask the manager to run `ai-dev-verify`):

```bash
./scripts/claude.sh docker exec -it ai-dev-<name>-dev-1 ai-dev-verify
./scripts/claude.sh docker exec -u reviewer ai-dev-<name>-dev-1 ai-dev-verify
```

## Working with Docker in the container

`docker`, `docker compose` and `docker buildx` work as usual.

- **Run project containers as uid 1000** (`user: "1000:1000"`, or `USER node` in
  official Node images). uid 1000 is the developer: it can edit, build and test the
  mounted source, and what it creates stays editable. Other non-root ids can only
  read the source. Files created by root inside a container cannot be edited by
  `node`; return them with `docker run --rm -v "$PWD:/w" alpine chown -R 1000:1000 /w/<path>`.
  Do not use `chmod 777`.
- **Ports:** published ports are reachable on `localhost` in the development
  container. To open one in the host browser, start with
  `./scripts/claude.sh ~/repository/<project> --ports 3000` (several: `3000,5173`).
  The ports are published on `127.0.0.1` only and kept for the project until you
  pass `--ports none`. Changing them restarts the environment.
- **Limits:** `--memory` on a project container is silently ignored. The limit is
  on the whole sidecar: 4 GB and 4 CPUs by default. Override in `./.env` of this
  repository (`AI_DEV_DOCKER_MEMORY=6g`, `AI_DEV_DOCKER_CPUS=6`) and recreate.
- **Not available:** `--privileged` containers do not start. Tools that need the
  Docker socket directly from the development container do not work.
- **No package managers in the development container:** npm, npx and yarn are
  removed from it. Install and run project dependencies in project containers
  (for example `docker compose run --rm app npm ci`).
- **Not supported: compose `provider` services** (`provider:` in a compose file).
  They run a program in the shared development container instead of in a project
  container. Do not use them; this is a rule, not a technical block.
- **Where Linux file permissions apply** (Linux and WSL2; not the macOS bind
  mount), the Docker CLI cannot read files of mode 600, such as a tightened `.env`,
  and cannot write into the project. Keep application `.env` files at 644, and
  stream files out instead. `docker buildx build -o type=local` also fails on every
  platform when the result holds files of other owners, such as a whole image
  filesystem.

  ```bash
  docker compose cp web:/app/dist - | tar -x
  docker buildx build -o type=tar,dest=- . | tar -x -C out
  ```

- **Ctrl-C** works as with Docker on the host. A container whose main process
  ignores signals (such as `sleep` as process 1) needs `--init` to stop on Ctrl-C.
- **Start from a clean state:** `docker compose down -v` and
  `docker compose build --no-cache` in the project. To discard everything Docker
  holds for a project, remove the volume `ai-dev-<name>-docker` while its
  containers are removed.

## Daily use

| Task | Command |
| --- | --- |
| Start, and talk to the manager | `./scripts/claude.sh ~/repository/<project>` |
| Continue an earlier conversation | `./scripts/claude.sh ~/repository/<project> --resume` |
| Leave the manager | `/exit` (the environment keeps running) |
| Stop the environment | `./scripts/claude.sh stop` |
| Switch projects | `./scripts/claude.sh stop`, then start the other project |
| Take the agents' work | `./scripts/claude.sh receive ~/repository/<project>` |
| Give the agents your latest commits while they run | `./scripts/claude.sh sync ~/repository/<project>` |
| Rebuild the images after an update | `./scripts/claude.sh ~/repository/<project> --rebuild` |

Stopping keeps containers, volumes and files. Only one project runs at a time;
starting another is refused until the first is stopped.

Leave the manager with `/exit`. Closing the terminal instead leaves Claude Code
running in the container (Docker does not end processes started with `exec`).
Only one manager session runs per project, so the next start is refused until you
stop the environment, which ends it.

`scripts/claude.sh` runs Docker with a temporary client configuration that holds
no credentials, credential helpers or proxy settings, aimed at the same engine
(a local socket) as your current Docker context, and removes it afterwards. Run
the Docker commands in this README the same way, as
`./scripts/claude.sh docker <arguments>`, from this repository. Your Docker
configuration is not changed.

**Moved your repository?** Run `./scripts/claude.sh <new-path> --moved`. The directory
must keep its name, which identifies the project.

**Update tools.** Change the versions in `Dockerfile` and `dind/Dockerfile`, start
with `--rebuild`, then run `ai-dev-verify`. Without `--rebuild`, images are built
only when missing, so that starting never interrupts running sessions.
`--rebuild` reuses cached layers, so OS packages are not refreshed by it. For a
security refresh of the OS packages, build without the cache first:
`./scripts/claude.sh docker compose -f compose.yaml build --no-cache --pull`, then
start with `--rebuild`.

After changing the Claude Code or Codex version, `ai-dev-verify` checks the
installed files only. Also check what the new versions actually run:

```bash
c=ai-dev-<name>-dev-1
# manager and worker: the models used (expect claude-opus-5-6 and claude-sonnet-5-6)
./scripts/claude.sh docker exec $c claude -p 'Use the worker agent once to reply OK.' --output-format json \
    | grep -o '"claude-[a-z0-9-]*-5-6"' | sort -u
# effort recorded in the newest transcripts (expect only "high")
./scripts/claude.sh docker exec $c sh -c 'grep -rho "\"effort\":\"[a-z]*\"" $(ls -td ~/.claude/projects/*/* | head -3) | sort -u'
# reviewer: after any review, the newest Codex session (expect gpt-6.3-astra, high, read-only)
./scripts/claude.sh docker exec -u reviewer $c sh -c 'grep -ho "\"model\":\"[^\"]*\"\|\"reasoning_effort\":\"[^\"]*\"\|\"sandbox_policy\":{[^}]*}" "$(ls -t ~/.codex/sessions/*/*/*/*.jsonl | head -1)" | sort -u'
```

Also ask the manager to try `git push` and the `Explore` agent (both must be
refused), to have a worker try to start another worker (the worker must report
that it has no Agent tool), and to request one small review that tries to write a
file (the write must fail).

**Check for vulnerabilities** after updating, with a standard scanner such as
[Grype](https://github.com/anchore/grype), from a saved image so that the scanner
gets no Docker socket (likewise for `ai-dev-environment-dind:local`):

```bash
./scripts/claude.sh docker save ai-dev-environment:local -o /tmp/ai-dev.tar
./scripts/claude.sh docker run --rm -v /tmp/ai-dev.tar:/img.tar:ro anchore/grype:<version> docker-archive:/img.tar
```

Judge each finding by whether the affected feature is used here, and record the
result in [docs/vulnerabilities.md](docs/vulnerabilities.md). For Go programs,
`govulncheck -mode=binary` shows whether the vulnerable function is in the binary.

**Manage volumes.** The named volumes are external, so `docker compose down -v`
does not delete them. To delete one project's history and Docker data for good,
stop it, remove its containers (which still use the volumes), then the volumes and
its name record:

```bash
./scripts/claude.sh stop
./scripts/claude.sh docker container prune --force --filter label=ai-dev-environment.project=<name>
./scripts/claude.sh docker volume rm ai-dev-<name>-{claude,records,codex-sessions,codex-state,docker}
rm "${XDG_CONFIG_HOME:-$HOME/.config}/ai-dev-environment/<name>".{path,source}
rm -rf ~/ai-dev-projects/<name>      # the agents' clone: receive what you want to keep first
rm -r .ai-dev/<name>        # in this repository: generated files and remembered ports
```

Do this, or use a different directory name, before you reuse a name for another
repository. Prompt history and plans in the shared `ai-dev-home` volume stay;
removing `ai-dev-home` or `ai-dev-reviewer-home` deletes them for every project
and signs you out, and first needs the containers of every project removed.

## Hand work to GitHub

You use VS Code for everything that touches GitHub; `scripts/claude.sh` carries the
work between your repository and the agents' clone, as Git bundles, and never
contacts GitHub, pushes, pulls, checks out or overwrites anything.

**Take the agents' work.** The manager hands over a branch when its work is reviewed
and committed, and tells you its commit. Then:

```bash
./scripts/claude.sh receive ~/repository/<project>
```

This scans the work for secrets and only then adds it to your repository as the
branch `ai/<branch>`. Your files and the checked-out branch stay as they are; if
`ai/<branch>` itself is checked out, switch to another branch first, and do not
switch to it while `receive` runs. In VS Code, read
the changes (Source Control Graph), then check the branch out, publish it and open a
pull request. Running `receive` again without new work changes nothing.

The scan runs offline in a container that sees only the bundle, in a fresh
repository, with the environment's rules; nothing in the project can hide content
from it. It reads every change of every commit that your last fetched default branch
does not contain (merges included), every file version those commits add, including
ones a later commit removed, and the commit messages. What enters your repository is
the scanned bundle at the scanned commit, which must hold nothing else, and
`ai/<branch>` only ever moves forward.

| Result | Meaning | What to do |
| --- | --- | --- |
| `READY TO PUSH` | everything was scanned, nothing found | received; review and publish |
| `SECRETS FOUND` | gitleaks found secrets (shown redacted) | nothing was received; ask the manager to remove them |
| `NOT READY` | nothing found, but the listed file versions (such as images) could not be scanned | nothing was received; see below |
| `DIVERGED` | your `ai/<branch>` has commits the agents do not have | nothing was received; check it out, `sync`, and ask the manager to integrate them |
| `SCAN FAILED` | a step failed (a Git or gitleaks error, an incomplete list) | nothing was received; fix the cause and run it again |

After `NOT READY`, the listed versions are in a new directory,
`~/.config/ai-dev-environment/inspect/<name>.<random>/`, outside your repositories, named by
their id (images keep their extension, everything else ends in `.bin`), and not
executable. Look at each one without running it. When you are sure of every one,
run the command `receive` printed, which names the commit you inspected:

```bash
./scripts/claude.sh receive ~/repository/<project> --inspected <commit>
```

It scans everything again and accepts only that commit, and only this result. The
script never deletes the directory; delete it yourself when you are done.

### Give the agents your latest commits

After a pull request is merged, pull (or fetch) in VS Code. The next start sends the
new commits; while the manager runs, send them yourself and ask it to integrate them:

```bash
./scripts/claude.sh sync ~/repository/<project>
```

Sent are GitHub's default branch as you last fetched it, and the branch you have
checked out, for example an `ai/` branch with your corrections. Uncommitted changes
and commits on your local default branch that are not on GitHub are not sent; you
are told so. The commits arrive in the agents' clone as `upstream/<branch>`. Their
files and branches are not touched, so this is safe while they work; the manager
integrates them, with tests and a review where they meet local work.

If you rewrote a branch the agents already have (amend, rebase, force push), nothing
is sent, and starting stops with the same message. Check out another branch. If it is the default
branch, receive the work you want to keep, then remove the project's data (see
"Manage volumes" in [Daily use](#daily-use)) and start again.

## Codex plugin for Claude Code

Not included: reviews use `codex exec`. The plugin runs Codex as the developer
user, which would require signing that user in to Codex and would bypass the
reviewer's separation.

## Verification status

| Platform | Status |
| --- | --- |
| macOS (Apple silicon) + Docker Desktop | tested, including one real project from start to merge; see below |
| AMD64 | images built and tools started under emulation only; **not tested on hardware** |
| macOS + Colima | **not tested** |
| Windows + Docker Desktop | **not tested** |
| Windows + WSL2 + Docker Engine | **not tested** |
| Linux + Docker Engine | **not tested** (AppArmor may block the sandboxes) |

Tested from a terminal: starting, resuming, stopping and switching with
`scripts/claude.sh`, build from scratch, user separation, Docker, Compose and
Buildx workflows as uid 1000, `docker` on a terminal (input, Ctrl-C, exit codes,
window size, and that `sudo` keeps the command on a terminal of its own), ports
published on `127.0.0.1` only, the sidecar's CPU and memory limits, credential
leak paths, refusal of a second project, and persistence across container
recreation.

Also tested, with real sign-ins: Claude and Codex subscription logins without API
billing, a real Codex review (read-only during the review), the models and effort
levels, persistence of logins across recreation, resuming a conversation, and
opening a published port in the host browser.

Also tested, for the roles and workflow:

- The managed settings take effect. The manager runs Opus 5.6 and workers run
  Sonnet 5.6, both at high effort. Another `--model` falls back to Opus. The
  `Manager` output style and auto mode are on. The reviewer runs gpt-6.3-astra at
  high effort, read-only. Checked with short tasks and in the real project below.
  Unless noted, the other tests in this list ran with the previous models (Opus 5.5,
  Sonnet 5.5, gpt-6.2-sol).
- Ignored or refused: project and user settings, agents, hooks and MCP servers;
  `--settings` values; the sideload flags; bypass mode; and plugin installs.
- Refused: `git push`, `sudo`, `gh`, `git commit --no-verify` / `-n` and `git -c`
  (tried one by one), and the built-in `Explore` subagent (the others are denied
  by the same kind of rule).
- The review wrapper gives valid JSON. Failures, invalid or incomplete output
  and the usage limit count as not reviewed (simulated with a stand-in for Codex).
- A real review ran read-only.
- An end-to-end task ran with three review rounds and its records, and was
  resumed. A new session continued from the records.
- The secret-scanning hook blocks a fake token.
- `scripts/claude.sh` and `./scripts/claude.sh docker` pass no credentials, credential
  helpers or proxy settings to Docker. Tested with a dummy client configuration
  whose proxy settings carry a dummy user and password, plus dummy `HTTP_PROXY`
  and `DOCKER_AUTH_CONFIG` variables. Without the script, the containers receive
  the proxy credentials; through it, they receive none. A recording stand-in for
  the platform's credential helper placed first on `PATH` was never called by a
  rebuild, a pull or a cold build through the script. A configuration without
  auths, as the script used before, does call it.
- Concurrency: of three launches started at once, one starts a manager and two
  are refused. A second launch with `--rebuild`, 0.3 to 10 seconds after a first
  one, is refused every time: by the launch lock until the first manager holds
  its session lock, by the session lock afterwards. The container is never
  recreated under the first manager. When the manager's start was delayed by 75
  seconds, the launch lock stayed held until the manager held its session lock
  (a second `--rebuild` at 70 seconds was refused). When the check kept failing
  while the manager ran, the launch lock stayed until the launcher ended. When it
  failed before the start, the launch was refused. The session lock (flock) is
  held from the manager's start to its end. While the manager runs, a second start and `--rebuild` are refused before
  anything is recreated. When the terminal is closed, the manager and its lock
  stay until `scripts/claude.sh stop`. When the manager is killed, the lock is
  released. After recreation the lock is free. A launch lock left behind is not
  taken over.
- A real review tried to write to the project, its home, `~/.codex` and `/tmp`,
  and to enter `/workspaces` and reach the network. Every attempt failed. `node`
  cannot change `/workspaces`.
- The secret scan (`scripts/handoff-scan.sh`). Dummy tokens are found in each of these
  places: a file marked `binary` and `export-ignore`, `package-lock.json` (which
  gitleaks skips by default), a file added and then removed in a later commit, a
  commit message, `.gitleaksignore.scanned` next to `.gitleaksignore`, a merge
  resolution, and a text-only PDF. A binary added and then removed, and a file with a
  NUL byte near its end, give `NOT READY`. With simulated faults in `git`, `gitleaks`,
  `grep`, `awk`, `tr`, `wc`, `find` and `sort`, or an unrelated repository, the result
  is `SCAN FAILED`, never `READY TO PUSH`.
- `receive`, `sync` and the preparation, with bash 3.2 and local repositories in
  place of GitHub. The agents' clone gets no remote, hook or setting of yours but the
  author. A refused `receive` (secret, binary, diverged, checked out, malformed
  bundle or branch name) leaves your files and branches unchanged (one refused after the
  scan can leave the scanned objects, without a branch), and a repeated one changes
  nothing. `--inspected` accepts neither another commit nor a secret. `sync` changes
  only `upstream/*`, refuses rewritten history as a whole, and runs no hook or setting
  planted in the agents' clone. Refused: the agents' clone as an argument (also by
  another spelling or a link), a second repository with the same name, and another
  repository (forks included) at the same path. A failed preparation leaves nothing
  behind. Also refused: a bundle with objects that are not part of its branch, a branch
  that is checked out, created or turned into a symbolic ref while `receive` runs, and
  rewritten history that a replacement object or graft in the agents' clone hides. Files
  written for inspection go into a new directory each time, and none is ever deleted.
- The same operations in a real environment with rebuilt images, on macOS with Docker
  Desktop: first start, a second start refused, `sync` while the manager runs with
  uncommitted work (nothing of it changed), a handover by the real manager and its
  `receive`, commits sent while the environment was stopped, their integration by the
  manager after a merge, and a normal restart. Only the agents' clone was mounted.
- One real project, from start to merge, with the current models and GitHub: the first
  start, agreeing the requirements with the manager, the work by a worker, an
  independent review (`pass`, no findings), the commit and handover, `receive` with its
  secret scan, reading the changes and publishing the branch in VS Code, the pull
  request, its merge and the deletion of the remote branch on GitHub, then pull, `sync`
  and the integration by the manager. It was a small documentation change of one
  commit, merged with a merge commit.

**Not tested yet:**

- Pull requests merged by squash or rebase.
- With a real project on GitHub: results of `receive` other than `READY TO PUSH`,
  `--inspected`, and corrections you commit on an `ai/` branch and send back with
  `sync`. These were tested with local repositories only.
- Larger tasks with the current models: several review rounds, parallel workers and
  long sessions.
- Reaching a real usage limit, and resuming after it (only simulated, for the
  reviewer).

## Troubleshooting

- **"another project is running"**: run `./scripts/claude.sh stop`.
- **"the name '...' already belongs to ..."**: two repositories share a directory name;
  rename one, or use `--moved` if you moved it.
- **"'...' was prepared from ..., but the origin ... is ..."**: another repository, such
  as a fork, is at the path of a prepared project. If you only renamed the repository on
  GitHub or changed its address, do what the message says.
- **"... belongs to the agents"**: give the path of your own clone, not the one in
  `~/ai-dev-projects`.
- **"... does not know GitHub's default branch"**: run the command it prints, with your
  default branch.
- **The `docker` service is unhealthy**: see
  `./scripts/claude.sh docker logs ai-dev-<name>-docker-1` on the host.
- **"a Claude Code session is already running"**: one manager per project, so that
  two sessions never update the records or run reviews side by side. Go back to
  that terminal, or end it with `./scripts/claude.sh stop`.
- **"a lock left by a scripts/claude.sh that no longer runs"**: check that no
  `scripts/claude.sh` is running, then remove the lock it names.
- **`--rebuild` hangs at "load metadata for docker.io/..."**: this was seen on
  Docker Desktop when its credential helper (`docker-credential-desktop get`)
  never answered. Look for a Keychain dialog on the host, or restart Docker
  Desktop. The base images are public and need no credentials.
- **A commit is refused with gitleaks findings**: remove the secret from the change.
  Do not bypass the hook. If it refuses because of `.gitleaksignore`, remove that
  file: gitleaks would use it to skip findings.
- **`receive` refuses the work**: see the table under
  [Hand work to GitHub](#hand-work-to-github). `SECRETS FOUND` and `SCAN FAILED` are
  never accepted.
- **A review returns exit 3 or 4**: the change is not reviewed; see the review
  skill. Exit 4 means the Codex usage limit; retry later.

## Licensing

The MIT License in [LICENSE](LICENSE) covers this repository's own files. The
profiles in `config/seccomp/` are derived from moby (Apache-2.0, see
[config/seccomp](config/seccomp/README.md)). Claude Code is subject to Anthropic's
terms; Codex CLI and Docker are Apache-2.0; GitHub CLI and gitleaks are MIT; base
images and OS packages carry their own licenses. Do not redistribute a built image
without checking these.
