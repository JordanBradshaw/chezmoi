# yuppssh-proxy-shell Docker Hub cache (Zot) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `docker-proxy-on` inside `yuppssh-proxy-shell` also makes HOST's dockerd pull Docker Hub images through a persistent Zot pull-through cache on this machine.

**Architecture:** Local Zot (loopback, persistent storage) is started/reused by `yuppssh-proxy-shell`, forwarded to HOST's loopback by a second `-R` on the existing ssh connection, and added to HOST's `daemon.json` `registry-mirrors` by `docker-proxy-on`, with a persistent backup that `docker-proxy-off`/exit restores.

**Tech Stack:** zsh (local functions), bash/sh (HOST rc + wrapper), Zot v2.1.22+ (full build), python3 or jq on HOST for JSON merge.

**Spec:** `docs/superpowers/specs/2026-11-30-yuppssh-docker-cache-design.md`

**Repos:** Tasks 1–3 in `~/.config/zsh/plugins/yupps-zsh` (call it `$Y`); Task 4 in `/shared/repos/chezmoi`. Commits need the user's explicit go-ahead (global AGENTS.md); stage and ask at each commit step.

## Global Constraints

- Zot listens on `127.0.0.1` only; port `${YUPPSSH_ZOT_PORT:-5050}`.
- Zot storage: `${XDG_DATA_HOME:-$HOME/.local/share}/yuppssh/zot`; config file `…/yuppssh/zot.json`.
- Zot config: `http.compat: ["docker2s2"]`; sync registry `urls: ["https://registry-1.docker.io"]`, `onDemand: true`, `tlsVerify: true`. No `preserveDigest`.
- Zot pidfile: `${XDG_RUNTIME_DIR:-/tmp}/yuppssh-zot.pid`; Zot is left running when the shell exits.
- HOST cache port = proxy port + 1 (default 3130); mirror URL `http://127.0.0.1:<cacheport>`.
- HOST backup file: `/etc/docker/daemon.json.yuppssh-proxy`; content is the original file, or the single line `yuppssh-proxy: absent` if there was none.
- Tests override paths with `YUPPSSH_DOCKER_JSON` (default `/etc/docker/daemon.json`) and `YUPPSSH_DOCKER_DROPIN` (default `/etc/systemd/system/docker.service.d/yuppssh-proxy.conf`); backup is always `$YUPPSSH_DOCKER_JSON.yuppssh-proxy`.
- Only Docker Hub is cached; other registries keep the HTTP proxy.
- Follow existing file style: `##?` help notes, `emulate -L zsh`, `print -u2 "NAME: ..."` errors, `[yuppssh-proxy]` colored notices.

## Review Focus

1. **Session drops without running the EXIT trap** (ssh killed, HOST rebooted): the next `docker-proxy-on` must restore the original from the persistent backup before merging again, never back up the already-modified file. → Task 3 `test_docker_on_recovers_stale_backup`.
2. **Existing `daemon.json` with other keys and mirrors**: those keys and mirrors survive on, and off restores the file byte-for-byte. → Task 3 `test_docker_on_merges_and_off_restores_exactly`.
3. **dockerd restart fails after the change** (bad JSON, validate rejects): HOST is left with the original config and docker restarted. → Task 3 `test_docker_on_rolls_back_on_restart_failure`.
4. **No python3/jq on HOST** with a non-empty `daemon.json`: proxy still enabled, cache skipped with a clear message, file untouched. → Task 3 `test_docker_on_without_json_tool_skips_cache`.
5. **Zot already running from another session / port taken by something else**: reuse a live pidfile; if the port is busy and no live pid, report and continue proxy-only instead of aborting the shell. → Task 1 `test_zot_reuses_running` and `test_zot_start_failure_is_not_fatal`.

---

### Task 1: Local Zot start/reuse

**Files:**
- Modify: `$Y/functions.d/26-functions-remote.zsh` (new function next to `_zc_yuppssh_gost`, ~line 506)
- Test: `$Y/tests/remote_test.zsh` (new tests after the proxy-shell block, ~line 790)

