# yuppssh-proxy-shell: standalone git and make on HOST — design

Status: approved 2026-12-01.

## Intent

`yuppssh-proxy-shell HOST` gives an offline HOST a bash shell whose tools
reach the internet through this machine (gost over `ssh -R`). Today it only
wraps tools HOST already has. The user's hosts are Yocto images (QOS on
Jetson, aarch64): no apt, and often no git or make. The user does not want
either installed permanently. They want the proxy shell to bring git and make
along when HOST lacks them, usable for the session and gone when it ends.

## Goals

- When HOST has no `git` (or no `make`), the proxy shell's session gets a
  working one, without any setup step from the user.
- git works for `https://` remotes (through the proxy, like a native git in
  the shell today) as well as `ssh` remotes (through the existing
  `GIT_SSH_COMMAND`). Clone, fetch, pull, push, submodules.
- Nothing stays on HOST: the tools live in the session temp dir that is
  already removed on exit.
- Binaries are built from pinned sources, the same way chezmoi-deploy builds
  the other static tools for the zssh bundles.

## Non-goals

- Shipping git or make into the zssh or dev bundles (they can be added later;
  see "apps.tsv" below).
- Other tools (rsync, cmake, gcc, ...). The mechanism should not make that
  hard, but it is not built for a generic tool list now.
- git features that need Perl, Python, Tcl/Tk or gettext (`git svn`,
  `git send-email`, `gitk`, `git gui`, translations), and http push over
  WebDAV (expat).
- Replacing a git or make HOST already has (a git without https support is
  shadowed for the session only; see section 4).

## Anti-goals

- Anything written outside the session temp dir on HOST (no `~/.local`, no
  `/usr/local`, no `/tmp` leftovers after a normal exit).
- A noticeably slower start when HOST already has git and make.
- Downloading third-party prebuilt binaries at session start.

## Approaches

| | Approach | Trade-off |
|-|----------|-----------|
| **A (chosen)** | Static musl `make` and `git` recipes in chezmoi-deploy (`portable/static/`, zig cc, pinned sources); `yuppssh-proxy-shell` uploads the missing ones into the session dir | Real build work for git (curl + TLS + zlib); an extra ssh step before the shell. Leaves nothing on HOST and does not depend on zssh |
| B | Add git and make to the zssh bundle; proxy shell uses `/tmp/.zsh-portable` when present | No upload code, but only works after zssh ran, and the bundle stays in /tmp (against "not permanent") |
| C | Third-party prebuilt static git and make | Least work, but unpinned sources and someone else's build options; no official static git exists |

The user picked A, and asked for `https://` support (rather than ssh-only
git, which would have avoided curl and TLS).

## Design

### 1. Recipes in chezmoi-deploy (`portable/static/`)

- **`make.sh ARCH OUT`**: GNU make, single static binary, like `socat.sh`
  (`--without-guile`, no NLS). Normal `static_run` contract.
- **`git.sh ARCH OUT`**: git is not one file. Besides `git` (all builtins),
  `https://` needs the `git-remote-http` helper (with `git-remote-https` as a
  link), and some commands are still shell scripts in `libexec/git-core`
  (e.g. `git-submodule`, `git-sh-setup`). So `OUT` is a **gzipped tar of an
  install tree** with relative paths:
  - `bin/git`
  - `libexec/git-core/` — `git-remote-http`, `git-remote-https` (link), and
    the shell-script commands that need only `sh`; no dashed builtins
    (`SKIP_DASHED_BUILT_INS`)
  - `share/git-core/templates/`
  The recipe itself checks that `bin/git` and `git-remote-http` are static
  ELF for ARCH (the shared `STATIC_RUNNER` check only sees `OUT`, which here
  is not ELF), and documents the different output in its header.
- git built with `RUNTIME_PREFIX=YesPlease` so it finds its exec-path and
  templates relative to its own binary, wherever the tree is unpacked.
  `NO_PERL NO_PYTHON NO_TCLTK NO_GETTEXT NO_EXPAT` (and no PCRE).
- New static libraries in `deps.sh`, versions and sha256 pinned in `lib.sh`
  like ncurses/libpcap: **zlib**, a **TLS library** and **libcurl** (curl
  built without libpsl, nghttp2, brotli, zstd, idn, ldap; HTTP/HTTPS only).
- Arches: whatever `static_target` supports (x86_64, aarch64, armv7l).
- `tests/static_test.sh`: cover both recipes in the existing `STATIC_E2E=1`
  real-build tests (static, right arch; `git --version`, `make --version`
  run where the arch can run).

### 2. CA certificates

Static libcurl's built-in CA path will not match HOST. In the proxy shell's
rc, **only when the shipped git is used** and `GIT_SSL_CAINFO` is unset: set
`GIT_SSL_CAINFO` to the first existing of the usual system bundles
(`/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/tls/certs/ca-bundle.crt`,
`/etc/ssl/cert.pem`); if HOST has none, to a Mozilla CA bundle (curl.se
`cacert.pem`, pinned by sha256) that is shipped with git. HOST's own tools
are not affected.

### 3. Where the proxy shell gets the binaries

yupps-zsh is a separate repo from chezmoi-deploy, so the coupling is kept to
"find a checkout and run a recipe":

- Local cache: `${XDG_CACHE_HOME:-~/.cache}/yuppssh/tools/ARCH/` holding
  `make` and `git.tar.gz`, kept across sessions.
- Missing for HOST's arch: build it with chezmoi-deploy's
  `portable/static/{make,git}.sh ARCH OUT`, found the way `zssh` finds it
  (`ZSSH_DEPLOY`, `chezmoi-deploy` next to the chezmoi source dir,
  `${XDG_DATA_HOME:-~/.local/share}/chezmoi-deploy`). Print that it is
  building and that the first build takes minutes (docker, sources
  downloaded once).
