# CI and Releases Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** GitHub Actions that run the tests on every push and publish a GitHub Release with the apk on every `v*` tag, plus a project-scoped OpenCode skill (`@release`) that prepares a release end to end, per `docs/superpowers/specs/2027-01-01-ci-and-release-design.md`.

**Architecture:** Three workflows: `tests.yml` (reusable, the unit and integration jobs), `ci.yml` (push to a branch → tests), `release.yml` (tag → tests → version check → build → release). The deterministic parts are POSIX sh scripts in `scripts/`, shared by the workflow and the skill: `next-version.sh`, `check-release-tag.sh` and `release-notes.sh`, over a `release-lib.sh` that reads the Makefile's version. `CHANGELOG.md` is where the notes live: the skill drafts the section, the workflow publishes it.

**Tech Stack:** GitHub Actions on `ubuntu-latest` (`actions/checkout@v4`, `actions/cache@v4`, the preinstalled `gh`), POSIX sh / BusyBox ash 1.36, awk, Docker (`alpine:3.21` for the unit tests, Compose for the integration tests, the OpenWrt SDK image for the build), OpenCode project skills.

**Spec:** `docs/superpowers/specs/2027-01-01-ci-and-release-design.md`

## Global Constraints

- English everywhere: files, comments, docs, the skill's prose, commit messages (Conventional Commits: `feat:`, `ci:`, `docs:`).
- Scripts are POSIX sh that parses under BusyBox ash 1.36 — the unit runner `sh -n`s every `scripts/*.sh`: `#!/bin/sh`, `set -eu`, no arrays, no `[[`; mode `755`.
- A script takes the file it reads as an argument, so a test can feed it a fixture; nothing is read from the working tree implicitly.
- The runner installs nothing: Docker with the Compose plugin, `curl`, `python3`, `sha256sum` and `gh` are preinstalled on `ubuntu-latest`.
- `ci.yml`: `on: push` with `branches: ['**']`, no `pull_request` trigger. `release.yml`: `on: push: tags: ['v*']`, `permissions: contents: write`, and the order tests → `check-release-tag.sh` → `build-package.sh` → `.sha256` → `gh release create`.
- A tag is `v<PKG_VERSION>-r<PKG_RELEASE>`; a CHANGELOG heading is `## <version>-r<release> - <date>`; the release title is the tag; the apk and its `.sha256` are attached.
- The skill is `.opencode/skills/release/SKILL.md` (ID `release`); it stops before any push when `gh auth status` fails, and has exactly one stop before the release commit: the card.
- Docker is up on this Mac (OrbStack): if `docker info` fails, the agent runs `orbctl start` once and waits; no script may start, stop or probe Docker itself.
- The work happens on the branch `ci-and-release`; `main` is fast-forwarded to it only after `ci.yml` is green on the branch. Commit after every task.

Unit tests run in Docker, from the repository root; `NAME` picks one file (`tests/unit/test_NAME.sh`):

```sh
docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh NAME
```

## Review Focus

1. `next-version.sh` with a bump word outside patch | minor | major | r, or a Makefile whose `PKG_VERSION` is not `X.Y.Z` or whose `PKG_RELEASE` is not a number → exit 2, nothing on stdout, the reason on stderr; a wrong version is never printed. Tests in Task 1.
2. A version part with a leading zero (`0.01.0`), which shell arithmetic would read as octal → rejected with exit 2. Test in Task 1.
3. `check-release-tag.sh` given `0.1.0-r2` (no `v`) or `v0.1.0-r` (a prefix) → exit 1: the comparison is whole-string. Test in Task 2.
4. `release-notes.sh` given a tag whose name is a prefix of another section's (`v0.1.1-r1` beside `0.1.1-r10`), or the last section of the file → exactly that section, up to the next `## ` or the end of the file, the heading line left out. Tests in Task 3.
5. A tag the Makefile does not name → `release.yml` fails at the check step, before anything is built or published. Pinned by Task 2's exit code and by the step order in Task 4; `release.yml` runs for real the first time in Task 7.

---

### Task 1: `release-lib.sh` and `next-version.sh`

**Files:**
- Create: `scripts/release-lib.sh`
- Create: `scripts/next-version.sh`
- Test: `tests/unit/test_next_version.sh`

