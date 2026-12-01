# yuppssh-proxy-shell: session-scoped docker login (private ACR) — design

Status: approved 2026-11-30 (short design; small change).

## Intent

Pull private images from Azure Container Registry on an offline HOST through
`yuppssh-proxy-shell`, keeping existing references unchanged
(`<registry>.azurecr.io/endpoint/container:latest`), with the registry
credentials gone when the proxy shell exits.

## Goals

- `docker login <registry>.azurecr.io` and `docker pull <registry>.azurecr.io/...`
  work unchanged in the proxy shell after `docker-proxy-on` (dockerd reaches ACR
  through the existing HTTP proxy drop-in).
- Credentials live only in the session's temp dir (`$d/docker`, inside the
  0700 `mktemp -d` dir) and are removed with it on exit, disconnect, HUP, INT
  or TERM (the existing remote trap).
- Works for `docker ...` and `sudo docker ...` alike.

## Non-goals

- Caching ACR images (Zot stays Docker Hub only; Docker's `registry-mirrors`
  cannot transparently mirror other registries).
- Automatic Azure login, token acquisition or rotation.
- Storing credentials on the local machine.

## Anti-goals

- Writing to HOST's `~/.docker/config.json` (or root's) during the session.
- DNS redirection or TLS interception of `*.azurecr.io`.

## Approaches

1. **Direct ACR over the proxy, session-scoped Docker config (chosen).**
   Unchanged references; no caching of ACR.
2. TLS/DNS interception into Zot: unchanged references and caching, but needs
   a private CA and forged certificate on HOST. Rejected: fragile and
   security-sensitive.
3. Explicit Zot reference (`127.0.0.1:3130/acr/...`): cacheable, but changes
   references. Rejected by the user.

## Design

- The remote bootstrap creates `$d/docker` next to `$d/bin`.
- The docker wrapper (`share/yuppssh-proxy/wrap.sh`) exports
  `DOCKER_CONFIG=<session dir>/docker` before exec'ing the real docker.
  The wrapper runs after `sudo` (the `sudo ` alias), so the variable survives
  sudo; CLI plugins (compose, buildx) honor `DOCKER_CONFIG` too.
  *Builder's call:* `DOCKER_CONFIG` in the wrapper instead of `--config`,
  because plugins read the variable and it needs no argument rewriting.
- The banner says docker logins are kept for this session only.
- Recommended credential: ACR repository-scoped token with `content/read` only.

## Left to the builder

Exact banner wording; test names.
