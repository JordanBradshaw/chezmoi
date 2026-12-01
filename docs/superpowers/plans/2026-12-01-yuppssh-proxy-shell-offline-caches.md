# yuppssh-proxy-shell offline caches — implementation plan

Spec: `docs/superpowers/specs/2026-12-01-yuppssh-proxy-shell-offline-caches-design.md`.
Repo: yupps-zsh (`~/.config/zsh/plugins/yupps-zsh`), public. Follows Task 4
of `2026-12-01-yuppssh-proxy-shell-git-make.md`; Task 5 there (end-to-end on
the Jetson with the user) covers these too.

Global constraints:
- No employer hostnames, registry names or org names anywhere in the repo or
  commit messages; examples use `registry.example.io`, `git.example.com`.
- Unset `YUPPSSH_REGISTRIES` / `YUPPSSH_GIT_MIRRORS` → behaviour and output
  identical to today (existing tests unchanged and passing).
- A cache that fails to start warns once and is skipped; the shell opens.
- Nothing stays on HOST after `docker-proxy-off`/exit; stale state from a
  dropped session is recovered by the next `docker-proxy-on`.
- Secrets (registry tokens) only in mode-600 files under the laptop data dir;
  never in argv, logs, HOST files or test output.
- Style: match `functions.d/26-functions-remote.zsh` and
  `share/yuppssh-proxy/*` (`##?` notes, `emulate -L zsh`, zf_* builtins, POSIX
  sh in wrap.sh, bash in rc.bash). Commit locally on main, stage only own
  hunks (another session edits this checkout), leave untracked `docs/`, no push.
- Tests: `zsh tests/remote_test.zsh`, `zsh tests/completion_test.zsh`,
  `zsh tests/help_test.zsh` all pass.

## Task 6: private registry cache (spec §0, §1)

Also remove the Docker Hub zot per spec §0 (keep stale daemon.json-backup
restore).

Files: `functions.d/26-functions-remote.zsh` (`_zc_yuppssh_registry_config`,
`_zc_yuppssh_registry_ca`, `_zc_yuppssh_registry_creds`,
`_zc_yuppssh_registry`, wiring in `yuppssh-proxy-shell`: `-R
127.0.0.1:PORT+1:127.0.0.1:REGPORT`, `@REGISTRIES@`, `@REGPORT@`, CA PEM
into the session dir as `registry-ca.crt`), `share/yuppssh-proxy/rc.bash`
(docker-proxy-on/off steps 1–4 + stale recovery + banner),
`share/yuppssh-proxy/wrap.sh` (docker note), help notes, tests.

Steps:
1. Tests first (stubs for openssl/zot/socat/sudo/systemctl/docker-credential-*,
   temp files via `YUPPSSH_HOSTS_FILE`, `YUPPSSH_DOCKER_CERTS`,
   `YUPPSSH_REGISTRY_PIDFILE`): config JSON (TLS, sync list order, compat,
   credentialsFile); CA made once, cert regenerated on hostname change;
   creds from credHelpers / credsStore / identitytoken / auth / none
   (warning); zot restart on change; on/off/stale recovery leave
   hosts/certs/pid exactly as before; NO_PROXY in drop-in; no socat → skip
   registry part with message; unset `YUPPSSH_REGISTRIES` → no change.
2. Implement.
3. Real local check (no stubs): start the TLS zot against a local upstream
   (second zot on another port with an image pushed via `curl`/oras or
   `docker push`), pull through it with `curl --cacert` (manifest + blobs),
   stop the upstream, pull again from cache. Record commands/output.

## Task 7: git cache (spec §2)

Files: `bin/zc-git-cache` (new, python3 stdlib), `functions.d/26-functions-remote.zsh`
(`_zc_yuppssh_gitcache`, wiring: `-R 127.0.0.1:PORT+2:127.0.0.1:GITPORT`,
`@GITPORT@`, `@GITMIRRORS@`), `share/yuppssh-proxy/rc.bash`
(GIT_CONFIG_* insteadOf/pushInsteadOf, banner), `share/yuppssh-proxy/wrap.sh`
(git note), help notes, tests (add a python test file only if the repo's
runner picks it up; else drive the server from `tests/remote_test.zsh`).

Steps:
1. Tests first, against a local upstream (`file://` prefix → key `local`) and
   a real server process: clone via insteadOf of the original URL (stored
   remote stays original), fetch new commit, upstream removed → fetch still
   succeeds from cache, push → goes to the real remote (pushInsteadOf),
   receive-pack over the cache → 403, protocol v2 (`-c protocol.version=2`),
   relative submodule URLs resolve through the cache, path traversal
   (`..`) rejected, prefix → key/upstream mapping for `git@h:`,
   `https://h/`, `ssh://u@h/`, `.git` suffix handling, GIT_CONFIG_COUNT
   appended after an existing one.
2. Implement.

## Task 8: `yuppssh-cache` (spec §3) and local config

Files: `functions.d/26-functions-remote.zsh` (`yuppssh-cache`, notes,
completion like the other helpers), tests. Then (not in the repo) add
`YUPPSSH_REGISTRIES` / `YUPPSSH_GIT_MIRRORS` to the user's unmanaged
`~/.config/zsh/zshenv.d/50-local.zsh` (controller does this).

Steps: tests (status with services up/down, `git URL` mirrors + recursive
submodules, unknown prefix error, `image REF` fetches index → manifests →
blobs through the TLS zot) → implement.
