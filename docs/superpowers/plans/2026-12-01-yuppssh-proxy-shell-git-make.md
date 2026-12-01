# yuppssh-proxy-shell standalone git and make Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `yuppssh-proxy-shell HOST` uploads static `git` (with https) and `make` into its session temp dir when HOST lacks them, so they work for that session and vanish on exit.

**Architecture:** chezmoi-deploy gains `portable/static/make.sh` (one static ELF) and `portable/static/git.sh` (a gzipped tar of a relocatable install tree), built with zig cc against new static zlib/OpenSSL/libcurl in `deps.sh`. yupps-zsh's `yuppssh-proxy-shell` probes HOST (arch, missing tools, exec on `/tmp`, tar/gzip), gets the artifacts from a local cache (building them with a chezmoi-deploy checkout when missing), uploads them into a fresh session dir, and then starts the existing shell in that dir with `tools/bin` on PATH.

**Tech Stack:** bash, zsh, zig cc (musl), docker builder image, GNU make, git, OpenSSL 3, curl, zlib.

**Spec:** `docs/superpowers/specs/2026-12-01-yuppssh-proxy-shell-git-make-design.md` (chezmoi repo, commit b3c091c).

**Repos:** chezmoi-deploy = `~/repos/personal/chezmoi-deploy`; yupps-zsh = `~/.config/zsh/plugins/yupps-zsh`. Run chezmoi-deploy tests with `bash tests/static_test.sh`, yupps-zsh tests with `zsh tests/remote_test.zsh` (each from its repo root).

## Global Constraints

- Nothing is written on HOST outside the session dir `mktemp -d /tmp/yuppssh-proxy.XXXXXX`, which the existing `trap 'rm -rf "$d"' EXIT HUP INT TERM` removes.
- Shipping is never fatal: any failure prints one `yuppssh-proxy-shell: not shipping …: REASON` line to stderr and the shell starts as today.
- HOST with both a git that can do https and make: no upload; the shell's ssh command is exactly today's.
- HOST's own tools are never replaced on disk; a git without `git-remote-https` is only shadowed on PATH for the session.
- Sources pinned by version and sha256 (`static_fetch`), latest stable at build time; git built `NO_PERL NO_PYTHON NO_TCLTK NO_GETTEXT NO_EXPAT`, no PCRE, `RUNTIME_PREFIX=YesPlease`, `SKIP_DASHED_BUILT_INS=YesPlease`; curl HTTP/HTTPS only (no libpsl, nghttp2, brotli, zstd, idn, ldap).
- TLS: OpenSSL 3 `no-shared`; mbedTLS only if OpenSSL won't build with zig cc. Certificates are always verified.
- Arches: those `static_target` supports (x86_64, aarch64, armv7l).
- No `apps.tsv` rows for git or make.
- Probe and upload ssh calls use the user's normal ssh config (they may reuse a ControlMaster; they carry no `-R`) and no `-A`; the shell's ssh keeps `-A -t -o ControlPath=none -o ExitOnForwardFailure=yes`.

## Review Focus

