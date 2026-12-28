# seccomp profiles

Each profile is Docker's default profile with **one rule appended** at the end of
`syscalls`; nothing else is changed. The base is `profiles/seccomp/default.json`
of [moby v27.4.0](https://github.com/moby/moby/blob/v27.4.0/profiles/seccomp/default.json),
licensed under the Apache License 2.0 (see [LICENSE](LICENSE) in this directory).

| File | Used by | Added system calls |
| --- | --- | --- |
| `docker.json` | the rootless Docker sidecar | `clone` `unshare` `setns` `mount` `umount2` `pivot_root` `sethostname` `keyctl` |
| `dev.json` | the development container | `clone` `unshare` `mount` `umount2` `pivot_root` |

The lists were found by removing one call at a time until something stopped
working. Kernel permission checks still apply to these calls.

To update the base, replace everything except the appended rule with the newer
default profile, then run the regression checks (`ai-dev-verify`, a container
build and run inside the sidecar, and the Codex sandbox check).