**Interfaces:**
- Produces (`release-lib.sh`, sourced by the three scripts and by the tests): `makefile_version MAKEFILE` → prints `<PKG_VERSION>-r<PKG_RELEASE>` on stdout. On a missing file, a `PKG_VERSION` that is not `X.Y.Z` with each part `0` or a number without a leading zero (a missing line counts), or a `PKG_RELEASE` that is not a number (a missing line counts): nothing on stdout, `cannot read the version from <MAKEFILE>: <reason>` on stderr, return code 2. The reasons: `no such file`, `PKG_VERSION must be X.Y.Z`, `PKG_RELEASE must be a number`. It returns, never exits, so a test can source it.
- Produces: `scripts/next-version.sh MAKEFILE BUMP` → prints the new `<version>-r<release>` on stdout. BUMP is `patch` (Z+1, release 1), `minor` (Y+1, Z 0, release 1), `major` (X+1, Y and Z 0, release 1) or `r` (version unchanged, release +1). Any other argument count or word: `next-version.sh: usage: next-version.sh MAKEFILE patch|minor|major|r` on stderr, exit 2. An unreadable Makefile: `makefile_version`'s message, exit 2.

- [ ] **Step 1: Write the failing test** `tests/unit/test_next_version.sh`:

```sh
# test_next_version.sh - tests for release-lib.sh and next-version.sh.
# Sourced by tests/unit/run.sh.

[ -f scripts/release-lib.sh ] && . scripts/release-lib.sh

# t_makefile VERSION RELEASE: a Makefile with the two version lines.
t_makefile() {
	printf 'PKG_VERSION:=%s\nPKG_RELEASE:=%s\n' "$1" "$2" > "$WORK/t/Makefile"
}

echo "-- makefile_version"
test_begin
t_makefile 0.1.0 2
assert_eq "0.1.0-r2" "$(makefile_version "$WORK/t/Makefile")" "version and release"
t_makefile 1.2.3 10
assert_eq "1.2.3-r10" "$(makefile_version "$WORK/t/Makefile")" "a two-digit release"
t_makefile 0.1 2
out=$(makefile_version "$WORK/t/Makefile" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/Makefile: PKG_VERSION must be X.Y.Z'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "a version that is not X.Y.Z"
t_makefile 0.01.0 2
out=$(makefile_version "$WORK/t/Makefile" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/Makefile: PKG_VERSION must be X.Y.Z'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "a leading zero, which arithmetic would read as octal"
t_makefile 0.1.0 r2
out=$(makefile_version "$WORK/t/Makefile" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/Makefile: PKG_RELEASE must be a number'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "a release that is not a number"
printf 'PKG_VERSION:=0.1.0\n' > "$WORK/t/Makefile"
out=$(makefile_version "$WORK/t/Makefile" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/Makefile: PKG_RELEASE must be a number'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "a missing PKG_RELEASE line"
out=$(makefile_version "$WORK/t/nope" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/nope: no such file'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "a missing Makefile"

echo "-- next-version.sh"
test_begin
t_makefile 0.1.0 2
assert_eq "0.1.1-r1" "$(scripts/next-version.sh "$WORK/t/Makefile" patch)" "patch: Z+1, release 1"
assert_eq "0.2.0-r1" "$(scripts/next-version.sh "$WORK/t/Makefile" minor)" "minor: Y+1, Z 0"
assert_eq "1.0.0-r1" "$(scripts/next-version.sh "$WORK/t/Makefile" major)" "major: X+1, Y and Z 0"
assert_eq "0.1.0-r3" "$(scripts/next-version.sh "$WORK/t/Makefile" r)" "r: the version stays"
t_makefile 0.1.9 7
assert_eq "0.1.10-r1" "$(scripts/next-version.sh "$WORK/t/Makefile" patch)" "9 is not carried"
assert_eq "0.2.0-r1" "$(scripts/next-version.sh "$WORK/t/Makefile" minor)" "minor zeroes a 9"
t_makefile 0.9.9 1
assert_eq "1.0.0-r1" "$(scripts/next-version.sh "$WORK/t/Makefile" major)" "major from 0.9.9"
out=$(scripts/next-version.sh "$WORK/t/Makefile" tiny 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='next-version.sh: usage: next-version.sh MAKEFILE patch|minor|major|r'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "an unknown bump"
out=$(scripts/next-version.sh "$WORK/t/Makefile" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='next-version.sh: usage: next-version.sh MAKEFILE patch|minor|major|r'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "one argument"
t_makefile 0.1 2
out=$(scripts/next-version.sh "$WORK/t/Makefile" patch 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/Makefile: PKG_VERSION must be X.Y.Z'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "an unreadable Makefile"
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh next_version`
Expected: `FAIL` lines (`makefile_version: not found`, `scripts/next-version.sh: not found`), `17 failed`, exit 1 — the runner itself goes on to the end.

