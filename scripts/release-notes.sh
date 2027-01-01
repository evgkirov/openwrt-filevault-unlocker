#!/bin/sh
# release-notes.sh - a tag's section of CHANGELOG.md, for the body of its
# GitHub Release: from after the heading to the next ## heading or the end
# of the file, the heading line left out. A section is named
# "## <version>-r<release>" or "## <version>-r<release> - <date>"; the
# tag's v is dropped, so Unreleased is a section too. release.yml runs
# this, and the release skill runs it before it tags. The file is an
# argument, so a test can pass a fixture.
#
#   scripts/release-notes.sh CHANGELOG.md v0.1.1-r1
#
# Exit 1 when there is no such section: the release then gets GitHub's
# generated notes instead.

set -eu

usage() {
	echo "release-notes.sh: usage: release-notes.sh CHANGELOG TAG" >&2
	exit 2
}

[ $# -eq 2 ] || usage

section=$(awk -v name="${2#v}" '
	/^## / { found = ($2 == name); next }
	found { print }
' "$1")

if [ -z "$section" ]; then
	echo "release-notes.sh: no section for $2 in $1" >&2
	exit 1
fi

printf '%s\n' "$section"