- No checkout, unsupported arch, or a failed build: print one line saying
  git/make were not shipped and why, and start the shell anyway. Shipping is
  never fatal.
- A changed recipe does not trigger a rebuild automatically; deleting the
  cache dir does. (Builder's call whether to add a stamp like build.sh's
  `.recipe`.)

### 4. Probe and upload (yupps-zsh `functions.d/26-functions-remote.zsh`)

Current flow: one `ssh -t` that creates the temp dir and starts bash. New
flow, before it:

1. **Probe** (one non-interactive ssh): `uname -m`, and which of `git`,
   `make` HOST lacks. git counts as lacking when there is none **or** HOST's
   git cannot do https (no `git-remote-https` in `git --exec-path`; Yocto
   gits are often built without curl). In that case the shipped git goes
   ahead of HOST's on PATH for this session only, and the banner says so
   (my call: https is a goal, and nothing on HOST is changed). The probe
   also checks that `/tmp` allows exec (writes a one-line script into a
   temp dir and runs it); if not, nothing is shipped and one line says why
   (my call: QOS's `/tmp` mount options are unverified; no fallback dir
   such as `/dev/shm` until one is seen to be needed).
   If HOST has both, skip to the existing flow unchanged (no upload, no
   extra round trip beyond the probe).
2. **Upload** (one non-interactive ssh, only when something is missing):
   create the session dir with `mktemp -d /tmp/yuppssh-proxy.XXXXXX`, unpack a
   tar stream of the missing tools into `$d/tools/` (`bin/make`,
   `bin/git`, `libexec/`, `share/`, the CA bundle when needed), print the dir.
3. **Shell**: the existing `ssh -t` gets the dir instead of making its own,
   keeps the existing `trap 'rm -rf "$d"'` so the dir still goes however the
   shell ends. If the shell's ssh fails to start, the local side removes the
   dir with one more ssh (best effort).

Probe and upload use their own connections like the shell does
(`ControlPath=none`) unless the builder finds the user's ControlMaster safe
for them (they carry no `-R` forward); `-i KEY` and SSH_ARGS apply to all.

HOST needs `tar`; gzip is used when HOST has it, else the stream is sent
uncompressed (as zssh does). Without tar: skip shipping with a one-line
notice.

### 5. In the shell (`share/yuppssh-proxy/rc.bash`, remote script)

- `$d/tools/bin` goes on PATH **after** `$d/bin` (the wrappers) and before
  HOST's PATH. The wrapper-link loop in the remote script must see the
  shipped tools, so shipped `git` is wrapped and announced like a native one
  (`[yuppssh-proxy] git via https_proxy=...`).
- `make` is not a network tool: on PATH, not wrapped.
- Banner: one line listing what was shipped, e.g.
  `shipped: git 2.x, make 4.x (this session only)`; nothing when nothing
  was shipped.
- `##?` notes for `yuppssh-proxy-shell`: a sentence on shipping, where the
  binaries come from, and the cache dir.

### apps.tsv

No `static:git` / `static:make` rows for now (builder's note): `git` already
has a core row installed from packages, the bundles don't need git/make, and
`build.sh`'s per-name cache expects one ELF per row, which the git tarball is
not. Adding them to bundles later means teaching `build.sh` about a tree
output.

## Testing

- chezmoi-deploy: `STATIC_E2E=1 tests/static_test.sh` builds both recipes
  for x86_64 and aarch64; unit tests for any new `lib.sh`/`deps.sh` helpers
  in the existing style.
- yupps-zsh `tests/remote_test.zsh` (stubbed ssh, as today): HOST with both
  tools → no upload and today's command; HOST missing git → upload and
  `tools/bin` on PATH; no cache and no checkout → notice, shell still starts;
  shell ssh failure → cleanup ssh; unsupported arch → notice.
- End to end: the existing offline Docker-container setup (x86_64) with git
  and make removed, then the Jetson validation host (`root@172.28.0.24`,
  aarch64 QOS): `git clone https://...` through the proxy, a repo with a
  submodule, `git clone git@github.com:...` (agent forwarded by the shell's
default `-A`), `make --version`; exit
  and confirm `/tmp/yuppssh-proxy.*` is gone. That Jetson's clock has read
  1970, which breaks TLS: sync it first with `yuppssh-time` (the banner
  already warns).

## Left to the builder

- Exact versions (latest stable at build time) and sha256s for git, make,
  curl, zlib, the TLS library and the CA bundle.
- TLS library: OpenSSL 3 (`no-shared`) is the default choice; mbedTLS is
  acceptable if OpenSSL fights zig cc. Either must verify certificates.
- Whether git builds natively with zig cc or needs `STATIC_ALPINE`.
- Probe/upload connection reuse (section 4) and tar/gzip details.

## Repos touched

- chezmoi-deploy: `portable/static/{make,git}.sh`, `lib.sh`, `deps.sh`,
  `tests/static_test.sh`.
- yupps-zsh (`~/.config/zsh/plugins/yupps-zsh`; it is 7 commits behind
  origin and has two uncommitted edits to the same function. First drop the
  `az` wrapper-loop edit (replaced by the session docker login work), keep
  the `ssh -A` default on the shell's ssh and commit it on its own, then
  pull/rebase onto origin/main. The probe and upload connections need no
  `-A`.):
  `functions.d/26-functions-remote.zsh`, `share/yuppssh-proxy/rc.bash`,
  `tests/remote_test.zsh`, README.