- [ ] **Step 3: Implement `makefile_version MAKEFILE` in `scripts/release-lib.sh`**

A header comment in the house style (what it is, who sources it), then the one function. Read the two lines with `sed -n 's/^PKG_VERSION:=//p'` and `sed -n 's/^PKG_RELEASE:=//p'`; validate each part with `case` against `0|[1-9][0-9]*`, and the release against `[0-9]*` plus a nonempty check; print the error with the function's name-free prefix exactly as in the Interfaces block and `return 2`.

- [ ] **Step 4: Implement `scripts/next-version.sh`**

`set -eu`; `usage()` prints the line from the Interfaces block to stderr and exits 2; source the library with `. "$(dirname "$0")/release-lib.sh"`; `current=$(makefile_version "$1") || exit $?`; split on `-r`; `$(( ))` for the arithmetic; print the result. `chmod 755 scripts/next-version.sh`.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh next_version`
Expected: `ok` for every line, `0 failed`, exit 0.

- [ ] **Step 6: Run the whole unit suite**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh`
Expected: `0 failed`, exit 0 — the new scripts pass the runner's `sh -n` check too.

- [ ] **Step 7: Commit**

```bash
git add scripts/release-lib.sh scripts/next-version.sh tests/unit/test_next_version.sh
git commit -m "feat: next-version.sh computes the version bump"
```

---

### Task 2: `check-release-tag.sh`

**Files:**
- Create: `scripts/check-release-tag.sh`
- Test: `tests/unit/test_check_release_tag.sh`

**Interfaces:**
- Consumes: `makefile_version MAKEFILE` (Task 1).
- Produces: `scripts/check-release-tag.sh MAKEFILE TAG` → exit 0 and no output when TAG is exactly `v<PKG_VERSION>-r<PKG_RELEASE>`; otherwise `check-release-tag.sh: tag <TAG> does not match <MAKEFILE>: expected v<version>-r<release>` on stderr, exit 1. A wrong argument count: `check-release-tag.sh: usage: check-release-tag.sh MAKEFILE TAG` on stderr, exit 2. An unreadable Makefile: `makefile_version`'s message, exit 2.

- [ ] **Step 1: Write the failing test** `tests/unit/test_check_release_tag.sh`:

```sh
# test_check_release_tag.sh - tests for check-release-tag.sh.

CHECK=scripts/check-release-tag.sh

test_begin
printf 'PKG_VERSION:=0.1.0\nPKG_RELEASE:=2\n' > "$WORK/t/Makefile"
"$CHECK" "$WORK/t/Makefile" v0.1.0-r2 > "$WORK/t/out" 2> "$WORK/t/err"; rc=$?
assert_eq "rc=0 out='' err=''" "rc=$rc out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" \
	"the tag the Makefile names"
for tag in 0.1.0-r2 v0.1.0-r3 v0.1.0-r v0.1.0-r20 v0.1.0-r2-x; do
	"$CHECK" "$WORK/t/Makefile" "$tag" > "$WORK/t/out" 2> "$WORK/t/err"; rc=$?
	assert_eq "rc=1 out='' err='check-release-tag.sh: tag $tag does not match $WORK/t/Makefile: expected v0.1.0-r2'" \
		"rc=$rc out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" "$tag is refused"
done
"$CHECK" "$WORK/t/Makefile" > "$WORK/t/out" 2> "$WORK/t/err"; rc=$?
assert_eq "rc=2 out='' err='check-release-tag.sh: usage: check-release-tag.sh MAKEFILE TAG'" \
	"rc=$rc out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" "one argument"
"$CHECK" "$WORK/t/nope" v0.1.0-r2 > "$WORK/t/out" 2> "$WORK/t/err"; rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/nope: no such file'" \
	"rc=$rc out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" "a missing Makefile"
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh check_release_tag`
Expected: `FAIL` lines (`$CHECK: not found`), `8 failed`, exit 1.

