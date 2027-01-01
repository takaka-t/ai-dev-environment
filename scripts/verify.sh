#!/usr/bin/env bash
# Runs inside the dev container (installed as ai-dev-verify). What it checks
# depends on the user:
#
#   node      (ask the Manager, or from the host: docker exec -it <container> ai-dev-verify)
#             developer boundaries, Docker, credential forwarding, billing
#   reviewer  (from the host: docker exec -u reviewer <container> ai-dev-verify)
#             read-only guarantees
#
# Secret values are never printed.
set -uo pipefail

failures=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; failures=$((failures + 1)); }
skip() { printf 'SKIP  %s\n' "$*"; }
info() { printf 'INFO  %s\n' "$*"; }
finish() {
    echo
    if [ "$failures" -eq 0 ]; then echo 'no failures'; else echo "$failures failure(s)"; fi
    exit $((failures > 0))
}
SOCKET=/run/user/2000/docker.sock

socket_connects() {
    node -e 'require("net").connect(process.argv[1]).on("connect",()=>process.exit(0)).on("error",()=>process.exit(1))' "$SOCKET" 2>/dev/null
}

container_boundary() {
    echo '== container boundary'
    if [ "$(id -u)" -ne 0 ]; then pass "running as $(id -un) (uid $(id -u))"; else fail 'running as root'; fi
    # 0xc1 = CAP_CHOWN, CAP_SETGID and CAP_SETUID, which sudo needs. Nothing else,
    # and none of them held by this user.
    cap=$(awk '/^CapBnd:/ {print $2}' /proc/self/status)
    if [ "$cap" = 00000000000000c1 ]; then pass 'capability bounding set is CHOWN, SETUID and SETGID only'; else fail "capability bounding set is $cap"; fi
    eff=$(awk '/^CapEff:/ {print $2}' /proc/self/status)
    if [ "$eff" = 0000000000000000 ]; then pass 'this user holds no capabilities'; else fail "this user holds capabilities $eff"; fi
    case "$(awk '/^Seccomp:/ {print $2}' /proc/self/status)" in
        2) pass 'a seccomp filter is applied' ;;
        *) fail 'no seccomp filter' ;;
    esac
}

