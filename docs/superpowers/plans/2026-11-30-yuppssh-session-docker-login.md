# yuppssh-proxy-shell session-scoped docker login Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Docker credentials used in `yuppssh-proxy-shell` live in the session temp dir and vanish on exit.

**Architecture:** The remote bootstrap makes `$d/docker`; the docker wrapper exports `DOCKER_CONFIG` pointing there before exec'ing docker (also under `sudo`, via the existing `sudo ` alias). The existing remote trap removes `$d`.

**Tech Stack:** zsh (local function), POSIX sh / bash (remote), zsh test harness `tests/remote_test.zsh`.

**Spec:** `docs/superpowers/specs/2026-11-30-yuppssh-session-docker-login-design.md` (chezmoi worktree)

**Repo:** `/shared/repos/yupps-zsh-yuppssh-docker-cache` (branch `yuppssh-docker-cache`)

## Global Constraints

- Never write HOST's `~/.docker/config.json` during a session.
- Existing proxy/cache behavior and tests unchanged.

## Review Focus

- `sudo docker login` then `sudo docker pull`: both must use `$d/docker` (covered by the test's sudo lines).
- A user-supplied `--config DIR` should still win (docker flag overrides env); no code needed.
- Root-written files under `$d/docker` (e.g. buildx dirs) may survive `rm -rf` as the user; config.json itself sits in a user-owned dir and is removed. Accepted.

---

### Task 1: session DOCKER_CONFIG

**Files:**
- Modify: `share/yuppssh-proxy/wrap.sh` (docker case)
- Modify: `functions.d/26-functions-remote.zsh` (remote bootstrap `mkdir "$d/bin"`)
- Modify: `share/yuppssh-proxy/rc.bash` (banner line under docker)
- Test: `tests/remote_test.zsh`

- [ ] **Step 1: Failing test** `test_proxy_shell_docker_login_is_session_scoped`: stub docker as `echo "docker $* DOCKER_CONFIG=${DOCKER_CONFIG:-}"`; run `docker login r.azurecr.io`, `sudo docker pull r.azurecr.io/e/c:latest`, `echo "DIR=$_yp_dir"`, exit. Assert both lines show `DOCKER_CONFIG=$d/docker`, banner has `docker logins: this session only`, `$d` gone, `$SANDBOX/remote/.docker` absent.
- [ ] **Step 2: Run** `zsh tests/remote_test.zsh` — expect the new test FAIL.
- [ ] **Step 3: Implement**: `mkdir "$d/bin" "$d/docker"`; in wrap.sh docker case `DOCKER_CONFIG=${dir%/bin}/docker; export DOCKER_CONFIG`; banner line.
- [ ] **Step 4: Run** full `tests/` — all PASS.
- [ ] **Step 5: Commit** `yuppssh-proxy-shell: docker logins kept in the session dir, removed on exit`.
