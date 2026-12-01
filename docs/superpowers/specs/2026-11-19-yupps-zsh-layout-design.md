# yupps-zsh layout: per-phase dirs, zstyles and toolchains in the plugin

## Intent

Clean up chezmoi's zsh tree and make load order obvious from directory
names. yupps-zsh's flat `conf.d/` becomes one directory per startup phase
(`zshenv.d/`, `functions.d/`, `zshrc.d/`, `zstyles.d/`), and the zstyles and
toolchain PATH setup move from chezmoi into the plugin.

This reverses part of the 2026-10-24 split
(`docs/superpowers/specs/2026-10-24-yupps-zsh-split-design.md`), whose rule
kept preferences and anything tied to `.zsh_plugins.txt` in chezmoi. That rule
is dropped for zstyles: all of `zstyles.d/` moves, including the fzf-tab,
oh-my-zsh ssh-agent and zshrinkwrap ones. Options (`72-options`), env
(`73-env`), tools (`75-tools`) and keybindings (`76-keybindings`) stay in
chezmoi; they are out of scope.

## Goals

- yupps-zsh has `zshenv.d/`, `functions.d/`, `zshrc.d/`, `zstyles.d/`; no
  `conf.d/`.
- Every repo zstyle that chezmoi sources from `zstyles.d/` today comes from the
  plugin instead, with identical resulting values.
- `10-toolchains.zsh` lives in the plugin and still applies to every zsh
  (login, interactive, `zsh -c`, scripts), as it does now.
- Nothing breaks when the plugin isn't present: first run before the clone,
  machines where the clone failed, zssh bundles, containers.

## Non-goals

- No changes to the contents of moved files beyond comments that name paths,
  with one exception: the plugin's `zshenv.d/10-toolchains.zsh` falls back to
  `$HOME/.local/share` / `$HOME/.local/bin` when `XDG_DATA_HOME` /
  `XDG_BIN_HOME` are unset and declares `typeset -gU path`, so it works in
  environments without chezmoi's `00-base`.
- No changes to `00-early.zsh`: `:antidote:*` and `:omz:update` zstyles must
  exist before `antidote load`, which runs before the plugin.
- `00-base.zsh` (XDG, locale, HISTFILE, compdump, base PATH, `typeset -gU`)
  and `90-secrets.zsh` stay in chezmoi: the plugin is found through
  `XDG_CONFIG_HOME` -> `ZDOTDIR` -> `YUPPS_DIR`, and secrets are
  chezmoi-decrypted.
- No change to how the plugin is cloned/updated (`71-custom-plugin.zsh`) or
  bundled (chezmoi-deploy `portable/build.sh`; `copy_yupps` copies the whole
  tree minus `.git`, tests and CI, so it needs no change).

## Anti-goals

- A shell that fails or prints errors because the plugin is missing or older
  than chezmoi.
- Env setup that only reaches interactive shells.
- Any zstyle value changing as a side effect of the move.

## Approaches considered (env side)

- **A (picked):** plugin `zshenv.d/`, sourced from chezmoi's zshenv phase
  after `00-base`. Soft dependency: an absent plugin matches no files.
- B: all env stays in chezmoi, plugin is rc-only. Most stable, but no env
  cleanup.
- C: plugin env files sourced from `71-custom-plugin.zsh`. Rejected: env would
  only reach interactive shells.

## Design

### yupps-zsh (`~/.config/zsh/plugins/yupps-zsh`, repo JordanBradshaw/yupps-zsh)

```
yupps-zsh/
├── yupps.plugin.zsh   sources functions.d, zshrc.d, zstyles.d (in that order)
├── zshenv.d/          10-toolchains.zsh  (not sourced by yupps.plugin.zsh)
├── functions.d/       25-functions*.zsh, 26-functions-*.zsh, 27-functions-help.zsh
├── zshrc.d/           30-aliases.zsh, 45-init-cache.zsh, 50-completion.zsh
├── zstyles.d/         10-completion, 15-ssh, 20-display, 30-git, 40-fzf-tab,
│                      45-fzf-tab-previews, 50-omz-plugins, 60-zshrinkwrap
├── bin/ themes/ tests/ docs/ (unchanged)
```