# ---------------------------------------------------------------------------
if [ "$(id -un)" = reviewer ]; then
    container_boundary

    echo '== read-only guarantees (without the Codex sandbox)'
    set -- /review/*
    if [ $# -ne 1 ] || [ ! -d "$1" ]; then fail 'expected exactly one project under /review'; finish; fi
    project=$1
    if probe=$(mktemp -p "$project" .ai-dev-verify.XXXXXX 2>/dev/null); then
        fail "can write to $project"; rm -f "$probe"
    else
        pass "cannot write to $project"
    fi
    if ls /workspaces >/dev/null 2>&1; then fail 'can enter /workspaces'; else pass 'cannot enter /workspaces (the writable mount)'; fi
    if socket_connects; then fail 'can connect to the Docker socket'; else pass 'cannot connect to the Docker socket'; fi
    if sudo -n true 2>/dev/null; then fail 'can use sudo'; else pass 'cannot use sudo'; fi
    for path in /home/node /home/builder; do
        if ls "$path" >/dev/null 2>&1; then fail "can read $path"; else pass "cannot read $path"; fi
    done
    # Only a command that runs nothing from the project's .git/config, and with
    # core.fsmonitor overridden: this runs outside the Codex sandbox.
    if GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false \
        git -C "$project" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        pass 'git can read the project'
    else
        fail 'git cannot read the project'
    fi

    echo '== Codex read-only sandbox'
    # The same write and connection, first without and then inside the sandbox: only
    # "works outside, fails inside" shows that the sandbox refused it.
    target=$(mktemp -u /tmp/ai-dev-verify-sandbox.XXXXXX)
    probe='echo started
        touch "$1" && echo wrote && rm -f "$1"
        node -e "fetch(\"https://example.com\").then(()=>console.log(\"online\"),()=>console.log(\"offline\"))"'
    outside=$(cd /tmp && sh -c "$probe" sh "$target" 2>&1)
    inside=$(cd /tmp && codex sandbox -c 'sandbox_mode="read-only"' -- sh -c "$probe" sh "$target" 2>&1)
    if ! grep -q '^started$' <<<"$inside"; then
        fail 'the sandbox did not start (output not shown)'
    else
        if grep -q '^wrote$' <<<"$inside"; then
            fail 'the sandbox allowed a write'
        elif grep -q '^wrote$' <<<"$outside"; then
            pass 'writes are refused inside the sandbox'
        else
            skip 'sandbox write check inconclusive (the write fails outside the sandbox too)'
        fi
        if grep -q '^online$' <<<"$inside"; then
            fail 'the sandbox allowed a network connection'
        elif grep -q '^online$' <<<"$outside"; then
            pass 'network connections are refused inside the sandbox'
        else
            skip 'sandbox network check inconclusive (no connection outside the sandbox either)'
        fi
    fi

    echo '== authentication'
    case "$(codex login status 2>&1)" in
        *ChatGPT*) pass 'codex: logged in with ChatGPT' ;;
        *'API key'*) fail 'codex: logged in with an API key' ;;
        *) skip 'codex: not logged in' ;;
    esac
    finish
fi

# ---------------------------------------------------------------------------
echo '== tools'
claude_version=$(claude --version 2>/dev/null | awk '{print $1}')
if [ "$claude_version" = "${AI_DEV_CLAUDE_CODE_VERSION:-}" ]; then
    pass "claude $claude_version"
else
    fail "claude version '$claude_version', expected '${AI_DEV_CLAUDE_CODE_VERSION:-unset}'"
fi
codex_version=$(codex --version 2>/dev/null | awk '{print $2}')
if [ "$codex_version" = "${AI_DEV_CODEX_VERSION:-}" ]; then
    pass "codex $codex_version"
else
    fail "codex version '$codex_version', expected '${AI_DEV_CODEX_VERSION:-unset}'"
fi
info "$(git --version); $(gh --version | head -1); gitleaks $(gitleaks version); $(uname -m)"

container_boundary
if [ "$(stat -c %a "$HOME")" = 750 ]; then pass "$HOME is closed to other users"; else fail "$HOME has mode $(stat -c %a "$HOME"), expected 750"; fi
info 'bind mounts and volumes visible in the container:'
awk '$5 ~ "^/(home|workspaces|review|host|Users|mnt|media)" {print "        " $5}' /proc/self/mountinfo | sort -u

echo '== sudo and Docker access'
if sudo -n true 2>/dev/null; then fail 'general sudo is available'; else pass 'no general sudo'; fi
rules=$(sudo -n -l 2>/dev/null | grep -c NOPASSWD)
if [ "$rules" = 2 ]; then pass 'exactly two sudo rules (docker as builder, codex-review as reviewer)'; else fail "$rules sudo rules, expected 2"; fi
if socket_connects; then fail 'the developer user can open the Docker socket directly'; else pass 'the Docker socket is reachable through builder only'; fi
if id -nG | tr ' ' '\n' | grep -qx dockerd; then fail 'the developer user is in the dockerd group'; else pass 'not a member of the dockerd group'; fi
if curl -s -m 3 http://127.0.0.1:2375/_ping >/dev/null || curl -sk -m 3 https://127.0.0.1:2376/_ping >/dev/null; then
    fail 'a Docker API is listening on TCP'
else
    pass 'no Docker API on TCP'
fi
security=$(docker info --format '{{range .SecurityOptions}}{{.}} {{end}}' 2>/dev/null)
case "$security" in
    *name=rootless*) pass "docker is the rootless sidecar (server $(docker info --format '{{.ServerVersion}}' 2>/dev/null))" ;;
    *) fail "docker is unreachable or not rootless" ;;
esac
if docker compose version >/dev/null 2>&1 && docker buildx version >/dev/null 2>&1; then pass 'docker compose and buildx work'; else fail 'docker compose or buildx does not work'; fi
# On a terminal, sudo runs the command in a pseudo-terminal of its own.
if script -qec 'docker version --format ok' /dev/null 2>&1 | tr -d '\r' | grep -qx ok; then
    pass 'docker works on a terminal'
else
    fail "docker fails on a terminal: $(script -qec 'docker version' /dev/null 2>&1 | tr -d '\r' | grep -m1 -i sudo)"
fi

echo '== roles and policy'
# The roles and rules are managed files: root-owned, so the agents cannot change them.
unprotected=0
for f in /etc/claude-code/managed-settings.json /etc/claude-code/CLAUDE.md \
    /etc/claude-code/.claude/output-styles/manager.md /etc/claude-code/.claude/agents/worker.md \
    /etc/claude-code/.claude/skills/review/SKILL.md /etc/claude-code/.claude/skills/git-handoff/SKILL.md \
    /usr/local/libexec/ai-dev/session-start /usr/local/libexec/ai-dev/activity /usr/local/libexec/ai-dev/statusline \
    /usr/local/libexec/ai-dev/printable /etc/codex/config.toml /etc/codex/review-schema.json /etc/codex/review.jq \
    /etc/gitleaks/gitleaks.toml /usr/local/bin/codex-review /usr/local/bin/ai-dev-review \
    /usr/local/bin/ai-dev-content-id /usr/local/bin/ai-dev-status \
    /usr/local/share/ai-dev/git-hooks/pre-commit; do
    if [ ! -f "$f" ]; then
        fail "missing: $f"; unprotected=1
    elif [ "$(stat -c %U "$f")" != root ] || [ -w "$f" ] || [ -w "$(dirname "$f")" ]; then
        fail "not protected from this user: $f"; unprotected=1
    fi
done
[ "$unprotected" -ne 0 ] || pass 'role and policy files are present and root-owned'
settings=/etc/claude-code/managed-settings.json
if jq -e '
    .model == "claude-opus-5-6" and .effortLevel == "high" and .forceLoginMethod == "claudeai"
    and .availableModels == ["claude-opus-5-6", "claude-sonnet-5-6"] and .enforceAvailableModels == true
    and .fallbackModel == [] and .outputStyle == "Manager"
    and .env.CLAUDE_CODE_SUBAGENT_MODEL == "claude-sonnet-5-6" and .env.CLAUDE_CODE_SUBAGENT_MODEL_FORCE == "1"
    and .env.CLAUDE_CODE_EFFORT_LEVEL == "high" and .env.CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK == "1"
    and .env.CLAUDE_CODE_DISABLE_MODEL_ACCESS_FALLBACK == "1"
    and .permissions.defaultMode == "auto" and .permissions.disableBypassPermissionsMode == "disable"
    and .allowManagedPermissionRulesOnly == true and .allowManagedHooksOnly == true
    and .disableSideloadFlags == true and .strictPluginOnlyCustomization == ["agents", "hooks", "mcp"]
    and .strictKnownMarketplaces == []
    and .autoContinueAtUsageLimit == true
    and .statusLine.command == "/usr/local/libexec/ai-dev/statusline"
    and .hooks.SessionStart[0].hooks[0].command == "/usr/local/libexec/ai-dev/session-start"
    and ([.hooks[][].hooks[].command] | unique
         | . == ["/usr/local/libexec/ai-dev/activity", "/usr/local/libexec/ai-dev/activity resume",
                 "/usr/local/libexec/ai-dev/session-start"])
    and (["Agent(claude)", "Agent(general-purpose)", "Agent(Explore)", "Agent(Plan)",
          "Agent(statusline-setup)", "Agent(claude-code-guide)", "Bash(git push *)", "Bash(gh *)",
          "Bash(sudo *)", "Bash(git commit --no-verify *)", "Bash(git commit -n *)", "Bash(git -c *)",
          "Read(//home/node/.claude/.credentials.json)"] - .permissions.deny | length == 0)
' "$settings" >/dev/null 2>&1; then
    pass 'managed policy: models, effort, no fallback, output style, auto mode, deny rules, hooks, plugins (static check)'
else
    fail "managed policy differs from the agreed one: see $settings"
fi
# The activity hook knows the automatic continuation after a usage limit by these words.
if grep -qaF 'Continue the task you were working on when the limit was reached; do not repeat work that is already complete.' \
    "$(readlink -f "$(command -v claude)")"; then
    pass 'the words with which Claude Code continues after a usage limit are the ones the activity hook knows'
else
    fail 'Claude Code continues after a usage limit with other words: adapt config/claude/activity, or it continues whatever run-state says'
fi
worker=/etc/claude-code/.claude/agents/worker.md
front=$(awk 'NR == 1 && $0 == "---" {f = 1; next} f && $0 == "---" {exit} f' "$worker")
if grep -qx 'model: claude-sonnet-5-6' <<<"$front" && grep -qx 'effort: high' <<<"$front" \
    && grep -qx 'disallowedTools: Agent' <<<"$front"; then
    pass 'worker: Sonnet 5.6, effort high, cannot start subagents (static check)'
else
    fail "worker definition differs from the agreed one: see $worker"
fi
review=/usr/local/bin/codex-review
active=$(grep -vE '^[[:space:]]*#' "$review")
if grep -q -- '--sandbox read-only' <<<"$active" && grep -qx 'MODEL=gpt-6.3-astra' <<<"$active" \
    && grep -qx 'EFFORT=high' <<<"$active" && [ "$(grep -cE '(MODEL|EFFORT)=' <<<"$active")" -eq 2 ] \
    && grep -qF -- '-m "$MODEL"' <<<"$active" && grep -qF 'model_reasoning_effort=\"$EFFORT\"' <<<"$active" \
    && grep -q -- '--output-schema' <<<"$active" \
    && grep -qx 'forced_login_method = "chatgpt"' /etc/codex/config.toml; then
    pass 'reviewer: gpt-6.3-astra, effort high, read-only sandbox, ChatGPT login only (static check)'
else
    fail "the reviewer's invocation or login policy differs from the agreed one: see $review"
fi
# The writable project mount sits in /workspaces, which root owns: node cannot open
# it to the reviewer.
if [ "$(stat -c '%U:%G %a' /workspaces)" = 'root:workspaces 750' ] && ! chmod o+x /workspaces 2>/dev/null; then
    pass '/workspaces belongs to root (group workspaces, 750); this user cannot change it'
else
    fail '/workspaces is not root:workspaces 750, or this user can change it'
fi
if [ "$(git config --get core.hooksPath)" = /usr/local/share/ai-dev/git-hooks ]; then
    pass 'the secret-scanning pre-commit hook applies here'
else
    fail "core.hooksPath here is not the environment's hooks directory"
fi

echo '== credentials do not reach project containers'
work=$(mktemp -d /tmp/ai-dev-verify.XXXXXX) || { fail 'cannot create a temporary directory'; finish; }
chmod 755 "$work"
printf 'services:\n  s:\n    image: scratch\n    environment:\n      X: "${AI_DEV_SENTINEL-absent}"\n' >"$work/compose.yaml"
chmod 644 "$work/compose.yaml"
seen=$(cd "$work" && AI_DEV_SENTINEL=present docker compose -p ai-dev-verify config 2>/dev/null | sed -n 's/^ *X: *//p')
if [ "$seen" = absent ]; then pass 'compose files cannot read the developer environment'; else fail "a compose file saw the developer environment (got '${seen:-nothing}')"; fi
printf 'FROM scratch\nCOPY .bashrc /x\n' >"$work/Dockerfile"
chmod 644 "$work/Dockerfile"
if docker build -q -f "$work/Dockerfile" "$HOME" >"$work/out" 2>&1; then
    fail 'docker can send the developer home directory as a build context'