**Interfaces:**
- Produces: `_zc_yuppssh_zot NAME` → status 0 and `$REPLY` = Zot port when Zot is (now) listening; status 1 with a `NAME: …` warning on stderr when `zot` is missing or fails to start. Never fatal to the caller.
- Produces: `_zc_yuppssh_zot_config DIR PORT` (DIR = `${XDG_DATA_HOME:-$HOME/.local/share}/yuppssh`; the test passes `/d`) → prints the Zot JSON config (storage `rootDirectory` = DIR/zot, `http.address` 127.0.0.1, `http.port` PORT, compat, sync as in Global Constraints, `log.level` `warn`, `log.output` DIR/zot.log).

- [ ] **Step 1: Write failing tests** (use `stub_cmd zot`, `XDG_DATA_HOME=$SANDBOX/data`, `XDG_RUNTIME_DIR=$SANDBOX`)
  - `test_zot_config_has_cache_settings`: output of `_zc_yuppssh_zot_config /d 5050` contains `"compat": ["docker2s2"]` (whitespace-insensitive match OK), `"onDemand": true`, `registry-1.docker.io`, `"address": "127.0.0.1"`, `"port": "5050"`, `/d/zot`.
  - `test_zot_starts_and_writes_pidfile`: zot stub logs `$*` and `exec /bin/sleep 30`; after `_zc_yuppssh_zot yuppssh-proxy-shell`: status 0, `REPLY == 5050`, log == `serve $SANDBOX/data/yuppssh/zot.json`, pidfile holds a live pid; kill it in cleanup.
  - `test_zot_reuses_running`: pre-write pidfile with pid of a running `/bin/sleep 30`; zot stub writes a marker if called; status 0, marker absent.
  - `test_zot_port_env`: `YUPPSSH_ZOT_PORT=6000` → `REPLY == 6000`, config file contains `"port": "6000"`.
  - `test_zot_missing_is_not_fatal`: no zot stub → status 1, stderr contains `zot not found` and `cache off`.
  - `test_zot_start_failure_is_not_fatal`: zot stub `exit 1` → status 1, stderr contains `zot failed`, pidfile removed.
- [ ] **Step 2:** Run `zsh -f tests/remote_test.zsh` — the new tests FAIL (function not defined).
- [ ] **Step 3:** Implement both functions. Start like `_zc_yuppssh_gost` (background `&!`, pidfile, `zselect -t 30` liveness check); write config with `>|` each start (so settings changes apply); `mkdir -p` storage dir. Reuse = `_zc_yuppssh_pid PIDFILE` succeeds. Port = `${YUPPSSH_ZOT_PORT:-5050}`, validated `<1-65535>`.
- [ ] **Step 4:** Run `zsh -f tests/remote_test.zsh` — all PASS.
- [ ] **Step 5:** Stage; ask the user before committing (`yuppssh-proxy-shell: local zot pull-through cache, started on demand and shared`).

### Task 2: Wire Zot into `yuppssh-proxy-shell`

**Files:**
- Modify: `$Y/functions.d/26-functions-remote.zsh:523-588` (notes + function)
- Modify: `$Y/share/yuppssh-proxy/rc.bash` (banner line only; on/off logic is Task 3)
- Modify: `$Y/share/yuppssh-proxy/wrap.sh` (docker note)
- Test: `$Y/tests/remote_test.zsh` (`test_proxy_shell_*`)

**Interfaces:**
- Consumes: `_zc_yuppssh_zot NAME` (Task 1).
- Produces: placeholder `@CACHE@` in rc.bash and wrap.sh, replaced by the HOST cache port (`port+1`) when Zot is up, or by empty string when it is not. rc.bash sets `_yp_cache_port=@CACHE@`; Task 3 relies on empty meaning "no cache".

- [ ] **Step 1: Write failing tests**
  - Update `test_proxy_shell_ssh_args_and_gost` expected ssh args to include `-R 127.0.0.1:3130:127.0.0.1:5050` right after the existing `-R` (stub `_zc_yuppssh_zot` to `REPLY=5050; return 0`).
  - `test_proxy_shell_without_zot_has_one_forward`: `_zc_yuppssh_zot` stub returns 1 → ssh args have exactly one `-R`; banner contains `docker cache: off`.
  - `test_proxy_shell_port_moves_cache_port`: `-p 4000` → `-R 127.0.0.1:4001:127.0.0.1:5050`.
  - `test_proxy_shell_docker_banner_mentions_cache`: with docker stub and Zot up, banner contains `docker pull: docker-proxy-on (proxy and Docker Hub cache via` and wrapper note for `docker pull` without drop-in still says `run docker-proxy-on first`.
