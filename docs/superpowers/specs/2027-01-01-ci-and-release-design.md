# CI and releases for fvunlock — design

Date: 2027-01-01
Status: approved
Scope: a small change — three workflows, three scripts over a shared
library, one skill, a README paragraph

## Intent

Every push to a branch runs the tests in GitHub Actions. Every `v*` tag
produces a GitHub Release with the built apk attached. The release is
prepared by a project-scoped OpenCode skill, so that the tag, the version
in `package/fvunlock/Makefile` and the apk's name cannot disagree: the
skill is the one road to a release, and the workflow refuses a tag that
does not match the Makefile.

## Goals

- Push to any branch: unit and integration tests, in CI.
- Tag `v*`: the tests, then the apk from `scripts/build-package.sh`, then
  a GitHub Release with the apk and its `.sha256`.
- `CHANGELOG.md` is the record of what changed: the skill writes each
  release's section, the workflow publishes it as the release's body.
- A skill that does the whole release: asks what to bump (patch, minor,
  major — with a recommendation), drafts the changelog entry, bumps,
  commits, pushes, waits for green tests, tags, pushes the tag, verifies
  the release.
- A tag that disagrees with the Makefile produces no release.

## Non-goals

- Building the apk on the user's machine as part of a release.
- LuCI; signing the apk (`apk add --allow-untrusted` stays the install
  path).
- Targets other than `ramips/mt7621` on OpenWrt 25.12.

## Anti-goals

- A release from a red commit, or an apk named differently from its tag.
- Notes nobody read before they were published.
- Text in the repository in any language but English.

## Constraints

- The runner is `ubuntu-latest`: Docker with the Compose plugin, `curl`
  and `python3` are preinstalled. Both test suites and the build already
  run entirely in Docker, so no setup steps are needed.
- `on: push` without a branch filter fires for tags too: `ci.yml` is
  filtered to branches, so a tag runs the tests once, in `release.yml`.
- The version lives in `package/fvunlock/Makefile` (`PKG_VERSION:=0.1.0`,
  `PKG_RELEASE:=2` → `fvunlock-0.1.0-r2.apk`). The tag is
  `v<PKG_VERSION>-r<PKG_RELEASE>`.
- `CHANGELOG.md` is in the Keep a Changelog form; a section's heading is
  `## <version>-r<release> - <date>`, so the section for a tag is found
  by its name.
- The README names the current version in several places, next to
  historical mentions ("upgraded from `0.1.0-r1`") that must stay.
- `gh` on the user's machine is a 1Password `op cli` wrapper that answers
  only in an interactive shell. The skill runs from the agent's shell and
  needs a logged-in `gh`; the user provides it there. Without it the skill
  stops before pushing anything.
- There are no tags yet. The first release counts its changes from the
  last commit that changed the version in the Makefile.
- `tests/unit/run.sh` syntax-checks every `scripts/*.sh`; new scripts get
  that for free.

## Approaches

1. **Three workflows, tests written once (chosen).** `tests.yml` holds
   the unit and integration jobs and is called by `ci.yml` (push to a
   branch) and `release.yml` (tag: tests → version check → build →
   release). One role per file; no duplicated test steps.
2. **One workflow with conditions.** `ci.yml` on every push, test jobs
   always, a release job behind `if: tag`. One file, but a condition on
   every job and an awkward `workflow_dispatch`.
3. **Dropped: the skill builds locally and publishes through `gh`.** The
   build would depend on the user's Docker, and "a manual tag makes a
   release" would stop being true.

## The release, step by step

```
you: "release fvunlock" / @release
 0. skill: gh auth status passes, or it stops here, nothing pushed
 1. skill: on main, clean tree, nothing unpushed; reads the version
 2. skill shows one card: the bump options with a recommendation,
    and a draft of the changelog entry   ← the only stop: ok / edits
 3. skill: Makefile, CHANGELOG and README, commit "release: 0.1.1-r1", push
 4. Actions ci.yml: unit + integration   red → the skill stops, no tag
 5. skill: annotated tag v0.1.1-r1, push
 6. Actions release.yml: tests again → tag == Makefile → build-package.sh
    → release with the apk and its .sha256
 7. skill: waits, sees the apk attached, prints the URL
```

