# yuppssh-proxy-shell: Docker Hub pull-through cache (Zot) — design

Status: approved 2026-11-30 (short design; small change).

## Intent

`yuppssh-proxy-shell HOST` gives an offline HOST a shell whose tools reach the
internet through this (internet-connected) machine. `docker-proxy-on` in that
shell already points HOST's dockerd at the proxy. Repeated pulls of the same
images re-download from Docker Hub every time. We want those pulls served
from a cache on *this* machine, while the image still lands in HOST's own
Docker image store as usual.

## Goals

- `docker-proxy-on` enables proxy **and** cache in one step; `docker pull
  ubuntu:latest` on HOST is unchanged and goes through the cache.
- Cache (Zot storage) persists on this machine across sessions.
- `docker-proxy-off` and the shell's exit restore HOST's dockerd config
  exactly as it was.

## Non-goals

- Caching registries other than Docker Hub (ghcr.io, quay.io, ...): they keep
  using the HTTP proxy. Docker's `registry-mirrors` only applies to Docker Hub.
- DNS redirection or TLS interception of `registry-1.docker.io`.
- Caching for `yuppssh-share`.

## Anti-goals

- Clobbering unrelated `daemon.json` settings, or leaving HOST's dockerd
  pointing at a tunnel that no longer exists.
- Exposing Zot beyond loopback.

## Approaches considered

1. **Transparent mirror via `registry-mirrors` (chosen).** Zot runs here;
   ssh forwards it to HOST's loopback; dockerd lists it as a mirror. Ordinary
   commands, Compose and BuildKit use it. Costs a dockerd restart (already
   true of `docker-proxy-on`).
2. Explicit `docker-cache-pull IMAGE` that pulls from Zot and retags. No
   daemon restart, but nothing else uses the cache. Rejected.
3. DNS pointing `registry-1.docker.io` at Zot. Fails TLS verification.
   Rejected.

## Design

### This machine

- Zot (full build: needs the sync extension) runs loopback-only on
  `127.0.0.1:$YUPPSSH_ZOT_PORT` (default 5050), storage under
  `${XDG_DATA_HOME:-~/.local/share}/yuppssh/zot`, config generated next to
  it. Sync: `registry-1.docker.io`, `onDemand: true`, `tlsVerify: true`;
  `http.compat: ["docker2s2"]`.
- Started on demand by `yuppssh-proxy-shell`; reused if already running
  (pidfile `$XDG_RUNTIME_DIR/yuppssh-zot.pid`); **left running** after the
  shell exits so concurrent/later sessions share it. (Builder's call: no
  refcounting.)
- Zot reaches Docker Hub directly (this machine has internet).
- No `zot` installed → the shell still works, proxy-only; banner says the
  cache is off.

### Tunnel

- Second reverse forward on the same ssh connection:
  `-R 127.0.0.1:$((port+1)):127.0.0.1:$YUPPSSH_ZOT_PORT` (default HOST port
  3130 with `-p 3129`). `-p` thus moves both HOST ports.

### HOST (`docker-proxy-on` / `docker-proxy-off` in rc.bash)

- On: back up `/etc/docker/daemon.json` (or record that it was absent) to
  `/etc/docker/daemon.json.yuppssh-proxy` — persistent, so a dropped session
  can be recovered; if that backup already exists, restore it first (it is the
  true original). Merge `http://127.0.0.1:<cacheport>` into `registry-mirrors`
  (prepended, existing mirrors kept, no duplicate) with python3, else jq;
  with neither and an existing non-empty daemon.json, skip the cache and say
  so (proxy still enabled). Validate with `dockerd --validate --config-file`
  when supported. Write the proxy drop-in, then restart docker once. On any
  failure: restore both and restart.
- Off (and EXIT trap): restore daemon.json from backup (or remove it if it was
  absent), remove backup and drop-in, restart once.
- Mirror over plain HTTP to 127.0.0.1 is allowed (loopback is insecure by
  default); `NO_PROXY` already covers 127.0.0.1.
- Banner and the docker wrapper's `[yuppssh-proxy]` note mention the cache.

### Install

- chezmoi `apps/apps.tsv`: `zot` row, desktop tier, release `project-zot/zot`,
  raw-binary asset excluding `-minimal`, `-debug`, `zli`, `zb`.

## Left to the builder

Exact JSON-merge helper shape, wording of messages, test stubs.
