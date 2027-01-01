#!/bin/sh
# next-version.sh - the version a release would carry, from the OpenWrt
# Makefile and the kind of bump:
#
#   scripts/next-version.sh package/fvunlock/Makefile patch   0.1.1-r1
#   scripts/next-version.sh package/fvunlock/Makefile minor   0.2.0-r1
#   scripts/next-version.sh package/fvunlock/Makefile major   1.0.0-r1
#   scripts/next-version.sh package/fvunlock/Makefile r       0.1.0-r3
#
# from 0.1.0-r2. Any version bump starts the release at 1 again; r bumps
# the release of the same version. The Makefile is an argument, so a test
# can pass a fixture. Prints <version>-r<release>: the tag's name, without
# its v.

set -eu

usage() {
	echo "next-version.sh: usage: next-version.sh MAKEFILE patch|minor|major|r" >&2
	exit 2
}

[ $# -eq 2 ] || usage

. "$(dirname "$0")/release-lib.sh"

current=$(makefile_version "$1") || exit $?
version=${current%-r*}
release=${current##*-r}
x=${version%%.*}
rest=${version#*.}
y=${rest%%.*}
z=${rest#*.}

case "$2" in
patch) z=$((z + 1)) ;;
minor) y=$((y + 1)); z=0 ;;
major) x=$((x + 1)); y=0; z=0 ;;
r) release=$((release + 1)) ;;
*) usage ;;
esac
[ "$2" = r ] || release=1

printf '%s.%s.%s-r%s\n' "$x" "$y" "$z" "$release"