- Files move with `git mv` so history follows; names keep their numbers.
- `yupps.plugin.zsh`: for each of `functions.d zshrc.d zstyles.d`, source
  `*.zsh(N)` in name order, skipping names starting with `~` (the current
  rule). It does not source `zshenv.d/`.
- `zstyles.d/` runs after `zshrc.d/` so `15-ssh.zsh` finds `_zc_ssh_hosts`
  (defined in `zshrc.d/50-completion.zsh`).
- `27-functions-help.zsh` (`zhelp`) reads notes from `$_zc_help_dir`, today
  its own dir (`conf.d`). After the move that is `functions.d/`, but
  `zshrc.d/` files carry `##?` notes too (`_zc_ssh_hosts`, `_zc_gencomp` in
  50-completion). zhelp must read `functions.d/` and `zshrc.d/` so it finds
  the same notes it does today.
- Comments that say `conf.d` are updated (`yupps.plugin.zsh`, `zc-apt`,
  `27-functions-help.zsh`, the tests). `50-completion.zsh`'s header line
  "zstyles are configuration and belong in the user's own config" is
  replaced by a pointer to `zstyles.d/`. README is updated for the layout.
- Load order consequence: zstyles now run at chezmoi `zshrc.d/71`, before
  `72-options` sets NOMATCH off. Known `#` uses (`$#reply`, `$#PREFIX`) are
  not globs. Verify by sourcing every `zstyles.d` file under default zsh
  options with no errors; fix quoting in the file if one fails.
- zstyles still run after oh-my-zsh's `lib/completion.zsh` (loaded at
  `70-antidote`), so they keep overriding it. fzf-tab reads zstyles at
  completion time; ssh-agent is deferred; zshrinkwrap reads strategy on
  resize; so 71 vs 80 doesn't change behaviour.

### chezmoi

- `home/private_dot_config/zsh/zstyles.d/*.zsh`: all eight removed from the
  repo (including the uncommitted `60-zshrinkwrap.zsh`, which moves to the
  plugin).
- `zshrc.d/80-zstyles.d.zsh` stays and still sources
  `$ZDOTDIR/zstyles.d/*.zsh`, now only unmanaged local override files
  (`99-local.zsh` style). Its comment says so. It runs after the plugin, so
  local files override plugin zstyles.
- chezmoi must delete the deployed copies of the removed files from
  `~/.config/zsh/zstyles.d/`, otherwise they keep loading at 80 and shadow the
  plugin. Add them to `home/.chezmoiremove` (exact names, not a glob, so local
  files survive).
- `zshenv.d/10-toolchains.zsh` is replaced by `zshenv.d/10-yupps.zsh`: it
  sources `$YUPPS_DIR/zshenv.d/*.zsh(N)` in name order, skipping `~` names.
  Keeping the hook as a `zshenv.d` file at position 10 keeps the toolchain
  PATH at the same point in the order (after `00-base`, before local `50-*`
  and `90-secrets`) and leaves the `modify_dot_zshenv` block and its
  migration tests untouched. `10-toolchains.zsh` gets a `.chezmoiremove`
  entry.
- `YUPPS_DIR`'s default moves from `71-custom-plugin.zsh` to `00-base.zsh`:
  `: ${YUPPS_DIR:=$ZDOTDIR/plugins/yupps-zsh}` (not exported, same as now).
  `71-custom-plugin.zsh` keeps `: ${YUPPS_DIR:=...}` as a no-op fallback so it
  still works when sourced alone in tests. The hook runs at zshenv 10, so a
  `YUPPS_DIR` set in `zshrc.d/50-local.zsh` (what the 71 comment suggests
  today) would reach the rc side but not the env side. Overrides move to an
  unmanaged `zshenv.d/05-local.zsh` (or the environment); the 71 comment is
  updated to say so. `YUPPS_REPO` can stay in `zshrc.d` (only 71 uses it).
  No machine sets `YUPPS_DIR` or `YUPPS_REPO` today, so no migration is
  needed.
- zssh: `ZDOTDIR` points into the bundle and the bundle carries the plugin at
  `zsh/plugins/yupps-zsh`, so `10-yupps.zsh` finds the bundled
  `zshenv.d/`.

### Tests