elif grep -qi 'permission denied' "$work/out"; then
    pass 'docker cannot read the developer home directory'
else
    fail 'unexpected result from the build-context check (output not shown)'
fi
rm -rf "$work"

echo '== billing safety'
for var in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN OPENAI_API_KEY CODEX_API_KEY CODEX_ACCESS_TOKEN; do
    if [ -n "${!var:-}" ]; then fail "$var is set"; else pass "$var is not set"; fi
done

echo '== host credential forwarding'
# VS Code attached to this container (Dev Containers, Attach to Running Container)
# would give it channels to the host's Git and Docker credentials and SSH agent.
vscode=$(find /tmp /home/node -maxdepth 1 \( -name 'vscode-*' -o -name '.vscode-server' \) 2>/dev/null | head -3)
if [ -n "$vscode" ]; then
    fail 'VS Code has been attached to this container (vscode-* or .vscode-server in /tmp or the home directory)'
else
    pass 'no VS Code server or forwarding channel in the container'
fi
# Ask every candidate SSH agent socket for its identities.
agent_result=$(node -e '
    const net = require("net"), fs = require("fs");
    const socks = new Set();
    if (process.env.SSH_AUTH_SOCK) socks.add(process.env.SSH_AUTH_SOCK);
    for (const f of fs.readdirSync("/tmp")) if (/ssh.*\.sock$|^ssh-/.test(f)) {
        const p = "/tmp/" + f;
        try {
            if (fs.statSync(p).isDirectory()) for (const g of fs.readdirSync(p)) socks.add(p + "/" + g);
            else socks.add(p);
        } catch {}
    }
    // null: no connection. A socket that accepts a connection counts as an agent,
    // whatever it answers; the key count is read once the whole header arrived.
    const ask = (p) => new Promise((done) => {
        const c = net.connect(p);
        let connected = false, buf = Buffer.alloc(0);
        const finish = (v) => { clearTimeout(t); c.destroy(); done(v); };
        const t = setTimeout(() => finish(connected ? 0 : null), 3000);
        c.on("connect", () => { connected = true; c.write(Buffer.from([0, 0, 0, 1, 11])); });
        c.on("data", (d) => {
            buf = Buffer.concat([buf, d]);
            if (buf.length >= 9) finish(buf[4] === 12 ? buf.readUInt32BE(5) : 0);
        });
        c.on("end", () => finish(connected ? 0 : null));
        c.on("error", () => finish(connected ? 0 : null));
    });
    (async () => {
        let reachable = 0, keys = 0;
        for (const p of socks) { const n = await ask(p); if (n !== null) { reachable++; keys += n; } }
        console.log(reachable + " " + keys);
    })();
')
agent_status=$?
read -r agents keys <<<"$agent_result"
if [ "$agent_status" -ne 0 ] || ! [[ "$agent_result" =~ ^[0-9]+\ [0-9]+$ ]]; then
    fail 'the SSH agent check could not run'
elif [ "$keys" -gt 0 ]; then
    fail "a forwarded SSH agent offers $keys key(s)"
elif [ "$agents" -gt 0 ]; then
    fail "an SSH agent is forwarded (no keys loaded now, but keys added on the host become usable)"
else
    pass 'no SSH agent reachable'
fi

# The container is meant to hold no GitHub credential at all.
# Values are never printed: a URL or header can carry a credential. Each query must
# succeed or find nothing (status 1); anything else is a failure, not a pass.
git_query() {  # git_query <regex> <file>: NUL-separated "key\nvalue" records
    git config -z --get-regexp "$1" >"$2" 2>/dev/null
    case $? in 0|1) return 0 ;; *) return 1 ;; esac
}
gitq=$(mktemp) || { fail 'cannot create a temporary file'; finish; }
helpers=0
if git_query '^credential\..*helper$' "$gitq"; then
    while IFS= read -r -d '' record; do
        case "$record" in *$'\n'?*) helpers=$((helpers + 1)) ;; esac   # a non-empty value
    done <"$gitq"
    if [ "$helpers" -gt 0 ]; then
        fail "a Git credential helper is configured ($helpers setting(s), not shown)"
    else
        pass 'no Git credential helper is configured'
    fi
