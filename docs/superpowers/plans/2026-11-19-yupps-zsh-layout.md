# yupps-zsh Layout Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Split yupps-zsh's `conf.d/` into `zshenv.d/`, `functions.d/`, `zshrc.d/`, `zstyles.d/`, and move chezmoi's zstyles and toolchain PATH setup into the plugin.

**Architecture:** The plugin gains per-phase dirs; `yupps.plugin.zsh` sources the rc-time ones. chezmoi's `zshenv.d/10-yupps.zsh` sources the plugin's `zshenv.d/` (no-op when the plugin is absent). chezmoi deletes its `zstyles.d` repo files and `10-toolchains.zsh`, with `.chezmoiremove` cleaning deployed copies; `80-zstyles.d.zsh` stays for local overrides.

**Tech Stack:** zsh 5.9, chezmoi v2.73, bash test runners.

**Spec:** `docs/superpowers/specs/2026-11-19-yupps-zsh-layout-design.md`

Two repos:
- **P** = plugin, `~/.config/zsh/plugins/yupps-zsh` (the live clone; `main` tracks `origin/main`).
- **C** = chezmoi, `~/repos/chezmoi`.

Test commands:
- P: `bash tests/run.sh` (all), `zsh -f tests/<name>_test.zsh` (one file).
- C: `bash tests/zsh/run.sh`, `bash tests/zsh_startup_test.sh`.

## Global Constraints

- Loader rule everywhere: `*.zsh(N)` in name order, skip basenames starting with `~`.
- Plugin rc order: `functions.d` → `zshrc.d` → `zstyles.d`. `yupps.plugin.zsh` never sources `zshenv.d`.
- `YUPPS_DIR` default: `: ${YUPPS_DIR:=$ZDOTDIR/plugins/yupps-zsh}` (not exported).
- Moved files keep their numeric names; use `git mv`.
- Moved file contents change only in path-naming comments, except `10-toolchains.zsh` (XDG fallbacks plus `typeset -gU path`, Task 3).
- `.chezmoiremove` entries are exact paths, never globs, so local files survive.
- The plugin must be pushed before chezmoi's removals are applied on any machine.

## Review Focus

- **Plugin absent (fresh machine, failed clone):** `.zshenv` prints nothing and PATH is base-only. Covered by Task 5, `test_missing_yupps_keeps_zshenv_quiet`.
- **Plugin older than chezmoi (`conf.d/`, no `zshenv.d/`):** `.zshenv` is silent; toolchains return after the next pull. Covered by Task 5, `test_old_yupps_layout_keeps_zshenv_quiet`.
- **Plugin zstyles now run before `72-options` (NOMATCH still on):** sourcing must not error. Covered by Task 2, `test_zstyles_source_cleanly_with_default_options`.
- **zhelp after the split:** it must still find notes in `zshrc.d` (`_zc_gencomp`, `_zc_ssh_hosts`). Covered by Task 1, `test_default_dirs_find_zshrc_d_notes`.
- **Plugin env used without chezmoi (no XDG vars):** no empty PATH entries and no duplicates across nested shells. Covered by Task 3, `test_toolchains_without_xdg_vars`.

---

### Task 0: Prep both repos

**Files:** none edited.

- [ ] **Step 1: C — commit the uncommitted work as-is.** Run `bash tests/zsh/run.sh`; expect every file to report `0 failed`. Then:
```bash
git add home/private_dot_config/zsh/zshenv.d/00-base.zsh tests/zsh/options_env_test.zsh \
        tests/zsh/zstyles_test.zsh home/private_dot_config/zsh/zstyles.d/60-zshrinkwrap.zsh
git commit -m "zsh: default LANG to C.UTF-8; zshrinkwrap resize strategy none"
```
- [ ] **Step 2: P — park udpdrops off `main`.** Check that `git status -s` is empty, then:
```bash
git branch udpdrops 67d3de2
git reset --hard origin/main
```
Expect `git log origin/main..main` to be empty and `git branch` to list `udpdrops`.
- [ ] **Step 3: P baseline.** `bash tests/run.sh`; every file passes.

### Task 1: P — split `conf.d` into `functions.d` and `zshrc.d`; update the loader and zhelp

**Files:**
- Move: `conf.d/25-*.zsh`, `26-*.zsh`, `27-functions-help.zsh` → `functions.d/`
- Move: `conf.d/30-aliases.zsh`, `45-init-cache.zsh`, `50-completion.zsh` → `zshrc.d/`
- Modify: `yupps.plugin.zsh`, `functions.d/27-functions-help.zsh`, `bin/zc-apt` (comment), `zshrc.d/50-completion.zsh` (header comment)
- Modify tests: `tests/{aliases,completion,debug,docker,help,init_cache}_test.zsh` (`CONF=` paths and header comments)
- Create: `tests/loader_test.zsh`

