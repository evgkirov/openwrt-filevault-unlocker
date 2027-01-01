---
name: Release fvunlock
description: Prepare and publish an fvunlock release end to end - the version bump (patch, minor or major, with a recommendation), the CHANGELOG entry, the release commit, the tag and the GitHub Release with the apk. Use when asked to release a new version, "выпусти релиз", or to tag a release.
---

# Release fvunlock

A release is one commit, one tag and one GitHub Release, and they all carry
the same name: `<PKG_VERSION>-r<PKG_RELEASE>` from
`package/fvunlock/Makefile`, the way `apk info fvunlock` prints it on the
router. The tag is that name with a `v`; `release.yml` refuses a tag that
disagrees with the Makefile, and this skill is what keeps them from
disagreeing. Walk the sections in order; the card in section 4 is the only
stop.

## 1. Before anything

Step 0. `gh auth status` must pass. If it does not, stop: nothing was
changed, and `gh` has to be logged in in this shell first — every later
step that waits for a run or reads a release goes through it.

Step 1. The tree has to be `main`, clean and current:

```sh
git branch --show-current       # main
git status --porcelain          # nothing
git fetch origin main
git rev-parse HEAD origin/main  # the same commit, twice
```

If a check fails, stop and say which one and what it printed; nothing is
changed. Then the current version, from the Makefile:

```sh
. scripts/release-lib.sh
makefile_version package/fvunlock/Makefile
```

## 2. What changed

The previous tag, and from there the commits:

```sh
git tag --list 'v*' --sort=-v:refname | head -n 1
git log --oneline <previous tag>..HEAD
```

Without a tag, the base is the last commit that touched the Makefile,
`git log -n 1 --format=%h -- package/fvunlock/Makefile`, and the card says
that this is the first tag. The entries under `## Unreleased` in
`CHANGELOG.md` count as changes too: they were written for this release.

## 3. The recommendation

Read the commits and the Unreleased entries and recommend one bump:

- `fix:` commits only → **patch**.
- New functionality → **minor**.
- A breaking change — the config format, the daemon's behaviour on the
  router, the steps on the Mac — → **major**, but minor until 1.0.
- Nothing under `package/fvunlock/files` changed while the Makefile did (a
  dependency, the description) → **-r only**.
- Only docs, tests or CI changed → recommend not releasing at all, and ask.

One line of reason next to it, as the card shows.

## 4. The card

The only stop. Print exactly this, each candidate from
`scripts/next-version.sh package/fvunlock/Makefile <bump>`, `→` on the
recommendation:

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

`<section>` is the new `CHANGELOG.md` section: a `## <version>-r<release>
- <date>` heading (today, as `YYYY-MM-DD`) over the Keep a Changelog groups
— Added, Changed, Fixed, … — in English, in the README's voice: what
changed, and what someone upgrading should do. Cover the commits since the
base and the Unreleased entries.

An interrupted release: when `git tag --list "v<current>"` is empty but
`scripts/release-notes.sh CHANGELOG.md "v<current>"` finds a section for
the Makefile's version (it exits 0), an earlier run stopped after the
bump. Offer to continue from section 6 with that commit instead of the
card — unless the commits since it changed the package, in which case
show the card as usual.

## 5. The release commit

Write the chosen `PKG_VERSION` and `PKG_RELEASE` lines into the Makefile.
In `CHANGELOG.md` the new section goes above the latest version section:
the Unreleased entries move into it, and the `## Unreleased` heading stays,
empty. In `README.md`, update the places that name the current version —
and only those: a historical mention (`upgraded from 0.1.0-r1`) stays. Look
at every hit of the old version before you change it.

```sh
git add package/fvunlock/Makefile CHANGELOG.md README.md
git commit -m "release: <version>-r<release>"
git push origin main
```

## 6. Wait for the tests

The tag waits for a green `ci` run on this commit: a tag is hard to take
back, a commit is only fixed. The run takes a few seconds to appear, so
poll for up to a minute:

```sh
gh run list --workflow ci.yml --commit "$(git rev-parse HEAD)" --json databaseId --jq '.[0].databaseId'
gh run watch <id> --exit-status
```

On red: stop, say that nothing was tagged, show the last of the failing
log, `gh run view <id> --log-failed | tail -n 40`, and say that after the
fix is on `main` the skill continues from the bump (section 4). If no run
appears within the minute, stop and say so: nothing is tagged until the
run is found and green.

## 7. The tag

Both checks before anything is pushed; the second is what the release will
show as its body:

```sh
scripts/check-release-tag.sh package/fvunlock/Makefile "v<version>-r<release>"
scripts/release-notes.sh CHANGELOG.md "v<version>-r<release>" > /dev/null
git tag -a "v<version>-r<release>" -m "fvunlock <version>-r<release>"
git push origin "v<version>-r<release>"
```

## 8. Wait for the release

The `release` workflow runs on the same commit: the tests again, the
check, the build, the release. Find and watch its run as in section 6,
with `--workflow release.yml`. Then the release must have both files:

```sh
gh release view "v<version>-r<release>" --json url,assets --jq '.url, .assets[].name'
```

`fvunlock-<version>-r<release>.apk` and its `.sha256`; the URL is the last
thing you print. On red: show the failing log as in section 6, and say how
to retry — the fix goes to `main`, then `git tag -d` the tag, push the
deletion (`git push origin :refs/tags/<tag>`), and run the skill again.

## Standing rules

- English only: the entry, the commit, the tag message.
- Never force-push.
- The card is the only stop: nothing is pushed before its ok.