yupps-zsh (`tests/`, run by `tests/run.sh`; the repo has no CI workflow and
adding one is out of scope, so the local run is the gate before pushing):
- Path updates in every test that sources `conf.d/...`.
- `help_test.zsh`: `_zc_help_dir` expectation and the "every `##?` block sits
  above a function" scan cover the new dirs.
- New `zstyles_test.zsh`: moved from chezmoi `tests/zsh/zstyles_test.zsh`
  (with the uncommitted zshrinkwrap test), `load_conf` sourcing the plugin's
  `zstyles.d`. Uses chezmoi's `tests/zsh/lib.zsh` helpers (`stub_cmd`,
  `stub_echo`, ...); the plugin's own `tests/lib.zsh` must have what it needs.
- The checks from chezmoi's `test_zstyles_values` and
  `test_zstyles_set_each_key_once` move here; once-per-key covers
  `zstyles.d/*.zsh` plus `zshrc.d/50-completion.zsh`.
- A test that every `zstyles.d` file sources cleanly under default options
  (NOMATCH on).
- New toolchain tests: the PATH-order, skip-missing, overrides, nested-shell
  and tuned-bin cases from chezmoi `tests/zsh_startup_test.sh` (lines
  ~216-257), against `zshenv.d/10-toolchains.zsh` with `XDG_BIN_HOME` set
  and `typeset -gU path`.
- A test for the loader: `functions.d`, `zshrc.d`, `zstyles.d` order, `~`
  skip, `zshenv.d` not sourced.

chezmoi:
- `tests/zsh/zstyles_test.zsh` removed (moved).
- `tests/zsh_startup_test.sh`:
  - Toolchain tests replaced by hook tests: with a stand-in plugin whose
    `zshenv.d/10-x.zsh` prints a marker, `.zshenv` sources it after
    `00-base` and before a local `zshenv.d/50-*`; `~` names skipped; with no
    plugin dir, `.zshenv` runs silently and PATH is `~/.local/bin` plus the
    system dirs; under zssh-style `XDG_CONFIG_HOME`, the bundle's plugin is
    used.
  - `test_zstyles_d_loads_in_order_with_local_files` keeps the local
    override check; `test_zstyles_values` and the once-per-key test move to
    yupps.
  - A test that the removed repo files are listed in `.chezmoiremove` and
    the deployed `zstyles.d/` has no repo files.
  - `test_repo_zshrc_d_files_have_their_roles`: syntax loop unchanged in
    shape (zstyles.d may be empty).
  - The plugin's `conf.d/50-completion.zsh` path reference is removed.
- `tests/zsh/options_env_test.zsh`: unchanged except a check that `00-base`
  sets `YUPPS_DIR`.

## Rollout

0. yupps-zsh: drop the unpushed udpdrops commit (`67d3de2`) from `main`
   (`main` back to `origin/main`), keeping it on a local `udpdrops` branch so
   it isn't lost. The restructure is built on `origin/main`.
1. yupps-zsh: restructure, move zstyles and toolchains in, tests green,
   commit, push. Until chezmoi changes, both sides set the zstyles (same
   values; chezmoi's at 80 wins) and toolchains run twice (`typeset -gU`
   dedupes PATH). Harmless.
2. chezmoi: hook, removals, `.chezmoiremove`, tests green, `chezmoi apply`,
   verify a fresh interactive shell and `zsh -c 'print $path'`.
3. Rebuild the zssh bundle so remote hosts get the new plugin layout.

Order matters: chezmoi first with an old plugin would drop all zstyles and
the toolchain PATH until the plugin's next background pull. Machines that
`chezmoi apply` before their plugin pulls see that for one shell; it
self-heals on the next.

## Left to the builder

- Exact wording of comments and README.
- Test helper plumbing in yupps `tests/lib.zsh`.
- Whether `zhelp` takes a list of dirs or the plugin root plus globs.

## Calls made without explicit discussion

- Hook as `zshenv.d/10-yupps.zsh`, not a line in the `modify_dot_zshenv`
  block.
- `80-zstyles.d.zsh` kept for local overrides.
- `.chezmoiremove` for deployed copies of moved files.
- The uncommitted chezmoi work (locale in `00-base.zsh`, its test,
  `60-zshrinkwrap.zsh` and its test) is committed as-is first, so the move
  commits stay clean.