- [ ] **Step 2:** Run tests — new/updated ones FAIL.
- [ ] **Step 3:** In `yuppssh-proxy-shell`: after gost starts, call `_zc_yuppssh_zot $0` (ignore failure); compute `cache=$(( port + 1 ))` only on success, validate it is ≤65535 else treat as no cache; substitute `@CACHE@`; add the second `-R` only with a cache. Update the `##?` notes: one sentence on the cache (Zot here, Docker Hub only, left running, `YUPPSSH_ZOT_PORT`). In rc.bash add `_yp_cache_port=@CACHE@` and the banner line `docker cache: Docker Hub via zot on @ORIGIN@ (127.0.0.1:PORT)` / `docker cache: off (no zot on @ORIGIN@)`. In wrap.sh, when the drop-in exists and the backup file exists, note `the docker daemon's proxy and Docker Hub cache (docker-proxy-off undoes them)`.
- [ ] **Step 4:** Run `bash tests/run.sh` — all files PASS (completion/help tests read notes).
- [ ] **Step 5:** Stage; ask before committing (`yuppssh-proxy-shell: forward the zot cache to the host`).

### Task 3: `docker-proxy-on/off` mirror merge, backup, rollback

**Files:**
- Modify: `$Y/share/yuppssh-proxy/rc.bash:35-60`
- Test: `$Y/tests/remote_test.zsh` (extend `stub_proxy_shell`: add `cp mv python3 jq cmp tr` to the real-tool symlink list only when present; stub `systemctl` to log args and honor `$SANDBOX/restart-fails`; stub `dockerd` for `--validate` honoring `$SANDBOX/validate-fails`; export `YUPPSSH_DOCKER_JSON=$SANDBOX/etc/daemon.json`, `YUPPSSH_DOCKER_DROPIN=$SANDBOX/etc/dropin.conf`)

**Interfaces:**
- Consumes: `_yp_cache_port` (Task 2; empty = no cache), `_yp_url`.
- Produces (bash functions in rc.bash): `docker-proxy-on`, `docker-proxy-off` (same names as today), helpers `_yp_cache_restore` (restore from backup, return 1 if none) and `_yp_cache_merge FILE URL` (prints merged JSON to stdout; status 2 = no JSON tool and FILE non-empty).

Behavior of `docker-proxy-on`:
1. If backup exists → `_yp_cache_restore` first (stale session).
2. If `_yp_cache_port` non-empty: write backup (copy, or `yuppssh-proxy: absent`), merge to a temp file, `dockerd --validate --config-file TMP` if `dockerd --help` lists `--validate`, then install it. Merge status 2 → remove backup, print `docker cache skipped: needs python3 or jq on this host`, continue proxy-only.
3. Write the drop-in (unchanged content), `daemon-reload`, restart docker. Restart failure → restore backup, remove drop-in, `daemon-reload`, restart again, return 1 with a message.
4. Merge rule: object root (empty/absent file = `{}`); `registry-mirrors` = `[URL] + existing minus URL`; all other keys unchanged.

`docker-proxy-off`: drop-in and/or backup present → remove drop-in, `_yp_cache_restore`, `daemon-reload`, one restart. Neither present → existing error message.