- [ ] **Step 3: Implement `scripts/check-release-tag.sh`**

Same shape as Task 1's script: `set -eu`, `usage()`, the library, `current=$(makefile_version "$1") || exit $?`; then one whole-string comparison `[ "v$current" = "$2" ]` with the refusal on stderr and `exit 1`. `chmod 755`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh check_release_tag`
Expected: `ok` for every line, `0 failed`, exit 0.

- [ ] **Step 5: Commit**

```bash
git add scripts/check-release-tag.sh tests/unit/test_check_release_tag.sh
git commit -m "feat: check-release-tag.sh refuses a tag the Makefile does not name"
```

---

### Task 3: `release-notes.sh`

**Files:**
- Create: `scripts/release-notes.sh`
- Test: `tests/unit/test_release_notes.sh`

**Interfaces:**
- Produces: `scripts/release-notes.sh CHANGELOG TAG` → prints the section of CHANGELOG named by TAG: from after its heading to the next `## ` heading or the end of the file, the heading line left out. The heading is `## <name>` or `## <name> - <date>`, where `<name>` is TAG without a leading `v` (`v0.1.1-r1` and `Unreleased` both work); the name is matched whole. No such section: `release-notes.sh: no section for <TAG> in <CHANGELOG>` on stderr, exit 1. A wrong argument count: `release-notes.sh: usage: release-notes.sh CHANGELOG TAG` on stderr, exit 2.

- [ ] **Step 1: Write the failing test** `tests/unit/test_release_notes.sh`:

```sh
# test_release_notes.sh - tests for release-notes.sh.

NOTES=scripts/release-notes.sh

test_begin
cat > "$WORK/t/CHANGELOG.md" <<'EOF'
# Changelog

## Unreleased

### Fixed

- something in progress

## 0.1.1-r10 - 2027-02-01

### Added

- ten

## 0.1.1-r1 - 2027-01-01

### Added

- one
- two

### Fixed

- three

## 0.1.0-r2 - 2026-12-31

### Fixed

- old
EOF

# flat: the section's lines that are not blank, joined with |.
flat() { grep -v '^$' | tr '\n' '|'; }

assert_eq "### Added|- one|- two|### Fixed|- three|" \
	"$("$NOTES" "$WORK/t/CHANGELOG.md" v0.1.1-r1 | flat)" "a middle section: heading out, up to the next ##"
assert_eq "### Added|- ten|" "$("$NOTES" "$WORK/t/CHANGELOG.md" v0.1.1-r10 | flat)" \
	"a name that is a prefix of another is matched whole"
assert_eq "### Fixed|- old|" "$("$NOTES" "$WORK/t/CHANGELOG.md" v0.1.0-r2 | flat)" \
	"the last section of the file, with no next heading"
assert_eq "### Fixed|- something in progress|" "$("$NOTES" "$WORK/t/CHANGELOG.md" Unreleased | flat)" \
	"Unreleased, named without a v"
out=$("$NOTES" "$WORK/t/CHANGELOG.md" v9.9.9-r1 2> "$WORK/t/err"); rc=$?
assert_eq "rc=1 out='' err='release-notes.sh: no section for v9.9.9-r1 in $WORK/t/CHANGELOG.md'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "no section"
out=$("$NOTES" "$WORK/t/CHANGELOG.md" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='release-notes.sh: usage: release-notes.sh CHANGELOG TAG'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "one argument"
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh release_notes`
Expected: `FAIL` lines (`$NOTES: not found`), `6 failed`, exit 1.

- [ ] **Step 3: Implement `scripts/release-notes.sh`**

