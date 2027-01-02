# Docker CLI, Compose and Buildx from the official image (no daemon here).
FROM docker:29.10.2-cli@sha256:cc8dfc3346c62e18fef4a763004e6a4a09edbe23c2796b5a531bc416fea27439 AS docker-cli

FROM node:24-trixie-slim@sha256:fc3d17e5f2086c620cceb5410af6a7b1e44e6e3079865fbd991101784c896fe6

# The AI CLIs, gitleaks and the base images are pinned. OS packages and gh follow
# their repositories so that a rebuild picks up security fixes.
ARG CLAUDE_CODE_VERSION=2.1.353
ARG CODEX_VERSION=0.179.0
ARG GITLEAKS_VERSION=8.30.1
ARG GITLEAKS_SHA256_AMD64=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
ARG GITLEAKS_SHA256_ARM64=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080
ARG TARGETARCH

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bubblewrap ca-certificates curl git jq less procps ripgrep sudo \
    && install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "$arch" in \
        amd64) asset=x64; sum="$GITLEAKS_SHA256_AMD64" ;; \
        arm64) asset=arm64; sum="$GITLEAKS_SHA256_ARM64" ;; \
        *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/gitleaks.tar.gz \
        "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_${asset}.tar.gz"; \
    echo "${sum}  /tmp/gitleaks.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/gitleaks.tar.gz -C /usr/local/bin gitleaks; \
    rm /tmp/gitleaks.tar.gz

# Claude Code's postinstall step places its native binary; npm runs install
# scripts only for packages listed here. Then the package managers are removed:
# neither CLI needs them at run time, and projects use their own in their own
# containers.
RUN npm install -g --allow-scripts=@anthropic-ai/claude-code \
        "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
        "@openai/codex@${CODEX_VERSION}" \
    && npm cache clean --force \
    && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
        /opt/yarn-v* /root/.npm \
    && rm -f /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack \
        /usr/local/bin/yarn /usr/local/bin/yarnpkg

COPY --from=docker-cli /usr/local/bin/docker /usr/local/libexec/ai-dev/docker
COPY --from=docker-cli /usr/local/libexec/docker/cli-plugins /usr/local/libexec/docker/cli-plugins

# Three users, no general sudo:
#   node      developer (Claude Code manager and workers)
#   builder   runs the Docker CLI; the only member of the Docker socket's group
#   reviewer  runs Codex; sees the project through a read-only mount only
RUN groupadd --gid 2000 dockerd \
    && groupadd --gid 2001 workspaces \
    && usermod --append --groups workspaces node \
    && useradd --create-home --uid 1001 --shell /bin/bash reviewer \
    && useradd --create-home --uid 1002 --shell /bin/bash --groups dockerd,workspaces builder \
    && chmod 0750 /home/node /home/reviewer /home/builder

# Mount points must exist with the right owner, so that new volumes inherit it.
# Only node and the builder can enter /workspaces (group workspaces). It belongs to
# root, so neither can open it to the reviewer.
RUN install -d -o node -g node \
        /home/node/.claude /home/node/.claude/projects /home/node/.ai-dev-state \
    && install -d -o reviewer -g reviewer -m 0700 \
        /home/reviewer/.codex /home/reviewer/.codex/sessions /home/reviewer/.codex-state \
    && install -d -o root -g workspaces -m 0750 /workspaces \
    && ln -s /run/user/2000/docker.sock /var/run/docker.sock

# System-level configuration lives outside the home directories, so volumes cannot
# hide it and a rebuild applies changes to existing environments.
# The roles (Manager output style, worker subagent, skills, shared rules) are
# managed files too, so the agents cannot change them.
COPY config/claude/managed-settings.json /etc/claude-code/managed-settings.json
COPY config/claude/CLAUDE.md /etc/claude-code/CLAUDE.md
COPY config/claude/output-styles/ /etc/claude-code/.claude/output-styles/
COPY config/claude/agents/ /etc/claude-code/.claude/agents/
COPY config/claude/skills/ /etc/claude-code/.claude/skills/
COPY --chmod=0755 config/claude/session-start config/claude/activity config/claude/statusline \
    config/claude/printable /usr/local/libexec/ai-dev/
COPY config/codex/config.toml /etc/codex/config.toml
COPY config/codex/review-schema.json config/codex/review.jq /etc/codex/
COPY config/git/gitconfig /etc/gitconfig
COPY --chmod=0755 config/git/hooks/pre-commit /usr/local/share/ai-dev/git-hooks/pre-commit
COPY config/gitleaks/gitleaks.toml /etc/gitleaks/gitleaks.toml
COPY --chmod=0440 config/sudoers/ai-dev /etc/sudoers.d/ai-dev
COPY --chmod=0755 config/docker/docker /usr/local/bin/docker
COPY --chmod=0755 config/codex/codex-review /usr/local/bin/codex-review
COPY --chmod=0755 config/codex/ai-dev-review /usr/local/bin/ai-dev-review
COPY --chmod=0755 config/git/ai-dev-content-id /usr/local/bin/ai-dev-content-id
COPY --chmod=0755 scripts/status.sh /usr/local/bin/ai-dev-status
COPY --chmod=0755 scripts/verify.sh /usr/local/bin/ai-dev-verify
RUN visudo -c -q

ENV AI_DEV_CLAUDE_CODE_VERSION="${CLAUDE_CODE_VERSION}" \
    AI_DEV_CODEX_VERSION="${CODEX_VERSION}" \
    AI_DEV_STATE_DIR=/home/node/.ai-dev-state

USER node
WORKDIR /workspaces
CMD ["sleep", "infinity"]
