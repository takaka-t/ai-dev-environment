# Vulnerability assessment

Record of the image scans and the decision taken for each finding. The aim is to
judge the real risk in this environment, not to reach zero findings.

## Latest assessment: 2026-12-22 (UTC)

### Method

| Item | Value |
| --- | --- |
| Scanner | [Grype](https://github.com/anchore/grype) 0.124.0, image `anchore/grype@sha256:4a04a5aa499cf7b31034a7a64adc098d642ab35b76535db878503dfacf8e9a77` |
| Grype database | schema v6.1.11, built 2026-12-22T06:20:55Z |
| Scan time | 2026-12-22T15:30Z |
| Reachability check for Go programs | [govulncheck](https://go.dev/doc/security/vuln/) v1.11.0 in binary mode, Go 1.27.5, vuln.go.dev data of 2026-12-16 |
| Official sources | [curl advisories](https://curl.se/docs/security.html), [Debian security tracker](https://security-tracker.debian.org/tracker/), [Go vulnerability database](https://pkg.go.dev/vuln/), [GitHub advisories](https://github.com/advisories) |
| Platform | linux/arm64 |

Local images were scanned from `docker save` archives, so the scanner had no
Docker socket. Base images were scanned from the registry by digest. Counts
below are distinct vulnerability IDs.

The VS Code Docker extension shows Docker Scout figures for the base image of
each `FROM` line. Scout uses another database and requires signing in to Docker,
so it was not used here.

### Targets

| Image | Identifier | Built from |
| --- | --- | --- |
| `ai-dev-environment:local` (dev) | image ID `sha256:31d609bbe2cf8d7ef4e573ec41d5906fb4651ebd59d099fa8f2cabd07e83238a` | `node:24-trixie-slim@sha256:fc3d17e5f2086c620cceb5410af6a7b1e44e6e3079865fbd991101784c896fe6`, `docker:29.10.2-cli@sha256:cc8dfc3346c62e18fef4a763004e6a4a09edbe23c2796b5a531bc416fea27439` |
| `ai-dev-environment-dind:local` (sidecar) | image ID `sha256:03ff4cc7bb475ed9d19ac91a3d5ad0857966aa4bb0090367d5425749effdcd73` | `docker:29.10.2-dind-rootless@sha256:e56c5ebc87cf108b571f65b11955793eeeda593c7ef40565e368a222c28f9ad9` |

Local image IDs change with every build. The digests and versions pinned in the
Dockerfiles identify the inputs.

### Results

| Image | Critical | High | Medium | Low |
| --- | --- | --- | --- | --- |
| dev, before this round | 14 | 108 | 82 | 13 |
| **dev, now** | **14** | **85** | 77 | 13 |
| sidecar, before this round | 0 | 10 | 5 | 2 |
| **sidecar, now** | **0** | **6** | 4 | 2 |
| base `node:24-trixie-slim` (reference) | 2 | 43 | 48 | 6 |
| base `docker:29.10.2-cli` (reference) | 0 | 9 | 4 | 1 |
| base `docker:29.10.2-dind-rootless` (reference) | 0 | 10 | 5 | 2 |

### Fixed

| Change | Findings removed |
| --- | --- |
| Sidecar: `busybox`, `busybox-binsh`, `ssl_client` 1.38.0-r9 to r13; `shadow-libs`, `shadow-subids` 4.20.4-r1 to 4.20.5-r0. Pinned versions in [dind/Dockerfile](../dind/Dockerfile) | CVE-2026-124747, CVE-2026-38753, CVE-2026-38755, CVE-2026-150246 |
| Dev: npm, npx, corepack and yarn removed from the image after the CLIs are installed | 23 High in npm's bundled `tar` 7.5.22 (CVE-2026-140229 and 20 others, no npm release with the fix) and `promzard` (CVE-2026-127109) |

Debian packages had no pending updates (`apt list --upgradable` was empty).

### Accepted: Critical

All 14 Critical IDs are in the dev image. 13 are accepted below; none of them has
a fixed version that this environment could install. The 14th, CVE-2026-48501 on
`gh`, is a false positive (see below).

| ID | Package | Official assessment | Needed for exploitation | In this environment |
| --- | --- | --- | --- | --- |
| CVE-2026-10536 | curl, libcurl 8.14.1-2+deb13u7 | curl: Low. Debian trixie: no-dsa (minor issue) | HTTP/2 stream dependencies (`CURLOPT_STREAM_DEPENDS`) | Not used by git or curl as run here |
| CVE-2026-11856 | curl, libcurl | curl: Medium. Debian: no-dsa | Digest authentication reused across origins | No Digest authentication; the containers hold no GitHub credentials |
| CVE-2026-18924 | curl, libcurl | curl: Low. Debian: no-dsa | HTTP/2 server push on shared connections | Not enabled |
| CVE-2026-19931 | curl, libcurl | curl: Medium. Debian: no-dsa | Negotiate (Kerberos) authentication | No Negotiate server |
| CVE-2026-86414 | curl, libcurl | curl: Low. Debian: no-dsa | An HTTP proxy | No proxy configured |
| CVE-2026-8926 | curl, libcurl | curl: Low. Debian: no-dsa | A `.netrc` file together with a user name in the URL | No `.netrc` |
| CVE-2026-9079 | curl, libcurl | curl: Medium. Debian: no-dsa | Proxy credentials | No proxy configured |
| CVE-2026-92388 | curl, libcurl | curl: Low. Debian: no-dsa | FTP wildcard transfers | No FTP |
| CVE-2026-151128 | perl 5.40.1-6+deb13u1 (Module::Load) | Debian: vulnerable, unfixed in all releases | Untrusted names passed to `load_remote` or `autoload_remote` | perl is present because git depends on it. Only perl's own library modules call these functions, and no program here passes them outside input |
| CVE-2026-151129 | perl (Module::Load) | Debian: vulnerable, unfixed in all releases | Untrusted module names | As above |
| GO-2026-4337 (CVE-2025-68121) | gitleaks 8.30.1 (Go 1.24.11) | Go: fixed in Go 1.24.13 | A TLS client or server whose configuration changes between handshakes | gitleaks scans files and git history locally and makes no network connections. The TLS code is linked through its libraries |
| GO-2026-6612 (CVE-2026-78663) | gitleaks | Go: fixed in Go 1.26.9 | An HTTP/2 server | gitleaks serves nothing |
| GO-2026-6888 (CVE-2026-111497) | gitleaks (andybalholm/brotli) | fixed in brotli 1.2.7 | Decompressing crafted brotli data | Only when gitleaks scans archives (off by default); the effect is memory exhaustion of the scan |

The curl findings were reported three times, for `curl`, `libcurl4t64` (curl
command) and `libcurl3t64-gnutls` (git). Removing the curl command would not
remove the code, since git uses the same library.

Decisions:

- **curl, libcurl:** accepted. Rebuilding the image picks up Debian point-release
  fixes. Re-evaluate before introducing an HTTP proxy or a `.netrc` file.
- **perl:** accepted. It cannot be removed while git depends on it.
- **gitleaks:** accepted for now. 8.30.1 is the latest release, and gitleaks is not
  run until the Git hooks of Phase 2. govulncheck finds 77 vulnerable functions
  linked into it (TLS, HTTP, SSH, archive parsing), and none of the features that
  use them is used by its local scanning. Update when a release appears, and
  re-evaluate before the hooks are added. It is not rebuilt from source.

### Accepted: High (summary)

| Where | Findings | Fix available | Decision |
| --- | --- | --- | --- |
| Debian packages in dev (curl, expat, sqlite, krb5, util-linux, glibc, gcc runtime, ncurses, sasl, git) | 58 | No (Debian no-dsa or not yet fixed) | Accept; pick up fixes by rebuilding |
| gitleaks | 24 | Only by a new release | As for its Critical findings |
| `docker-compose` 5.8.1 and `docker-buildx` 0.39.1, in both images | CVE-2026-97044, -97047, -97048, -97050 (Go 1.27.4 standard library: CPU or memory exhaustion while parsing responses) | Go 1.27.5 exists; no compose or buildx release yet | Accept. Effect: a malicious registry or server can exhaust resources. Update on release |
| `docker-buildx` | CVE-2026-17106 (moby/go-archive: tar extraction outside the target) | No buildx release | Accept. Extraction runs as `builder`, which cannot write to `node`'s home, nor to the project where Linux permissions apply |
| `docker-buildx` | CVE-2026-92543 (insecure registry fallback) | No | Accept. No insecure registry is configured |
| Sidecar `ctr` | CVE-2026-97044 and others in its libraries | Upstream only | Accept. `ctr` is never run here |

govulncheck also lists Moby daemon advisories linked into `docker-buildx` (plugin
privileges, AuthZ, `docker cp`, Swarm). They concern the daemon, not this client.

### False positives

| Finding | Reason |
| --- | --- |
| CVE-2026-48501 (GHSA-8xvp-7hj6-mcj9) on `gh`, rated Critical | Matched against Debian's `gh` package. The advisory covers gh ≤ 2.92.0 and is fixed in 2.93.0; the image has gh 2.108.0 from cli.github.com |
| GO-2026-7051 on the sidecar's `rootlesskit` | govulncheck finds the module (golang.org/x/net) but none of the vulnerable functions in the binary |

### Not covered

- Claude Code and Codex are native executables; scanners do not see inside them.
- linux/amd64 builds were not scanned.
- Nothing is downloaded when the containers start: VS Code is not attached to them
  (Dev Containers was dropped), so no VS Code server runs there.

### Considered for removal

| Package | Decision |
| --- | --- |
| npm, npx, corepack, yarn | Removed from the dev image. Projects use their own in their containers |
| curl command | Kept: used by `ai-dev-verify` and for checking local apps; the same library stays for git |
| perl | Kept: required by git |
| gitleaks | Kept; runs as the pre-commit hook since Phase 2 (see the re-evaluation below) |
| Sidecar `ssl_client`, `docker-compose`, `docker-buildx`, `ctr`, git, openssh-client | Kept: part of the official image and not run here; only security updates are applied to it |

### Re-evaluation: gitleaks as the pre-commit hook (2026-12-25)

Phase 2 makes `git commit` in the development container run
`gitleaks git --pre-commit --staged` (with the environment's rules, redacted) as
`node` by default (a repository can skip the hook; see the README). The human's scan before a push runs the same binary with `--network none`.

- **Release:** 8.30.1 is still the latest (checked 2026-12-25); no fixed release.
- **Reachability:** the hook reads the staged diff from Git. It makes no network
  connection, serves nothing, and uses neither TLS nor SSH, so the TLS, HTTP and SSH
  findings do not apply. The decompression findings (brotli, klauspost/compress)
  apply only to archive scanning, which is off by default and not enabled.
- **Worst case:** crafted staged content slows gitleaks down or crashes it. The hook
  then fails and the commit is refused; gitleaks has no more rights than `node`.
- **Decision:** accepted. Update gitleaks when a release appears.

### How to repeat

See "Check for vulnerabilities" in the [README](../README.md#daily-use). Record
the date, the image identifiers, the tool and database versions, and the
decisions in this file.
