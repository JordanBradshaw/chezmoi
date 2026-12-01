# yuppssh-proxy-shell: offline caches for a private registry and git

Date: 2026-12-01. Builds on `2026-12-01-yuppssh-proxy-shell-git-make-design.md`.

## Goal

On a HOST reached through `yuppssh-proxy-shell`, `docker compose pull` of a
private registry's images and `git clone/fetch/pull/checkout` (with
submodules) of a private git server keep working when this machine (the
laptop) has no internet, as long as the laptop fetched them once while online.
Image references and git remote URLs on HOST stay exactly as they are.

Employer hostnames never appear in the public repos. Everything is driven by
two variables the user sets in an unmanaged file
(`~/.config/zsh/zshenv.d/50-local.zsh`):

```zsh
export YUPPSSH_REGISTRIES="registry.example.io"            # space-separated hostnames
export YUPPSSH_GIT_MIRRORS="git@git.example.com: https://git.example.com/"   # URL prefixes
```

Unset (the default), nothing below runs and the shell behaves as today.

## Ports

`-p PORT` (default 3129) is the proxy. HOST loopback ports, each forwarded
with `-R` to a laptop loopback service:

| HOST port | laptop service |
|---|---|
| PORT | gost |
| PORT+1 | zot, private registries over TLS (`YUPPSSH_REGISTRY_PORT`, 5443) |
| PORT+2 | git cache (`YUPPSSH_GIT_PORT`, 5052) |

A service that fails to start (or a PORT too high for its offset) is skipped
with one warning; the shell still opens.

## 0. The Docker Hub cache goes