**Interfaces:**
- Produces: `typeset -ga _zc_help_dirs` (replaces the scalar `_zc_help_dir`), defaulting to `(<root>/functions.d <root>/zshrc.d)`. `<root>` is `${${(%):-%x}:A:h:h}`.
- Produces: `_zc_help_index` scans `$^_zc_help_dirs/*.zsh(N)`.

- [ ] **Step 1: Write `tests/loader_test.zsh`.** Each test copies `$REPO_DIR/yupps.plugin.zsh` into `$SANDBOX/p/` and creates marker files that `print -rn -- "<label> "`.
  - `test_loads_rc_dirs_in_order`: markers `functions.d/10-a.zsh`→`f10`, `functions.d/20-b.zsh`→`f20`, `zshrc.d/10-a.zsh`→`r10`, `zstyles.d/10-a.zsh`→`s10`. Source the copy. Assert output `f10 f20 r10 s10 `.
  - `test_skips_tilde_files`: `zshrc.d/~20-off.zsh`→`off`. Assert `off` is absent.
  - `test_does_not_source_zshenv_d`: `zshenv.d/10-a.zsh`→`env`. Assert `env` is absent.
  - `test_no_conf_d_left`: `[[ ! -e $REPO_DIR/conf.d ]]`.
- [ ] **Step 2: Run it.** `zsh -f tests/loader_test.zsh` fails: there's no `zstyles.d` loop and `conf.d` still exists.
- [ ] **Step 3: Move the files.** Use `git mv` per the Files list. In the test files, rewrite `conf.d/2[567]-*` to `functions.d/` and `conf.d/{30,45,50}-*` to `zshrc.d/`, including `aliases_test.zsh` lines ~81 and ~300.
- [ ] **Step 4: Rewrite `yupps.plugin.zsh`.** Loop over `functions.d zshrc.d zstyles.d` under `${0:A:h}`, applying the loader rule. The header comment names the four dirs and says `zshenv.d` is sourced by the user's `.zshenv`. Use the variables `_yupps_d` and `_yupps_f` and unset both.
- [ ] **Step 5: Update the zhelp tests in `tests/help_test.zsh`.**
  - `load_conf` sets `_zc_help_dirs=($SANDBOX/notes)`. Tests use `$SANDBOX/notes` where they used `$_zc_help_dir`.
  - Replace `test_default_dir_is_conf_d` with `test_default_dirs_are_functions_and_zshrc_d`: after `source $CONF`, assert `"${(j: :)_zc_help_dirs}" == "$REPO_DIR/functions.d $REPO_DIR/zshrc.d"`.
  - Add `test_default_dirs_find_zshrc_d_notes`: `source $CONF; _zc_help_index`. Assert `_zc_help_notes[_zc_gencomp]`, `_zc_help_notes[_zc_ssh_hosts]` (both in `zshrc.d/50-completion.zsh`) and `_zc_help_notes[zhelp]` are set.
  - The convention scan (`test_every_conf_d_note_names_the_function_below_it`) is renamed `test_every_note_names_the_function_below_it` and loops over `$REPO_DIR/{zshenv.d,functions.d,zshrc.d,zstyles.d}/*.zsh(N)`.
- [ ] **Step 6: Implement `_zc_help_dirs` in `functions.d/27-functions-help.zsh`.** Fix the `##?` summary text and the "zhelp reads conf.d" comment.
- [ ] **Step 7: Comments.** In `bin/zc-apt`, change `conf.d/30-aliases.zsh` to `zshrc.d/30-aliases.zsh`. Replace the `50-completion.zsh` header sentence "zstyles are configuration and belong in the user's own config." with "Completion zstyles are in ../zstyles.d."
- [ ] **Step 8: Verify.** Run `bash tests/run.sh`; all pass. Then `grep -rn 'conf\.d' --exclude-dir=.git --exclude-dir=docs .` must have no hits.
- [ ] **Step 9: Commit.** `git add -A && git commit -m "Split conf.d into functions.d and zshrc.d; zhelp reads both"`

### Task 2: P — `zstyles.d` from chezmoi