### The card (step 2)

```
Release fvunlock · now 0.1.0-r2 · previous tag: none

What to bump?
  → patch      0.1.1-r1   recommended: only fixes since the last tag
    minor      0.2.0-r1
    major      1.0.0-r1
    -r only    0.1.0-r3   the package's files did not change

CHANGELOG entry (draft):
    ...
ok / edits?
```

- Any version bump resets `PKG_RELEASE` to 1. `-r only` is for a change
  to the wrapper or the dependencies alone.
- The recommendation comes from the commits since the previous tag:
  `fix:` → patch; new functionality → minor; a breaking change (config
  format, behaviour on the router, steps on the Mac) → major, but minor
  until 1.0. The reason is one line next to it. Only docs, tests or CI
  changed → the skill recommends not releasing.
- The entry is a `CHANGELOG.md` section in the Keep a Changelog form
  (Added, Changed, Fixed, …), drafted by the agent in English, in the
  README's voice: what changed, and what someone upgrading should do.
  Anything under Unreleased becomes part of it.
- If the Makefile's version has no tag yet (an earlier attempt stopped
  after the bump), the skill offers to continue from there instead of
  bumping again.

### Step 6, in order

1. The tests (`tests.yml`), as on any push.
2. `scripts/check-release-tag.sh "$TAG"`: the tag must equal
   `v<PKG_VERSION>-r<PKG_RELEASE>`, or the job fails before building.
3. `scripts/build-package.sh` → `bin/fvunlock-<version>-r<release>.apk`,
   and its `.sha256` beside it.
4. `gh release create`: the tag as the title; the body is the CHANGELOG's
   section for the tag — no section, and GitHub's generated notes stand
   in, with a warning in the job log; the apk and the `.sha256` attached.

### One-time: the README

"Building the package" gets the alternative: download the apk from the
repository's Releases. "States, events, limitations" gets a line pointing
at `CHANGELOG.md` for what changed. Afterwards the skill keeps the places
that name the current version up to date; historical mentions stay.

## Calls made here

- The notes live in `CHANGELOG.md`, not in the tag's message; the agent
  writes the entry and you confirm it once, in the card. The file starts
  with `0.1.0-r1`, `0.1.0-r2` and an Unreleased section, written from the
  git history.
- `ci.yml` runs on pushes to all branches only; no `pull_request`
  trigger, so a branch is not tested twice.
- The fourth bump option, `-r only`, and the rules of the recommendation.
- A `.sha256` beside the apk; the release title is the tag.
- Three scripts in `scripts/`, shared by the workflow and the skill, over
  a `release-lib.sh` that reads the Makefile's version, all with unit
  tests: `next-version.sh` (patch | minor | major | r → prints the new
  `<version>-r<release>`), `check-release-tag.sh TAG` (the tag must equal
  `v<PKG_VERSION>-r<PKG_RELEASE>`) and `release-notes.sh TAG` (prints the
  CHANGELOG's section for the tag). Each takes the file it reads as an
  argument, so the tests can feed it a fixture.
- The skill's ID is `release`; its description names the Russian phrase
  too («выпусти релиз»), so OpenCode advertises it for either language.

## Left to the builder

- Workflow details: `permissions`, `concurrency`, `actions/cache` for
  `.build-cache/`, `fetch-depth`, the extraction of the CHANGELOG's
  section for the tag, the exact `gh release create` call, the Compose
  `down` after the integration job.
- How the skill waits for a run and finds the runs of the release
  commit (`gh run list --commit`, `gh run watch`).
- The skill's wording; the commit message `release: <version>-r<release>`.