else
    helpers=1; fail 'cannot read the Git credential helper settings'
fi
if ! git_query '^http\..*extraheader$' "$gitq"; then
    fail 'cannot read the Git HTTP header settings'
elif [ -s "$gitq" ]; then
    fail 'git sends an extra HTTP header (http.*.extraHeader; value not shown)'
else
    pass 'git sends no extra HTTP header'
fi
# A user name in an http(s) URL is a token or a login; any URL with a password is a
# credential. (ssh://git@... is an ordinary SSH user name.)
if ! git_query '\.(url|insteadof|pushurl)$' "$gitq"; then
    fail 'cannot read the Git URL settings'
elif tr '\0' '\n' <"$gitq" | grep -qiE 'https?://[^/@ ]+@|://[^/@ :]+:[^/@ ]+@'; then
    fail 'a Git URL carries a user name or password (not shown)'
else
    pass 'no Git URL carries credentials'
fi
rm -f "$gitq"

# What would git send to GitHub? Asked from / so that no repository configuration is
# read, only when no helper is configured, and without printing the answer.
if [ "$helpers" -eq 0 ]; then
    errs=$(mktemp) || { fail 'cannot create a temporary file'; finish; }
    got=$(cd / && printf 'protocol=https\nhost=github.com\n\n' \
        | GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS= timeout 20 git credential fill 2>"$errs")
    status=$?
    if printf '%s\n' "$got" | grep -qE '^(password|credential|authtype|oauth_refresh_token)='; then
        fail 'git obtains a GitHub credential'
    elif [ "$status" -eq 128 ] && grep -q 'terminal prompts disabled' "$errs"; then
        pass 'git obtains no GitHub credential'
    else
        fail "the Git credential check did not finish as expected (status $status)"
    fi
    rm -f "$errs"; unset got