**Files:**
- Create: `zstyles.d/{10-completion,15-ssh,20-display,30-git,40-fzf-tab,45-fzf-tab-previews,50-omz-plugins,60-zshrinkwrap}.zsh`, copied byte-for-byte from C `home/private_dot_config/zsh/zstyles.d/`
- Create: `tests/zstyles_test.zsh`, copied from C `tests/zsh/zstyles_test.zsh`

**Interfaces:**
- Consumes: the Task 1 loader (`zstyles.d` runs after `zshrc.d`).

- [ ] **Step 1: Adapt the test copy.**
  - Header: `REPO_DIR=${0:A:h:h}` and `source $REPO_DIR/tests/lib.zsh`.
  - `load_conf` loops `$REPO_DIR/zstyles.d/*.zsh(N)`.
  - Drop the "moved from" and chezmoi wording.
  - Add `test_zstyles_values`: inside `load_conf`, the same queries and the exact expected output as C `tests/zsh_startup_test.sh` `test_zstyles_values`, which starts `processes=ps -u $USER -o pid,%cpu,tty,cputime,cmd -w -w` and ends `matchers=4`.
  - Add `test_each_key_set_once`: run the C `test_zstyles_set_each_key_once` second-half pipeline over `$REPO_DIR/zshrc.d/50-completion.zsh $REPO_DIR/zstyles.d/*.zsh`. That's the sed with the optional `-e`, then `sort | uniq -d`. Expected output is empty.
  - Add `test_zstyles_source_cleanly_with_default_options`: `out=$(zsh -f -c 'for f in '$REPO_DIR'/zstyles.d/*.zsh; do source $f || exit 1; done' 2>&1)`. Assert the exit status is 0 and `$out` is empty.
- [ ] **Step 2: Run it.** `zsh -f tests/zstyles_test.zsh` fails: there's no `zstyles.d` yet.
- [ ] **Step 3: Copy the eight files.** In `15-ssh.zsh`, change "the yupps-zsh plugin's _zc_ssh_hosts" to "_zc_ssh_hosts (zshrc.d/50-completion.zsh)".
- [ ] **Step 4: Verify.** Run `bash tests/run.sh`; all pass. If the default-options test fails, quote the offending word in that file. That's the only allowed content change.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "Add zstyles.d: completion, fzf-tab, ssh-agent and zshrinkwrap zstyles"`

### Task 3: P — `zshenv.d/10-toolchains.zsh`

**Files:**
- Create: `zshenv.d/10-toolchains.zsh`, from C `home/private_dot_config/zsh/zshenv.d/10-toolchains.zsh`
- Create: `tests/toolchains_test.zsh`

**Interfaces:**
- Produces: a file that chezmoi's `10-yupps.zsh` sources (Task 5). It reads `XDG_DATA_HOME`, `XDG_BIN_HOME`, `PNPM_HOME`, `CARGO_HOME`, `GOPATH`, `GOBIN`, and sets `path` and `PNPM_HOME`.

- [ ] **Step 1: Write `tests/toolchains_test.zsh`.**
  - Helper `envpath ENV...`: run `env -i HOME=$HOME PATH=/usr/bin:/bin "$@" zsh -fc 'source '$REPO_DIR'/zshenv.d/10-toolchains.zsh; print -r -- "${(j.:.)path}|${PNPM_HOME-}"'`.
  - With `h=$HOME`, port the C startup tests (C `tests/zsh_startup_test.sh` lines 216-257). In each, pass `XDG_BIN_HOME=$h/.local/bin XDG_DATA_HOME=$h/.local/share`:
    - `test_bins_in_order`: mkdir `.local/share/pnpm/bin`, `.cargo/bin` and `go/bin`. Expect `$h/.local/bin:$h/.local/share/pnpm/bin:$h/.cargo/bin:$h/go/bin:/usr/bin:/bin|$h/.local/share/pnpm`.
    - `test_missing_dirs_skipped`: expect `$h/.local/bin:/usr/bin:/bin|`.
    - `test_home_overrides`: the same two cases and expectations as C `test_toolchain_home_overrides_are_used`, minus the `.zshenv` source.
    - `test_nested_shell_no_duplicates`: source the file twice in one shell. Expect `$h/.local/bin:$h/.cargo/bin:$h/go/bin:/usr/bin:/bin`.
    - `test_tuned_bin_first`: expect `$h/.local/tuned/bin:$h/.local/bin:$h/.cargo/bin:/usr/bin:/bin`.
    - `test_toolchains_without_xdg_vars`: no XDG vars passed, `.cargo/bin` present. Expect `$h/.local/bin:$h/.cargo/bin:/usr/bin:/bin|`, with no empty element.
