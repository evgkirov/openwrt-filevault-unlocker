#!/bin/sh
# check-release-tag.sh - does the tag name the version the Makefile
# carries? A release is v<PKG_VERSION>-r<PKG_RELEASE>, the apk's name with
# a v; release.yml runs this before it builds anything, and the release
# skill before it tags, so a tag and a Makefile that disagree produce
# nothing. The Makefile is an argument, so a test can pass a fixture.
#
#   scripts/check-release-tag.sh package/fvunlock/Makefile v0.1.0-r2
#
# Exit 0 when they match, 1 when they do not, 2 when the version cannot be
# read or the arguments are wrong.

set -eu

usage() {
	echo "check-release-tag.sh: usage: check-release-tag.sh MAKEFILE TAG" >&2
	exit 2
}

[ $# -eq 2 ] || usage

. "$(dirname "$0")/release-lib.sh"

current=$(makefile_version "$1") || exit $?

if [ "v$current" != "$2" ]; then
	echo "check-release-tag.sh: tag $2 does not match $1: expected v$current" >&2
	exit 1
fi