`set -eu`, `usage()`, `chmod 755`. The section is one awk: a `/^## /` pattern sets `found = ($2 == name)` and skips the line (`next`); `found { print }` prints the rest. If the output is empty, print the message from the Interfaces block to stderr and exit 1 — print to a variable first, then decide. (BusyBox awk and the runner's awk both take `-v` and `next`.)

- [ ] **Step 4: Run the tests to verify they pass**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh release_notes`
Expected: `ok` for every line, `0 failed`, exit 0.

- [ ] **Step 5: Run the three new test files together, then commit**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh next_version check_release_tag release_notes`
Expected: `0 failed`, exit 0.

```bash
git add scripts/release-notes.sh tests/unit/test_release_notes.sh
git commit -m "feat: release-notes.sh prints a tag's section of CHANGELOG.md"
```

---

### Task 4: The workflows

**Files:**
- Create: `.github/workflows/tests.yml`
- Create: `.github/workflows/ci.yml`
- Create: `.github/workflows/release.yml`

**Interfaces:**
- Consumes: `scripts/check-release-tag.sh MAKEFILE TAG` (Task 2), `scripts/release-notes.sh CHANGELOG TAG` (Task 3), `scripts/build-package.sh` (prints the apk path; leaves the apk in `bin/` and the SDK archive in `.build-cache/`).
- Produces: the `tests` workflow, callable with `uses: ./.github/workflows/tests.yml`; on a tag, a GitHub Release named after the tag with `bin/*.apk` and `bin/*.sha256` attached, its body the tag's CHANGELOG section.

- [ ] **Step 1: Write the three workflows**

`.github/workflows/tests.yml`:

```yaml
# tests.yml - the two test suites, as a reusable workflow: ci.yml calls it
# for a push to a branch, release.yml for a tag. Nothing is installed on the
# runner: each suite already runs entirely in Docker.
name: tests

on:
  workflow_call:

jobs:
  unit:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Unit tests under BusyBox ash
        run: docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh

  integration:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Integration scenarios: the fake Mac and the router in Compose
        run: sh tests/run.sh
      - name: Stop the lab
        if: always()
        run: sh tests/run.sh down
```

`.github/workflows/ci.yml`:

```yaml
# ci.yml - the tests on every push to any branch. A tag is not a branch
# push here (branches: ['**']): a tag runs the tests once, in release.yml.
# A new push to the same branch replaces the run in progress.
name: ci

on:
  push:
    branches: ['**']

concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: true

jobs:
  tests:
    uses: ./.github/workflows/tests.yml
```

`.github/workflows/release.yml`:

```yaml
# release.yml - a v* tag becomes a GitHub Release with the apk and its
# checksum. In order: the tests; the tag must name the Makefile's version;
# the build; the notes, from the tag's section of CHANGELOG.md; the
# release. A failure before the last step publishes nothing.
name: release

on:
  push:
    tags: ['v*']

permissions:
  contents: write

jobs:
  tests:
    uses: ./.github/workflows/tests.yml

  release:
    needs: tests
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v4
      - name: The tag names the Makefile's version
        run: scripts/check-release-tag.sh package/fvunlock/Makefile "$GITHUB_REF_NAME"
      - uses: actions/cache@v4
        with:
          path: .build-cache
          key: openwrt-sdk-${{ runner.os }}-${{ hashFiles('scripts/build-package.sh') }}
          restore-keys: openwrt-sdk-
      - name: Build the apk
        run: scripts/build-package.sh
      - name: The checksum
        run: |
          cd bin
          for apk in fvunlock-*.apk; do sha256sum "$apk" > "$apk.sha256"; done
      - name: The notes, from CHANGELOG.md
        id: notes
        env:
          TAG: ${{ github.ref_name }}
        run: |
          if scripts/release-notes.sh CHANGELOG.md "$TAG" > notes.md; then
            echo "found=true" >> "$GITHUB_OUTPUT"
          else
            echo "::warning::CHANGELOG.md has no section for $TAG; GitHub generates the notes"
            echo "found=false" >> "$GITHUB_OUTPUT"
          fi
      - name: The release
        if: steps.notes.outputs.found == 'true'
        env:
          GH_TOKEN: ${{ github.token }}
          TAG: ${{ github.ref_name }}
        run: gh release create "$TAG" --title "$TAG" --notes-file notes.md bin/*.apk bin/*.sha256
      - name: The release, with generated notes
        if: steps.notes.outputs.found != 'true'
        env:
          GH_TOKEN: ${{ github.token }}
          TAG: ${{ github.ref_name }}
        run: gh release create "$TAG" --title "$TAG" --generate-notes bin/*.apk bin/*.sha256
```

- [ ] **Step 2: Lint the workflows**

Run: `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:latest -color`
Expected: no output, exit 0 (the first run pulls the image). actionlint checks the syntax, the reusable-workflow paths and, with its shellcheck, every `run:` block.

- [ ] **Step 3: Run the unit suite once more**

Run: `docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh`
Expected: `0 failed`, exit 0.

- [ ] **Step 4: Commit**

```bash
git add .github/workflows
git commit -m "ci: tests on every push, a release on every tag"
```

---

### Task 5: The skill

**Files:**
- Create: `.opencode/skills/release/SKILL.md`

**Interfaces:**
- Consumes: `scripts/next-version.sh MAKEFILE BUMP` (Task 1), `scripts/check-release-tag.sh` (Task 2), `scripts/release-notes.sh` (Task 3), the `ci` and `release` workflows (Task 4), `CHANGELOG.md`'s heading form.
- Produces: the OpenCode skill with the ID `release` (the directory's name), advertised by its description and loadable with `@release`.

- [ ] **Step 1: Write `SKILL.md`**

The frontmatter, exactly:

```yaml
---
name: Release fvunlock
description: Prepare and publish an fvunlock release end to end - the version bump (patch, minor or major, with a recommendation), the CHANGELOG entry, the release commit, the tag and the GitHub Release with the apk. Use when asked to release a new version, "выпусти релиз", or to tag a release.
---
```

The body, in English, in the voice of the project's comments (plain, second person, the reason next to the rule), with these sections and nothing else:

1. **Before anything.** Step 0: `gh auth status` must pass; otherwise stop and say that nothing was changed and that `gh` has to be logged in in this shell. Step 1: on `main`, `git status --porcelain` empty, `git fetch origin main` and `git rev-parse HEAD` equal to `git rev-parse origin/main`; otherwise stop and say which check failed. Then the current version: `scripts/release-lib.sh`'s `makefile_version package/fvunlock/Makefile`, sourced.
2. **What changed.** The previous tag is `git tag --list 'v*' --sort=-v:refname | head -n 1`. Without one, the base is the last commit that touched the Makefile (`git log -n 1 --format=%h -- package/fvunlock/Makefile`) and the card says it is the first tag. The changes: `git log --oneline <base>..HEAD`, plus the entries under `## Unreleased` in `CHANGELOG.md`.
3. **The recommendation.** `fix:` commits only → patch; new functionality → minor; a breaking change (config format, behaviour on the router, steps on the Mac) → major, but minor until 1.0; nothing under `package/fvunlock/files` changed but the Makefile did → `-r only`. Only docs, tests or CI changed → recommend not releasing, and ask. One line of reason next to it.
4. **The card** — the only stop. Exactly this layout, the four candidates each from `scripts/next-version.sh package/fvunlock/Makefile <bump>`, `→` on the recommendation, and under it the draft of the entry: a `## <version>-r<release> - <date>` section in the Keep a Changelog form (Added, Changed, Fixed, …), in English, in the README's voice — what changed and what someone upgrading should do — covering the commits and the Unreleased entries:

```
Release fvunlock · now <version>-r<release> · previous tag: <tag or none>

What to bump?
  → patch      <version>-r<release>   recommended: <reason>
    minor      <version>-r<release>
    major      <version>-r<release>
    -r only    <version>-r<release>   the package's files did not change

CHANGELOG entry (draft):
<section>
ok / edits?
```

   The rule for an interrupted release: when `git tag --list "v<current>"` is empty but `CHANGELOG.md` already has a section for the Makefile's version, an earlier run stopped after the bump — offer to continue from "Wait for the tests" with that commit instead of showing the card, unless the commits since it changed the package.
5. **The release commit.** Write the chosen `PKG_VERSION` and `PKG_RELEASE` lines into the Makefile. In `CHANGELOG.md`, the new section goes above the latest version section: the Unreleased entries move into it and the `## Unreleased` heading stays, empty. In `README.md`, update the places that name the current version — and only those: a historical mention (`upgraded from 0.1.0-r1`) stays; review every hit of the old version before changing it. Then `git add package/fvunlock/Makefile CHANGELOG.md README.md`, `git commit -m "release: <version>-r<release>"`, `git push origin main`.
6. **Wait for the tests.** The run of that commit: `gh run list --workflow ci.yml --commit "$(git rev-parse HEAD)" --json databaseId --jq '.[0].databaseId'`, polled for up to a minute until it appears; then `gh run watch <id> --exit-status`. On red: stop, say that nothing was tagged, show `gh run view <id> --log-failed | tail -n 40`, and that after the fix on `main` the skill continues from the bump (rule 4).
7. **The tag.** `scripts/check-release-tag.sh package/fvunlock/Makefile "v<version>-r<release>"` and `scripts/release-notes.sh CHANGELOG.md "v<version>-r<release>" > /dev/null` must both pass; then `git tag -a "v<version>-r<release>" -m "fvunlock <version>-r<release>"` and `git push origin "v<version>-r<release>"`.
8. **Wait for the release.** The `release` workflow's run for the same commit, found and watched as in 6. Then `gh release view "v<version>-r<release>" --json url,assets --jq '.url, .assets[].name'` must list `fvunlock-<version>-r<release>.apk` and its `.sha256`; print the URL. On red: show the failing log as in 6, and say how to retry — fix on `main`, then `git tag -d` the tag, push the deletion, and run the skill again.

Close with three standing rules: English only; never force-push; the card is the only stop, nothing is pushed before its ok.

- [ ] **Step 2: Verify OpenCode sees the skill**

Load it with the `skill` tool, `id: release`. Expected: the body comes back with the base directory `.opencode/skills/release`. (OpenCode reloads skills on save; `/reload` if it does not.)

- [ ] **Step 3: Commit**

```bash
git add .opencode/skills/release/SKILL.md
git commit -m "feat: the release skill"
```

---

### Task 6: README and CHANGELOG

**Files:**
- Modify: `README.md` ("Building the package", "States, events, limitations")
- Modify: `CHANGELOG.md` (Unreleased)

- [ ] **Step 1: Write the two README changes**

In "Building the package", replace the first line `On the machine with Docker, from the repository root:` with:

```markdown
Every release is on the repository's [Releases](https://github.com/evgkirov/openwrt-filevault-unlocker/releases) page — `fvunlock-<version>-r<release>.apk` and its `.sha256`, built by GitHub Actions from the tag of the same name. To build it yourself instead, on the machine with Docker, from the repository root:
```

In "States, events, limitations", after the `docs/decision.md` bullet, add:

```markdown
- What changed, release by release: [CHANGELOG.md](CHANGELOG.md).
```

- [ ] **Step 2: Add this work to `CHANGELOG.md`**

Under `## Unreleased`, before `### Fixed`, add (Keep a Changelog order: Added before Fixed):

```markdown
### Added

- GitHub Actions: the unit and integration tests run on every push, and
  every `v*` tag becomes a GitHub Release with
  `fvunlock-<version>-r<release>.apk` and its `.sha256`. The project skill
  `@release` prepares a release end to end: the version bump, the
  changelog entry, the release commit and the tag.
```

- [ ] **Step 3: Verify the entry is where the workflow will look**

Run: `scripts/release-notes.sh CHANGELOG.md Unreleased`
Expected: exit 0, the `### Added` block above and then the `### Fixed` block — the real CHANGELOG parsed by the real script.

- [ ] **Step 4: Commit**

```bash
git add README.md CHANGELOG.md
git commit -m "docs: releases in the README, the entry in CHANGELOG.md"
```

---

### Task 7: On GitHub

**Files:** none — the branch `ci-and-release` goes up, and `main` follows.

- [ ] **Step 1: Push the branch**

Run: `git push -u origin ci-and-release`
Expected: the push succeeds. If the SSH key is not available to this shell, the owner pushes; nothing else changes.

- [ ] **Step 2: Watch `ci.yml` on the branch**

Run: `gh run list --workflow ci.yml --branch ci-and-release --limit 1`, then `gh run watch <id> --exit-status`
Expected: `unit` and `integration` both green, exit 0. On red: `gh run view <id> --log-failed`, fix on the branch, push again. If `gh` is not logged in this shell, the owner watches the run on GitHub and reports the result.

- [ ] **Step 3: Fast-forward `main`**

Run: `git checkout main && git merge --ff-only ci-and-release && git push origin main` (in the main checkout, when the work was done in a worktree)
Expected: `main` at the branch's commit; `ci.yml` green on it too (the same commit).

- [ ] **Step 4: The first real release — the owner's**

With `gh` logged in where OpenCode runs, the owner says `@release` (or «выпусти релиз»), answers the card, and watches steps 5–8 of the skill run. Expected: the release commit, a green `ci` run, the tag, a green `release` run, and a GitHub Release with `fvunlock-<version>-r<release>.apk` and its `.sha256`, its body the CHANGELOG section. That run is the acceptance of `release.yml`; nothing in it can be exercised before a real tag.
