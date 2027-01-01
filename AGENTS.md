# AGENTS.md

For an agent working in this repository. `README.md` is the owner's manual
and `docs/` the reasoning; this file is what neither says out loud.

## The owner's rules

- **English only in git**: code, comments, docs, commit messages, the
  changelog — everything committed. The owner may write to you in Russian;
  what lands in the repository does not.
- **Every change — code, config, docs, tests, CI — gets an entry under
  `## Unreleased` in `CHANGELOG.md`.** Keep a Changelog groups
  (`### Added`, `### Changed`, `### Fixed`, …), English, the README's
  voice: what changed, and what someone upgrading should do. No version
  heading of your own: the `release` skill writes it from the Unreleased
  entries, which then move into it.
- Prose and comments are hard-wrapped at about 72–76 columns (tables and
  code lines excepted).

## What is where

- `package/fvunlock/files/` is the whole product: an OpenWrt package in
  BusyBox `ash`, nothing compiled (`PKGARCH:=all`). `usr/bin/fvunlock` is
  the CLI (`status`, `setup`, `scan-hostkey`, `unlock`, `reset`);
  `usr/libexec/fvunlock/{common,probe,unlock,daemon}.sh` are sourced
  modules that define functions only; `etc/init.d/fvunlock` is the procd
  service; `etc/config/fvunlock` the UCI defaults.
- The Mac is told apart without a password: the probe runs `ssh` with
  every auth method disabled and reads the list in the refusal
  (`classify_probe_output`, `probe.sh`). Pre-boot — or a booted Mac
  without its drop-in — advertises
  `publickey,password,keyboard-interactive`; a booted Mac with it exactly
  `keyboard-interactive`.
- `docs/decision.md` holds the design decisions and what the real router
  and Mac showed (the Stage 0/1 findings). The other three are the
  owner's: `troubleshooting.md` (states, events, failures), `security.md`,
  `mac-setup.md` (the Mac side, in numbered steps). Design specs and plans
  go to `docs/superpowers/{specs,plans}/YYYY-MM-DD-<name>.md`.

## Commands

Everything runs in Docker; nothing touches a real router or Mac. There is
no linter or formatter: the two suites below are all that CI runs
(`.github/workflows/tests.yml`).

- **Unit tests**, under BusyBox ash. The runner installs the CLI into the
  container's `/usr/bin` and `/usr/libexec`, so never run it on the host:

  ```sh
  docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh
  docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh common unlock
  ```

  Arguments name `tests/unit/test_<name>.sh` files; one that matches
  nothing runs nothing and still ends in `0 failed`. The runner also runs
  `sh -n` over every `*.sh` in `tests/`, `package/`, `scripts/` and the
  two extensionless package files — the only static check there is.
- **Integration scenarios**: Docker Compose, an Alpine "router" running
  the package straight from the working tree against a paramiko "fake
  Mac". Needs `docker compose`, `curl`, `python3` and `127.0.0.1:18080`
  free.

  ```sh
  sh tests/run.sh              # every scenario in SCENARIOS
  sh tests/run.sh unlock_clean # the named ones
  sh tests/run.sh down         # containers stay up after a run
  ```

  `tests/.runtime/` (gitignored) is generated and bind-mounted as the
  router's `/etc/fvunlock`.
- **The apk**: `./scripts/build-package.sh` — Docker, the OpenWrt SDK
  25.12.7 for `ramips/mt7621` cached in `.build-cache/`, the apk in
  `bin/`. A host tool the build lacks is added to
  `scripts/sdk/Dockerfile`, never worked around in the package.

## Writing the package code

- BusyBox ash: no arrays, no `[[`; `local` is fine. Tabs for indentation,
  and a comment above each function — `# name ARGS: what it does` — that
  says why, not only what.
- The router's BusyBox (1.37, RT-AX53U) has no `timeout` applet: hence
  `run_with_timeout` falling back to `run_with_watchdog`. Alpine has
  `timeout`, so only `tests/unit/test_common.sh` exercises the watchdog.
- Configuration is UCI (`fvunlock.main.<option>`) unless `FVUNLOCK_CONF`
  names a file of `NAME='value'` lines; `FVUNLOCK_STATE_DIR` moves the
  state directory. They are the only test hooks; unit tests get a clean
  slate with `test_begin` (`tests/unit/assert.sh`), which sets both.
- The daemon re-reads the config, the password file and the key file on
  every iteration, so every write is write-beside-then-`mv`:
  `write_secret`, `kv_set`, `conf_set`, the tests' `install_file`. Keep it
  so.
- The password is read by `sshpass -f FILE` only: never a shell variable,
  never an argument, never an unmasked log line. Output that might carry
  it goes through `log_masked` / `log_debug`; `scenario_no_secret_leak`
  and the unit tests assert it.
- `fvunlock` sources its modules from the absolute `/usr/libexec/fvunlock`
  on purpose — a path built with `..` failed across overlayfs on the
  router.
- A log line is `fvunlock: info|warn|err <event>: <detail>` on stdout or
  stderr; procd forwards them to syslog. Event names are an interface:
  `docs/troubleshooting.md` documents them and the integration tests grep
  for them. A new or renamed event updates both.

## Changes that reach further than the file

- The `ssh` option lists of `probe.sh` and `unlock.sh` are copied
  verbatim into `tests/run.sh` (`PROBE`), `docs/troubleshooting.md` ("By
  hand") and `docs/decision.md` (Stage 1); unit tests check parts of the
  arguments through `sshpass.args`. Change them together.
- `README.md` embeds verbatim the shipped `/etc/config/fvunlock`, the
  `fvunlock status` output, the `setup` transcript and the command list:
  an option, a status line or a command changes, and so does the README.
- Step numbers in `docs/mac-setup.md` are quoted from the CLI's error
  messages ("see docs/mac-setup.md step 4") and the other docs: don't
  renumber.
- A new integration scenario is a `scenario_<name>` function in
  `tests/run.sh` **and** its name in `SCENARIOS` — without the second it
  never runs. A new `tests/unit/test_<name>.sh` runs by itself.
- Unit `assert_eq` takes EXPECTED first; integration `expect_eq` takes
  ACTUAL first.
- A script in `scripts/` takes the file it reads as an argument, so a
  unit test can pass it a fixture.

## Commits and releases

- `<type>: lowercase sentence` with `feat:`, `fix:`, `docs:`, `test:`,
  `ci:`, `release:` — the release skill reads the `fix:` prefixes to
  recommend the bump.
- Releases go only through the project skill `release`
  (`.opencode/skills/release/SKILL.md`): it bumps `PKG_VERSION` /
  `PKG_RELEASE` in `package/fvunlock/Makefile`, writes the changelog
  section, updates the README's version mentions, commits
  `release: <version>-r<release>`, waits for a green `ci` run and tags
  `v<version>-r<release>`. `release.yml` refuses a tag that disagrees with
  the Makefile. Never bump or tag by hand, never force-push.
- `ci.yml` runs the tests on every branch push; `release.yml` on a `v*`
  tag runs them again, then builds and publishes the GitHub Release.