1. HOST has git but built without curl (typical Yocto): shipped git must win on PATH and `git clone https://…` must work — test in Task 4 (`test_proxy_shell_shadows_git_without_https`).
2. HOST without any CA bundle: shipped git must still verify TLS using the bundled `cacert.pem` — e2e in Task 2 runs in bare `debian:12`, which has no ca-certificates.
3. The shipped git unpacked at an arbitrary path must find `git-remote-https`, `git-submodule` and templates (RUNTIME_PREFIX) — e2e in Task 2 unpacks to `/t/git` and runs `ls-remote https://`, `init`, `submodule -h`.
4. `sudo git …` in the shell must still use the shipped git (the wrapper's `exec "$tool"` after stripping `bin/` from PATH) — test in Task 4 (`test_proxy_shell_ships_missing_tools`, `sudo git --version` line).
5. Upload fails midway (ssh error): the shell must still start, and no half dir may be reused — test in Task 4 (`test_proxy_shell_upload_fails_still_starts`).

---

### Task 0: Bring yupps-zsh up to date

**Files:**
- Modify: `functions.d/26-functions-remote.zsh` (working-tree edits only)
- Test: `tests/remote_test.zsh`

- [ ] **Step 1:** In yupps-zsh, revert only the `az` change (`for t in apt apt-get git curl wget pip pip3 podman docker az; do` → without ` az`); keep the `command ssh -A -t …` change. `git diff` must show only the `-A` line.
- [ ] **Step 2:** Update `test_proxy_shell_ssh_args_and_gost`'s expected ssh.log to start with `-A -t -o ControlPath=none`, plus any other proxy-shell assertion on ssh.log that the `-A` changes; update the `##?` notes of `yuppssh-proxy-shell` with one sentence: the shell forwards your ssh agent (`-A`) so git over ssh can use your keys.
- [ ] **Step 3:** `git stash && git pull --rebase && git stash pop`; resolve conflicts if any (origin rewrote the same function for zot/docker login: keep origin's code plus `-A`).
- [ ] **Step 4:** Run `zsh tests/remote_test.zsh`. Expected: all pass.
- [ ] **Step 5:** Commit `yuppssh-proxy-shell: forward the ssh agent (-A) so git over ssh uses your keys`.

### Task 1: Static make recipe (chezmoi-deploy)

**Files:**
- Create: `portable/static/make.sh` (executable)
- Modify: `tests/static_test.sh`

**Interfaces:**
- Produces: `portable/static/make.sh ARCH OUT` → static ELF `make` at OUT (standard `static_run` contract).

- [ ] **Step 1: Failing tests.** In `test_recipes_pin_sources`, add `make` to the list of required recipes (`git` is added in Task 2). Add `e2e_check x86_64 linux/amd64 make --version` to `test_e2e_x86_64`, `e2e_check aarch64 linux/arm64 make --version` to `test_e2e_aarch64`, `e2e_check armv7l linux/arm/v7 make --version` to `test_e2e_armv7l`, and to `test_e2e_x86_64` a functional run: `docker run --rm -v "$E2E_OUT/x86_64:/t:ro" debian:12 sh -c 'cd /tmp && printf "all:\n\t@echo built\n" >Makefile && /t/make'` whose output must be `built`.
- [ ] **Step 2:** `bash tests/static_test.sh` → FAIL `missing recipe make`.
- [ ] **Step 3:** Write `make.sh` in the style of `socat.sh`: `MAKE_VERSION`/`MAKE_SHA256` (GNU make from `https://ftp.gnu.org/gnu/make/make-$MAKE_VERSION.tar.gz`), `./configure --host="$TARGET" --without-guile --disable-nls CFLAGS="-O2 -fno-sanitize=undefined" LDFLAGS="-static -s"`, build, copy `make` to `$OUT_FILE`. Header: one line on what is left out.
- [ ] **Step 4:** `bash tests/static_test.sh` → all pass; `STATIC_E2E=1 bash tests/static_test.sh` → make e2e checks pass for x86_64 (aarch64/armv7l skip without qemu binfmt).
- [ ] **Step 5:** Commit `static: make (GNU make, static musl) for yuppssh-proxy-shell`.

### Task 2: Static git recipe with https (chezmoi-deploy)

**Files:**
- Modify: `portable/static/lib.sh` (pins, fetch helpers, `static_run` env list)
- Modify: `portable/static/deps.sh` (`build_zlib`, `build_openssl`, `build_curl`)
- Create: `portable/static/git.sh` (executable)
- Modify: `tests/static_test.sh`

**Interfaces:**
- Produces: `portable/static/git.sh ARCH OUT` → OUT is a **gzipped tar** whose members are relative paths:
  - `bin/git` (static ELF)
  - `libexec/git-core/git-remote-http` (static ELF), `git-remote-https` (symlink to it), shell-script commands (`git-submodule`, `git-sh-setup`, …), no dashed builtins
  - `share/git-core/templates/…`
  - `share/yuppssh/cacert.pem` (Mozilla bundle from `https://curl.se/ca/cacert-<DATE>.pem`, pinned by sha256)
- Produces (lib.sh): `ZLIB_VERSION ZLIB_SHA256 OPENSSL_VERSION OPENSSL_SHA256 CURL_VERSION CURL_SHA256`, `static_fetch_zlib`, `static_fetch_openssl`, `static_fetch_curl`; `static_run` exports `ZLIB_VERSION OPENSSL_VERSION CURL_VERSION` to recipes like `NCURSES_VERSION`.
- Produces (deps.sh): `build_zlib`, `build_openssl`, `build_curl` (curl needs the other two first), all into `$PREFIX`, static only.

- [ ] **Step 1: Failing tests.**
  - `test_recipes_pin_sources`: `git` in the required list.
  - `test_git_recipe_rejects_unknown_arch`: `git.sh riscv64 OUT` fails with `no static build for riscv64`.
  - `e2e_git ARCH PLATFORM`: build `git.sh` to `$E2E_OUT/ARCH/git.tar.gz` if missing; unpack into `$E2E_OUT/ARCH/git/`; fail if `bin/git` or `libexec/git-core/git-remote-http` has an `INTERP` header or `git-remote-https` is missing; then in bare `debian:12` (no ca-certificates) run with `-v "$E2E_OUT/ARCH/git:/t/git:ro"`:
    - `/t/git/bin/git --version` → matches `^git version `
    - `cd /tmp && /t/git/bin/git init -q r && test -f r/.git/HEAD && /t/git/bin/git -C r submodule -h` → exits 129 with `usage: git submodule` in the output (proves exec-path scripts are found)
    - x86_64 only, needs network: `GIT_SSL_CAINFO=/t/git/share/yuppssh/cacert.pem /t/git/bin/git ls-remote https://github.com/git/git HEAD` → output matches `[0-9a-f]{40}\s+HEAD`
    - x86_64 only: same `ls-remote` with `GIT_SSL_CAINFO=/dev/null` must fail (verification is on)
  - Call `e2e_git` from `test_e2e_x86_64`, `test_e2e_aarch64` (`--version` and `submodule -h` only), `test_e2e_armv7l` (same).
- [ ] **Step 2:** `bash tests/static_test.sh` → FAIL `missing recipe git`.
- [ ] **Step 3:** lib.sh pins and fetch helpers (zlib from zlib.net, OpenSSL 3 LTS from github.com/openssl/openssl releases, curl from curl.se); add the three versions to `static_run`'s `env` array.
- [ ] **Step 4:** deps.sh: `build_zlib` (`./configure --static --prefix=$PREFIX`, `CC` from env); `build_openssl` (`./Configure linux-generic64`/`linux-aarch64`/`linux-armv4` per `$TARGET`, `no-shared no-tests no-docs no-module`, `--prefix=$PREFIX --libdir=lib`, `make install_sw`); `build_curl` (`--with-openssl=$PREFIX --with-zlib=$PREFIX --disable-shared --enable-static --without-libpsl --without-nghttp2 --without-brotli --without-zstd --without-libidn2 --disable-ldap --disable-ldaps --disable-ftp … --enable-http --without-ca-bundle --without-ca-path`). Same `quiet` and log-line conventions as `build_ncurses`.
- [ ] **Step 5:** git.sh: fetch git (`https://mirrors.edge.kernel.org/pub/software/scm/git/git-$GIT_VERSION.tar.xz`), zlib, OpenSSL, curl and cacert; in `static_run`: source `$DEPS`, build the three deps, then `make` git with `prefix=/ gitexecdir=libexec/git-core template_dir=share/git-core/templates RUNTIME_PREFIX=YesPlease SKIP_DASHED_BUILT_INS=YesPlease INSTALL_SYMLINKS=YesPlease NO_PERL NO_PYTHON NO_TCLTK NO_GETTEXT NO_EXPAT NO_INSTALL_HARDLINKS=YesPlease uname_S=Linux CURL_CONFIG=$PREFIX/bin/curl-config` plus `LDFLAGS="-static -s"` and `CFLAGS="-O2 -fno-sanitize=undefined"`, `make install DESTDIR=$work/tree`; drop `share/man`, `share/perl5`, `share/gitweb`, `share/git-gui`, `share/gitk`, `bin/git-*` except `bin/git` (cvs/shell/upload-pack/receive-pack links are fine to drop), copy cacert to `share/yuppssh/cacert.pem`; check `bin/git` and `libexec/git-core/git-remote-http` are static (`readelf -lW | grep -q INTERP` → exit 1) and `elf` arch matches; `tar -C tree -czf "$OUT_FILE" .`. Header comment: OUT is a tar.gz tree, not an ELF (STATIC_RUNNER's static check passes it because readelf fails on non-ELF; the recipe does its own check). If zig cc can't build OpenSSL or git, switch the recipe to `STATIC_ALPINE=1` with `STATIC_APK` for the build tools — your call, note it in the header.
- [ ] **Step 6:** `bash tests/static_test.sh` → all pass; `STATIC_E2E=1 bash tests/static_test.sh` → git and make checks pass for x86_64. For aarch64 without qemu binfmt locally, run once with `docker run --privileged --rm tonistiigi/binfmt --install arm64` (not persistent across reboot; matches this desktop's setup) and rerun the aarch64 e2e.
- [ ] **Step 7:** Commit `static: git with https (static zlib, OpenSSL, curl; relocatable tree) for yuppssh-proxy-shell`.

### Task 3: Local tool cache and builds (yupps-zsh)

**Files:**
- Modify: `functions.d/26-functions-remote.zsh`
- Test: `tests/remote_test.zsh`

**Interfaces:**
- Produces: `_zc_yuppssh_deploy` → `$REPLY` = a chezmoi-deploy dir containing `portable/static/make.sh`, tried in order: `$ZSSH_DEPLOY`, `$(dirname <git root of $(chezmoi source-path)>)/chezmoi-deploy`, `${XDG_DATA_HOME:-$HOME/.local/share}/chezmoi-deploy`; status 1 if none.
- Produces: `_zc_yuppssh_tool NAME ARCH` (NAME ∈ `make git`) → `$REPLY` = path of the cached artifact `${YUPPSSH_TOOLS_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/yuppssh/tools}/ARCH/make` or `…/ARCH/git.tar.gz`; builds it with `$deploy/portable/static/NAME.sh ARCH TMP && mv TMP FINAL` when missing, printing `yuppssh-proxy-shell: building NAME for ARCH with DEPLOY (the first build takes minutes)` to stderr. On failure: status 1 and `$REPLY` = a reason, one of `no chezmoi-deploy checkout (set ZSSH_DEPLOY)`, `no static build for ARCH`, `the NAME build failed`. Never leaves a partial artifact.

- [ ] **Step 1: Failing tests** (stub `NAME.sh` recipes in `$SANDBOX/deploy/portable/static/`, `ZSSH_DEPLOY=$SANDBOX/deploy`, `YUPPSSH_TOOLS_CACHE=$SANDBOX/cache`):
  - `test_tool_uses_cache`: cache has `aarch64/make`; recipe stub would append to a log; `_zc_yuppssh_tool make aarch64` → status 0, `REPLY == $SANDBOX/cache/aarch64/make`, recipe log empty.
  - `test_tool_builds_when_missing`: recipe stub writes `fake` to `$2` and logs `$*`; → status 0, artifact exists, log == `aarch64 <some tmp path>`, stderr matches `building make for aarch64`.
  - `test_tool_git_is_tarball`: `_zc_yuppssh_tool git x86_64` → `REPLY` ends in `/x86_64/git.tar.gz`.
  - `test_tool_build_fails_leaves_nothing`: recipe exits 1 after writing `$2` → status 1, `REPLY == 'the make build failed'`, no file under `$SANDBOX/cache/aarch64/`.
  - `test_tool_unsupported_arch`: recipe prints `no static build for mips` and exits 1 → `REPLY == 'no static build for mips'`.
  - `test_tool_no_deploy`: `ZSSH_DEPLOY` unset, `XDG_DATA_HOME=$SANDBOX/none`, no `chezmoi` on PATH → status 1, `REPLY == 'no chezmoi-deploy checkout (set ZSSH_DEPLOY)'`.
- [ ] **Step 2:** `zsh tests/remote_test.zsh` → the new tests FAIL (functions not defined).
- [ ] **Step 3:** Implement both functions with `##?` notes in the file's style (`emulate -L zsh`, `zf_*` builtins, `REPLY`).
- [ ] **Step 4:** `zsh tests/remote_test.zsh` → all pass.
- [ ] **Step 5:** Commit `yuppssh-proxy-shell: local cache of static git and make, built with chezmoi-deploy`.

### Task 4: Probe, upload and the shell (yupps-zsh)

**Files:**
- Modify: `functions.d/26-functions-remote.zsh` (`yuppssh-proxy-shell`, new `_zc_yuppssh_ship`)
- Modify: `share/yuppssh-proxy/rc.bash`
- Modify: `tests/remote_test.zsh`, `README.md`

**Interfaces:**
- Consumes: `_zc_yuppssh_tool NAME ARCH` (Task 3).
- Produces: `_zc_yuppssh_ship HOST SSH_OPTS...` → `$REPLY` = the session dir it created on HOST with `tools/` unpacked, empty when nothing was shipped; `$reply` = shipped names in order (`git make`); also sets `_zc_yuppssh_shadow=1` when git shadows HOST's. Prints the not-shipping line itself. Always status 0.
- Probe: one `command ssh SSH_OPTS HOST 'sh -c …'` printing lines `arch ARCH`, `missing NAME…`, `shadow git` (HOST git lacks `$(git --exec-path)/git-remote-https`), `exec yes|no` (a `#!/bin/sh` script written to a `mktemp /tmp/yuppssh-exec.XXXXXX` file, chmod 700, run, removed), `tar yes|no`, `gzip yes|no`.
- Upload: local staging dir with `tools/bin/make` and the unpacked git tree under `tools/`; `tar -C STAGE -c[z]f - tools | command ssh SSH_OPTS HOST 'sh -c "d=$(mktemp -d /tmp/yuppssh-proxy.XXXXXX) && tar -x[z]f - -C \"$d\" && echo \"$d\" || { rm -rf \"$d\"; exit 1; }"'`; REPLY = the echoed dir. On failure the remote side has already removed its dir; REPLY empty and the not-shipping line says `the upload failed`. The local staging dir is always removed.
- Remote shell script: starts with `d=DIR` (quoted) when shipped, else `d=$(mktemp -d …)` as today; when `$d/tools/bin` exists, `PATH="$d/tools/bin:$PATH"; export PATH` **before** the wrapper-link loop, so shipped git is linked and wrapped.
- rc.bash: `PATH=$_yp_dir/bin:$_yp_dir/tools/bin:$PATH` when `tools/bin` exists (after sourcing ~/.bashrc, as today for `bin`); when `$_yp_dir/tools/bin/git` exists and `GIT_SSL_CAINFO` is unset, export it as the first existing of `/etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/cert.pem`, else `$_yp_dir/tools/share/yuppssh/cacert.pem`; banner line from `@SHIPPED@`: `shipped: git, make (this session only)`, with `git (this host's has no https)` when shadowing; no line when empty.
- Shell start failure: when a dir was shipped and the shell's ssh exits 255 (ssh itself failed, so the remote trap never ran), run one best-effort `command ssh SSH_OPTS HOST rm -rf DIR`.
- Not-shipping lines (stderr, exact): `yuppssh-proxy-shell: not shipping NAMES: /tmp on HOST is noexec`, `…: HOST has no tar`, `…: REASON` from `_zc_yuppssh_tool`, `…: the upload failed`.

- [ ] **Step 1: Test scaffolding.** In `stub_proxy_shell`: the ssh stub also appends each call's args to `$SANDBOX/ssh-all.log` and passes stdin to the remote command; add `make` to the host tool stubs; make the `git` stub answer `--exec-path` with `$SANDBOX/remote/git-core`, created containing an executable `git-remote-https`; link `uname tar gzip` into `$STUB_BIN`; set `YUPPSSH_TOOLS_CACHE=$SANDBOX/cache` and `ZSSH_DEPLOY=$SANDBOX/no-deploy`. Existing tests must still pass unchanged (HOST has both → no upload; ssh.log holds the shell's args, the last call).
- [ ] **Step 2: Failing tests.**
  - `test_proxy_shell_ships_missing_tools`: remove `$STUB_BIN/git` and `$STUB_BIN/make`; override `_zc_yuppssh_tool` to write fakes (a `make` script printing `fake make`, a `git.tar.gz` with `bin/git` printing `fake git $*`) and set REPLY; pipe `make`, `git --version`, `sudo git --version`, `echo "CA=$GIT_SSL_CAINFO"`, `echo "DIR=$_yp_dir"`, `exit` into `yuppssh-proxy-shell box`. Expect: `shipped: git, make (this session only)`; `fake make`; `[yuppssh-proxy] git via https_proxy=` then `fake git --version`; `sudo git` prints `fake git --version`; CA is the sandbox's tools `share/yuppssh/cacert.pem` (no system bundle in the sandbox) — skip that assertion if the test machine has `/etc/ssl/certs/ca-certificates.crt`, then expect that path instead; DIR is gone after exit; ssh-all.log has 3 lines, none of the first two contain `-R` or `-A`.
  - `test_proxy_shell_host_has_both_no_upload`: defaults → ssh-all.log has 2 lines (probe, shell); no `shipped:` line; ssh.log equals today's command.
  - `test_proxy_shell_shadows_git_without_https`: git stub's exec-path dir has no `git-remote-https`; HOST make kept → only git shipped; banner `shipped: git (this host's has no https) (this session only)`; `git --version` prints `fake git --version`.
  - `test_proxy_shell_noexec_tmp_ships_nothing`: replace `$STUB_BIN/chmod` with a stub that exits 0 without doing anything for mode `700` (the probe's exec-test mode) and otherwise runs `/bin/chmod "$@"`, so the probe's test script can't run → stderr `yuppssh-proxy-shell: not shipping git, make: /tmp on box is noexec` (git and make removed from the stubs so both are missing), shell still starts, no upload call in ssh-all.log.
  - `test_proxy_shell_build_fails_still_starts`: `_zc_yuppssh_tool` returns 1 with `REPLY='the make build failed'` → that line on stderr, shell starts, no `shipped:` line.
  - `test_proxy_shell_upload_fails_still_starts`: `tar` stub on the remote side exits 1 for `-x…` → `…: the upload failed`, shell starts in a fresh `mktemp` dir, no `/tmp/yuppssh-proxy.*` left after exit from either call.
  - `test_proxy_shell_shell_fails_removes_shipped_dir`: shipping as in the first test, then the shell's ssh call (third) exits 255 without running its command (ssh stub: exit 255 when its args contain `-R` and `$SANDBOX/shell-fails` exists) → a fourth ssh call runs `rm -rf` on the shipped dir, and that dir is gone.
- [ ] **Step 3:** `zsh tests/remote_test.zsh` → new tests FAIL.
- [ ] **Step 4:** Implement `_zc_yuppssh_ship` and wire it into `yuppssh-proxy-shell` after gost/zot setup and before the shell's ssh (pass `-i KEY` and SSH_ARGS through to probe and upload); add `@SHIPPED@` substitution; update rc.bash; update the `##?` notes (two sentences: missing git/make — or a git without https — are shipped into the session dir from `~/.cache/yuppssh/tools/ARCH`, built once with chezmoi-deploy; nothing stays on HOST) and the README entry.
- [ ] **Step 5:** `zsh tests/remote_test.zsh` → all pass; `zsh tests/completion_test.zsh` → all pass.
- [ ] **Step 6:** Commit `yuppssh-proxy-shell: ship static git and make when HOST lacks them, for the session only`.

### Task 5: End-to-end check (with the user)

No code. Push nothing until the user has seen these.

- [ ] **Step 1:** Offline x86_64 container (the existing setup used for proxy-shell tests: a container with sshd and no network route), with git and make removed. `yuppssh-proxy-shell root@CONTAINER`: banner lists shipped git and make; `git clone https://github.com/git/git --depth 1`; `git clone --recurse-submodules --depth 1 https://github.com/<small repo with a submodule>`; `make --version`; `exit`; `ls /tmp/yuppssh-proxy.*` on the container → none.
- [ ] **Step 2:** Jetson `root@172.28.0.24` (aarch64 QOS; was unreachable 2026-12-01, so ask the user to bring it up). Run `yuppssh-time root@172.28.0.24` first if the banner warns about the clock. Same checks as Step 1 plus `git clone git@github.com:JordanBradshaw/chezmoi.git` (agent forwarded by `-A`), and report whether `/tmp` was exec-capable.
- [ ] **Step 3:** Report results; on the user's go-ahead push chezmoi-deploy and yupps-zsh.