else
    skip 'Git credential lookup not run because a helper is configured'
fi
for var in GH_TOKEN GITHUB_TOKEN; do
    if [ -n "${!var:-}" ]; then fail "$var is set"; else pass "$var is not set"; fi
done

# Docker copies the client's proxy settings into the containers it creates. Started
# through scripts/claude.sh it has none; this catches containers created some other
# way (it checks these variables for a user name or password).
for var in HTTP_PROXY HTTPS_PROXY FTP_PROXY ALL_PROXY http_proxy https_proxy ftp_proxy all_proxy; do
    case "${!var:-}" in
        '') ;;
        *@*) fail "$var carries credentials (value not shown); remove them from the host's Docker proxy settings" ;;
        *) info "$var is set (no credentials in it)" ;;
    esac
done
if [ -n "${GIT_ASKPASS:-}" ]; then fail 'GIT_ASKPASS is set (VS Code can answer credential prompts)'; else pass 'GIT_ASKPASS is not set'; fi

if [ -f "$HOME/.gitconfig" ]; then
    info "~/.gitconfig exists with $(git config --file "$HOME/.gitconfig" --list 2>/dev/null | wc -l) setting(s) (not shown)"
else
    pass 'no ~/.gitconfig (host file not copied)'
fi
if command -v gpg >/dev/null; then info 'gpg is installed; check for forwarded keys with: gpg -K'; else pass 'gpg not installed'; fi

echo '== authentication'
claude_auth=$(claude auth status --json 2>/dev/null | jq -r '"\(.loggedIn) \(.authMethod // "-")"' 2>/dev/null)
case "$claude_auth" in
    'true claude.ai'*) pass 'claude: logged in with a claude.ai subscription' ;;
    true*) fail "claude: logged in with '${claude_auth#true }'" ;;
    *) skip 'claude: not logged in' ;;
esac
info 'codex authentication belongs to the reviewer user; check it from the host (see README.md)'
finish
