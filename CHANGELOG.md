# Changelog

What changed in fvunlock, release by release. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); a version is
the package's `<PKG_VERSION>-r<PKG_RELEASE>`, as `apk info fvunlock`
prints it.

## Unreleased

## 0.1.1-r2 - 2027-01-01

### Added

- `AGENTS.md`: guidance for AI agents working in the repository — the
  commands, the owner's rules (English only, a changelog entry for every
  change) and the places a change reaches beyond its file.

### Fixed

- `scripts/build-package.sh` downloads the SDK from the Cloudflare OpenWrt
  mirror `mirrors.cicku.me` instead of the official server, which was
  slower than 100 KB/s from CI, and checks the archive's sha256 against
  `sha256sums` from downloads.openwrt.org before building.

The package itself did not change: the apk is the same one 0.1.1-r1
already has, so there is nothing to do when upgrading.

## 0.1.1-r1 - 2027-01-01

### Added

- GitHub Actions: the unit and integration tests run on every push, and
  every `v*` tag becomes a GitHub Release with
  `fvunlock-<version>-r<release>.apk` and its `.sha256`. The project skill
  `@release` prepares a release end to end: the version bump, the
  changelog entry, the release commit and the tag.
- `scripts/next-version.sh`, `scripts/check-release-tag.sh` and
  `scripts/release-notes.sh`: the version for a bump, the check that a tag
  agrees with the Makefile, and a tag's section of `CHANGELOG.md`.
- Unit tests for the CLI, the package scripts and the release scripts, and
  an integration check of the real `ssh-keyscan` against a closed port.

### Fixed

- `fvunlock setup` and `fvunlock scan-hostkey` check for the four tools
  they need (`ssh`, `sshpass`, `ssh-keyscan`, `ssh-keygen`) before asking
  anything, and name a missing one together with the package that brings
  it; the daemon's `config: ...` line does the same. A failed scan says
  which way it failed: no answer within 5 s, an answer without an ed25519
  key, or `ssh-keyscan`'s own last error.
- The shipped `/etc/config/fvunlock` comments what OpenWrt actually does:
  the service is enabled as the package installs, and a half-configured
  daemon logs `config: ...` and sends nothing.

## 0.1.0-r2 - 2027-01-01

### Fixed

- The daemon's lines reach the system log: the init script asks procd to
  log the service's stdout and stderr (`daemon.info` and `daemon.err`), so
  `logread -e fvunlock` shows them. After `apk add`, run
  `/etc/init.d/fvunlock restart` — that is what makes the new code run.
- The package depends on `openssh-client-utils` (`ssh-keyscan`) and
  `openssh-keygen` (OpenSSH's `ssh-keygen`, the one that reads a
  fingerprint); without them `fvunlock setup` found no host key.

## 0.1.0-r1 - 2027-01-01

### Added

- First release. A daemon that watches a FileVault-encrypted Mac over
  SSH, tells a Mac waiting at its pre-boot password prompt from a booted
  one by the authentication methods it advertises, pins the Mac's host
  key, and sends the password only when the Mac asks for one. Attempt
  limits, backoff and timeouts bound what can go wrong, and every event
  ends in the system log.
- `fvunlock status`, `fvunlock setup`, `fvunlock scan-hostkey`,
  `fvunlock unlock`, `fvunlock reset`.
- `/etc/config/fvunlock` with every option and its default; the service
  is enabled and started as the package installs.
- `scripts/build-package.sh`: the apk, built with the OpenWrt SDK in
  Docker.