- [ ] **Step 2: Run it.** It fails: the file doesn't exist.
- [ ] **Step 3: Create the file.** Copy it, then:
  - In the anon function, use `${XDG_DATA_HOME:-$HOME/.local/share}` for the pnpm default and `${XDG_BIN_HOME:-$HOME/.local/bin}` in the path list.
  - Add `typeset -gU path` before the function.
  - Update the header comment: it is loaded from the user's `.zshenv`, through chezmoi `zshenv.d/10-yupps.zsh`.
- [ ] **Step 4: Verify.** `bash tests/run.sh`; all pass.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "Add zshenv.d/10-toolchains: toolchain bin dirs on PATH"`

### Task 4: P — README, then push

**Files:** Modify `README.md`.

- [ ] **Step 1: README.** Add a "Layout" section listing the four dirs, what each holds, the rc order, and that `zshenv.d/` must be sourced from `.zshenv`: `for f in $YUPPS_DIR/zshenv.d/*.zsh(N); do source $f; done`.
- [ ] **Step 2: Verify.** `bash tests/run.sh` passes. `zsh -ic 'zhelp >/dev/null && zstyle -L ":fzf-tab:*" | head -1'` prints a `zstyle ':fzf-tab:*'` line and no errors.
- [ ] **Step 3: Commit.** `git commit -am "README: plugin layout"`
- [ ] **Step 4: Push.** Confirm with the user first: every machine pulls this. Then `git push origin main`.

### Task 5: C — env hook and `YUPPS_DIR` in `00-base`

**Files:**
- Modify: `home/private_dot_config/zsh/zshenv.d/00-base.zsh` (append `YUPPS_DIR` default)
- Create: `home/private_dot_config/zsh/zshenv.d/10-yupps.zsh`
- Delete: `home/private_dot_config/zsh/zshenv.d/10-toolchains.zsh`
- Create: `home/.chezmoiremove` with the line `.config/zsh/zshenv.d/10-toolchains.zsh`
- Modify: `home/private_dot_config/zsh/zshrc.d/71-custom-plugin.zsh` (override comment only)
- Tests: `tests/zsh_startup_test.sh`, `tests/zsh/options_env_test.zsh`

**Interfaces:**
- Consumes: plugin `zshenv.d/*.zsh` (Task 3).
- Produces: global `YUPPS_DIR` after `00-base`, which `71-custom-plugin.zsh` reuses.

- [ ] **Step 1: Startup tests.** In `tests/zsh_startup_test.sh`:
  - Delete the five toolchain tests (`test_toolchain_bins_on_path_in_order` … `test_tuned_bin_first_on_path_when_present`).
  - Add helper `stub_yupps_env NAME BODY`: writes `$HOME_DIR/$ZDOT/plugins/yupps-zsh/zshenv.d/NAME` with BODY.
  - Add the tests below. The expected strings are exact.
    - `test_yupps_zshenv_d_loads_after_base_before_local`: plugin `10-x.zsh` = `print -r plugin:$XDG_BIN_HOME`, plugin `~20-off.zsh` = `print -r off`, local `zshenv.d/50-local.zsh` = `print -r local`. `run_zsh ''` prints exactly `plugin:$HOME_DIR/.local/bin` then `local`.
    - `test_missing_yupps_keeps_zshenv_quiet`: no plugin dir. `run_zsh 'print -r -- "${(j.:.)path}"' 2>&1` is exactly `$HOME_DIR/.local/bin:/usr/bin:/bin`.
    - `test_old_yupps_layout_keeps_zshenv_quiet`: only `plugins/yupps-zsh/conf.d/10-a.zsh` exists. Same expectation.
    - `test_yupps_zshenv_d_from_bundle_under_zssh`: bundle plugin prints `bundle-plugin`, host plugin prints `host-plugin`. With `XDG_CONFIG_HOME=$bundle`, as in `test_zshenv_keeps_inherited_dirs_as_zssh_sets_them`, the output contains `bundle-plugin` and not `host-plugin`.
    - `test_real_yupps_toolchains_reach_path`: if `$HOME/.config/zsh/plugins/yupps-zsh/zshenv.d` doesn't exist, return 0. Otherwise copy it into the sandbox plugin and mkdir `$HOME_DIR/.cargo/bin`. `run_zsh` path is `$HOME_DIR/.local/bin:$HOME_DIR/.cargo/bin:/usr/bin:/bin`.
    - `test_moved_toolchains_file_is_removed`: write `$HOME_DIR/$ZDOT/zshenv.d/10-toolchains.zsh`, run `apply_zsh`, and assert the file is gone.
  - In `tests/zsh/options_env_test.zsh`, add `test_base_sets_yupps_dir`: `ZDOTDIR=/z; unset YUPPS_DIR; source $ZDOT/zshenv.d/00-base.zsh`, then assert `$YUPPS_DIR == /z/plugins/yupps-zsh`. A second case: with `YUPPS_DIR=/mine` preset, it stays `/mine`.
- [ ] **Step 2: Run them.** `bash tests/zsh_startup_test.sh` and `bash tests/zsh/run.sh`. The new tests fail.
- [ ] **Step 3: Implement.**
  - `00-base.zsh`: append the `YUPPS_DIR` default with a one-line comment. The plugin is found here, so its `zshenv.d` can load from `10-yupps.zsh`.
  - `10-yupps.zsh`: apply the loader rule over `"$YUPPS_DIR"/zshenv.d/*.zsh(N)` with the variable `_zc_yf`, not `_zc_f`, which the outer `.zshenv` loop owns. `unset _zc_yf`. Comment: "Environment from the yupps-zsh plugin; nothing until 71-custom-plugin.zsh has cloned it."
  - `git rm` `10-toolchains.zsh` and create `.chezmoiremove`.
  - `71-custom-plugin.zsh` comment: overrides for `YUPPS_DIR` go in an unmanaged `zshenv.d/05-local.zsh` or the environment; `YUPPS_REPO` can still go in `zshrc.d/50-local.zsh`. Keep its `: ${YUPPS_DIR:=...}` line.
- [ ] **Step 4: Verify.** Both runners report `0 failed`.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "zsh: toolchains come from yupps-zsh zshenv.d via zshenv.d/10-yupps.zsh"`

### Task 6: C — remove repo zstyles; keep `80-zstyles.d` for local files

**Files:**
- Delete: `home/private_dot_config/zsh/zstyles.d/*.zsh` (all 8), `tests/zsh/zstyles_test.zsh`
- Modify: `home/.chezmoiremove` (+8 lines `.config/zsh/zstyles.d/<name>.zsh`)
- Modify comments: `zshrc.d/80-zstyles.d.zsh` (it now only sources unmanaged local files; repo zstyles are in the plugin's `zstyles.d`), `zshrc.d/72-options.zsh` (drop "zstyles.d needs NOMATCH off…"), `tests/zsh/options_env_test.zsh:16` (drop the zstyles.d remark)
- Tests: `tests/zsh_startup_test.sh`

- [ ] **Step 1: Startup tests.**
  - Delete `test_zstyles_values` and `test_zstyles_set_each_key_once`; they moved to P in Task 2.
  - In `test_zstyles_d_loads_in_order_with_local_files`, replace `[[ -d $d ]] || fail` with `mkdir -p "$d"`.
  - In `test_repo_zshrc_d_files_have_their_roles`, drop `zstyles.d/*.zsh` from the syntax loop.
  - Add `test_repo_zstyles_moved_to_plugin`: pre-create deployed `zstyles.d/10-completion.zsh` and `zstyles.d/99-local.zsh`, then `apply_zsh`. Assert the first is gone and the second remains. Also assert `"$REPO_DIR"/home/private_dot_config/zsh/zstyles.d` doesn't exist.
- [ ] **Step 2: Run it.** `bash tests/zsh_startup_test.sh`: the new test fails.
- [ ] **Step 3: Implement.** `git rm` the files and update `.chezmoiremove` and the comments.
- [ ] **Step 4: Verify.** `bash tests/zsh_startup_test.sh` and `bash tests/zsh/run.sh` both report `0 failed`. `grep -rn 'conf\.d\|zstyles\.d/[0-9]' home tests` has no hits outside `.chezmoiremove` and this test.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "zsh: zstyles move to yupps-zsh; zstyles.d is for local overrides"`

### Task 7: Apply and verify on this machine

- [ ] **Step 1:** Run `chezmoi apply`. Then `ls ~/.config/zsh/zstyles.d ~/.config/zsh/zshenv.d` shows none of the 8 zstyles files and no `10-toolchains.zsh`.
- [ ] **Step 2:** `zsh -c 'print -l $path' | grep -c cargo/bin` prints `1`.
- [ ] **Step 3:** `zsh -ic 'zstyle -L ":completion:*" menu; zstyle -s ":zshrinkwrap:resize:x" strategy v; print $v' 2>&1` shows `menu yes` and `none`, with no errors.
- [ ] **Step 4:** Ask the user whether to rebuild the zssh bundle now (`~/repos/chezmoi-deploy/portable/build.sh`). Don't run it unasked.