- [ ] **Step 1: Write failing tests** (pipe commands into `yuppssh-proxy-shell box` like `test_proxy_shell_docker_needs_docker_proxy_on`; Zot stubbed up)
  - `test_docker_on_creates_json_when_absent`: after `docker-proxy-on`, daemon.json parses with `registry-mirrors == ["http://127.0.0.1:3130"]`; backup holds `yuppssh-proxy: absent`; systemctl log has exactly one `restart docker`. After `docker-proxy-off` daemon.json and backup are gone.
  - `test_docker_on_merges_and_off_restores_exactly`: start with `{"log-driver":"local","registry-mirrors":["https://m.example"]}` (fixed formatting); after on: mirrors `["http://127.0.0.1:3130","https://m.example"]`, `log-driver` kept; after exit (no explicit off): file `cmp`-identical to the original, no backup, no drop-in.
  - `test_docker_on_recovers_stale_backup`: pre-create backup with original A and daemon.json already containing the mirror; after on, backup content == A, mirror listed once.
  - `test_docker_on_rolls_back_on_restart_failure`: `restart-fails` present for the first restart only → status non-zero, daemon.json identical to original, no backup, no drop-in, two restarts logged.
  - `test_docker_on_validate_failure_keeps_original`: `validate-fails` → original intact, no restart, error printed.
  - `test_docker_on_without_json_tool_skips_cache`: PATH without python3/jq, non-empty daemon.json → message `docker cache skipped`, daemon.json unchanged, drop-in written.
  - `test_docker_on_without_cache_is_proxy_only`: `_yp_cache_port` empty → daemon.json untouched, no backup, drop-in written.
  - Skip python3-dependent assertions with a visible note if the test machine has neither python3 nor jq (parse JSON with whichever exists).
- [ ] **Step 2:** Run tests — new ones FAIL.
- [ ] **Step 3:** Implement in rc.bash. All writes to root-owned paths via `sudo` (tee/cp/rm), temp files in `$_yp_dir`. Keep the EXIT trap, but make it call `docker-proxy-off` when drop-in **or** backup exists (not just `_yp_docker_on=1`). Update banner text for `docker-proxy-on` to say it enables proxy and cache.
- [ ] **Step 4:** Run `bash tests/run.sh` — all PASS.
- [ ] **Step 5:** Stage; ask before committing (`yuppssh-proxy-shell: docker-proxy-on adds the zot cache as a Docker Hub mirror, restored on off/exit`).

### Task 4: Install Zot via chezmoi apps

**Files:**
- Modify: `/shared/repos/chezmoi/apps/apps.tsv` (after the `gost` row, line 116)
- Test: `/shared/repos/chezmoi/tests/apps_test.sh` (after `test_gost_row`)

- [ ] **Step 1: Write failing test** `test_zot_row` — comment `# yupps-zsh yuppssh-proxy-shell: zot's full build (the minimal one has no sync).` and
  `real 'printf "%s|" "$(app zot tier)" "$(app zot portable)" "$(app zot release)" "$(app zot file)" "$(app zot assets)"'` → `desktop|-|project-zot/zot|zot*|^minimal,^debug,^zli,^zb|`
- [ ] **Step 2:** `bash tests/apps_test.sh` — FAILS.
- [ ] **Step 3:** Add row: `zot desktop - - - - - project-zot/zot zot* ^minimal,^debug,^zli,^zb - -`, aligned with neighbors.
- [ ] **Step 4:** `bash tests/apps_test.sh` and `bash tests/install_apps_test.sh` PASS. Then install for real: `scripts/install-apps.sh` restricted to zot if it supports a name filter (check its usage), else `eget project-zot/zot --asset ^minimal --asset ^debug --asset ^zli --asset ^zb --file 'zot*' --to ~/.local/bin/zot`; `zot verify` on a config from `_zc_yuppssh_zot_config` exits 0.
- [ ] **Step 5:** Stage; ask before committing (`apps: zot for yupps-zsh yuppssh-proxy-shell's docker cache`).

### Task 5: End-to-end check against the real host

Needs `jbradshaw@10.10.30.60` reachable (it was unreachable while planning) and the user's OK to restart its dockerd (restarts its containers).

- [ ] `yuppssh-proxy-shell jbradshaw@10.10.30.60`; banner shows `docker cache: Docker Hub via zot`.
- [ ] `docker-proxy-on`; `docker info | grep -A2 'Registry Mirrors'` shows `http://127.0.0.1:3130/`.
- [ ] `docker pull alpine:latest` succeeds; locally `ls ${XDG_DATA_HOME:-~/.local/share}/yuppssh/zot/library/alpine` is non-empty.
- [ ] `docker rmi alpine:latest && docker pull alpine:latest` succeeds; zot log shows no new upstream blob fetch.
- [ ] `exit`; on the host `cat /etc/docker/daemon.json` (or its absence) matches the pre-session state, `docker info` lists no mirror, no backup file left.