The user added the Docker Hub zot (`_zc_yuppssh_zot`, `registry-mirrors` in
HOST's daemon.json) for this use case; the images it needs all come from a
private registry, which `registry-mirrors` cannot cover. It is removed:
`_zc_yuppssh_zot`, `_zc_yuppssh_zot_config`, `YUPPSSH_ZOT_PORT`, the
daemon.json merge/validate/backup in `docker-proxy-on`, its banner and
wrapper lines, and their tests. `docker-proxy-on` no longer touches
daemon.json and no longer needs python3/jq. Kept for one release: a
leftover `daemon.json.yuppssh-proxy` backup from an older session is still
restored by `docker-proxy-on`/`-off` (stale recovery), so no HOST is left
with a mirror pointing at a dead port. Docker Hub can still be cached by
listing `registry-1.docker.io` in `YUPPSSH_REGISTRIES` (same remap; note
repository names share one namespace in that zot, first registry in the
list that has a name wins). The laptop's old zot data
(`~/.local/share/yuppssh/zot*`) and a running old zot are left alone.

## 1. Private registry cache (approach A: hostname remap)

Docker's `registry-mirrors` only applies to Docker Hub, so HOST's dockerd is
pointed at the cache by name.

### Laptop

- A zot instance (`_zc_yuppssh_registry`): TLS on
  `127.0.0.1:${YUPPSSH_REGISTRY_PORT:-5443}`, storage
  `${XDG_DATA_HOME:-~/.local/share}/yuppssh/registry/zot`, `compat:
  ["docker2s2"]`, sync extension with one `onDemand` registry entry per
  hostname in `YUPPSSH_REGISTRIES` (`https://HOST`, `tlsVerify: true`), in
  list order. Pid/port files `${XDG_RUNTIME_DIR:-/tmp}/yuppssh-registry.{pid,port}`.
  It stays up for later shells.
- A local CA, made once with `openssl`: `.../yuppssh/ca/ca.{key,crt}` (key
  mode 600, 10 years). A server cert signed by it with SANs = the registry
  hostnames, regenerated when the hostname list changes (the list is kept
  next to it). The running zot restarts when the cert or credentials change.
- Upstream credentials, written to a mode-600 zot `credentialsFile`
  (`{"HOST": {"username": U, "password": P}}`) from the laptop's docker
  config (`${DOCKER_CONFIG:-~/.docker}/config.json`) on every shell start:
  `credHelpers[HOST]` or `credsStore` → `docker-credential-NAME get`;
  else `auths[HOST]`: with `identitytoken`, user from `auth` (or
  `00000000-0000-0000-0000-000000000000`) and the token as password; else
  `auth` decoded as `user:password`. None found → that host syncs
  anonymously, with a warning saying how to log in (`docker login HOST`;
  for Azure `az acr login -n NAME`). Secrets never go to argv or logs.
- Offline the cached images are served as they are (verified by test: pull,
  stop the upstream, pull again).

### HOST (`docker-proxy-on`, in `rc.bash`)

When the session has the registry cache (`@REGISTRIES@` and `@REGPORT@`
filled in), `docker-proxy-on` also:

1. Writes the CA to `/etc/docker/certs.d/HOST/yuppssh-proxy.crt` for each
   hostname (dockerd trusts every `*.crt` there; no backup needed), creating
   the directory if missing and remembering that it did.
2. Appends `127.0.0.1 HOST... # yuppssh-proxy` to `/etc/hosts` (through a
   temp file, mode and owner kept).
3. Starts `socat TCP-LISTEN:443,bind=127.0.0.1,reuseaddr,fork
   TCP:127.0.0.1:REGPORT` under sudo in the background, pid in
   `/run/yuppssh-proxy-registry.pid`. No socat → the registry part is
   skipped with a message; the rest of docker-proxy-on goes on.
4. Adds the hostnames to `NO_PROXY` in the systemd drop-in so dockerd
   connects to 127.0.0.1:443 itself instead of through gost.

`docker-proxy-off` (and exit) undoes all four. Stale recovery at the next
`docker-proxy-on`: remove `# yuppssh-proxy` lines from `/etc/hosts`, kill the
pid in the pid file if it is a socat, remove `yuppssh-proxy.crt` files under
`/etc/docker/certs.d/*/` (and directories left empty that only held it).
`YUPPSSH_HOSTS_FILE`, `YUPPSSH_DOCKER_CERTS`, `YUPPSSH_REGISTRY_PIDFILE`
move the files, for tests (like the existing `YUPPSSH_DOCKER_*`).

The banner and `docker` wrapper note say which registries go through the
cache. The wrapper sets `DOCKER_CONFIG` to the session dir already; zot needs
no login, so pulls work without one.

## 2. Git cache

### Laptop

- `bin/zc-git-cache` (python3, stdlib only): a `ThreadingHTTPServer` on
  `127.0.0.1:${YUPPSSH_GIT_PORT:-5052}` serving git's smart HTTP protocol
  (v0 and v2) read-only by running `git http-backend` as CGI (own small
  runner; `cgi`/`CGIHTTPRequestHandler` are gone in recent Python).
  Receive-pack is refused (403).
- Cache root `${XDG_DATA_HOME:-~/.local/share}/yuppssh/git`, one bare
  `--mirror` repo per upstream repo at `KEY/PATH.git` (`PATH` without a
  trailing `.git`; no `..`, no absolute paths). `KEY` is the host of a
  `YUPPSSH_GIT_MIRRORS` prefix (`git@host:`, `https://host/`,
  `ssh://user@host/` → `host`; `file:///…` → `local`, for tests); prefixes
  with the same host share a mirror.
  The upstream URL is the first configured prefix for that host + PATH
  (+ `.git` if the prefix ends in `:` or `/` and PATH lacks it).
- On `info/refs`: no mirror → `git clone --mirror` (timeout
  `YUPPSSH_GIT_CLONE_TIMEOUT`, 600 s); mirror → `git remote update --prune`
  unless it fetched in the last 10 s (timeout `YUPPSSH_GIT_FETCH_TIMEOUT`,
  20 s). A failed fetch (offline) serves the last copy; a failed clone is a
  502 with the reason. One lock per repo. Upstream git runs with
  `GIT_TERMINAL_PROMPT=0` and, unless set, `GIT_SSH_COMMAND='ssh -o
  BatchMode=yes'`, inheriting the starting shell's ssh agent and git
  credentials. Log at `.../yuppssh/git-cache.log` (no secrets).
- Lifecycle like zot (`_zc_yuppssh_gitcache`): started when
  `YUPPSSH_GIT_MIRRORS` is set and python3 and `git http-backend` exist,
  pid/port files `${XDG_RUNTIME_DIR:-/tmp}/yuppssh-git-cache.{pid,port}`,
  left running; restarted when `YUPPSSH_GIT_MIRRORS` changed (kept in the
  state dir).

### HOST (`rc.bash`)

With `@GITPORT@` and `@GITMIRRORS@` filled in, the shell adds session-only
git config through `GIT_CONFIG_COUNT`/`GIT_CONFIG_KEY_n`/`GIT_CONFIG_VALUE_n`
(appended after any the user's `.bashrc` set), for each prefix:

- `url.http://127.0.0.1:GITPORT/KEY/.insteadOf=PREFIX`
- `url.PREFIX.pushInsteadOf=PREFIX` so pushes go to the real remote.

Stored remote URLs stay the originals, so relative submodule URLs resolve to
the original host and go through the cache too. The banner lists the
prefixes; the `git` wrapper note says "fetches via the git cache on ORIGIN".
`sudo git` drops the variables (as for the proxy).

Git LFS objects are not cached (HOST has no git-lfs; pointer files stay).

## 3. `yuppssh-cache` (laptop)

- `yuppssh-cache` — status: services up or down with ports, the mirrored
  git repos with last fetch time, cached image repositories (zot
  `/v2/_catalog`), sizes.
- `yuppssh-cache git URL...` — mirror URL (must match a prefix), then the
  submodules named in `.gitmodules` of every branch head, recursively.
- `yuppssh-cache image REF...` — pull REF through the registry cache (GET
  its manifest with Accept for index/manifest list, then each platform's
  manifest and blobs), so it is cached before going offline.

## Tests

`tests/remote_test.zsh` with stubs, as for the other helpers, plus real
local runs: zot TLS cache against a local upstream registry (zot or
`registry:2` image is not required — a second local zot works) including an
offline re-pull; git cache against a local upstream (`file://` or a second
http-backend) for clone, fetch, offline fetch, push refused, submodules via
relative URLs, protocol v2. Jetson end-to-end with the user (Task 5).
