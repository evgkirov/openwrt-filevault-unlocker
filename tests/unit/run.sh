#!/bin/sh
# Unit test runner for fvunlock: shell functions only, no network, no ssh.
# Runs under the shell it is started with; use BusyBox ash, the shell of an
# OpenWrt router:
#   docker run --rm -v "$PWD:/src" -w /src alpine:3.21 sh tests/unit/run.sh
# Arguments name test files to run (sh tests/unit/run.sh common); without
# them every tests/unit/test_*.sh runs.

umask 022
cd "$(dirname "$0")/../.." || exit 2
UNIT=tests/unit
LIB=package/fvunlock/files/usr/libexec/fvunlock
WORK=$(mktemp -d) || exit 2
trap 'rm -rf "$WORK"' EXIT
ORIG_PATH=$PATH
FAILURES=0

. "$UNIT/assert.sh"

# Every shell file must parse under ash before anything runs.
for f in $(find tests package scripts -name '*.sh' -not -path '*/.runtime/*' 2>/dev/null | sort) \
	package/fvunlock/files/usr/bin/* package/fvunlock/files/etc/init.d/*; do
	[ -f "$f" ] || continue
	if ! sh -n "$f" 2> "$WORK/syntax.err"; then
		FAILURES=$((FAILURES + 1))
		echo "FAIL syntax: $f: $(cat "$WORK/syntax.err")"
	fi
done

# common.sh is needed by every module.
if [ -f "$LIB/common.sh" ]; then . "$LIB/common.sh"; else echo "common.sh: not found"; fi

for t in "$UNIT"/test_*.sh; do
	[ -e "$t" ] || continue
	if [ $# -gt 0 ]; then
		skip=1
		for name in "$@"; do
			[ "$t" = "$UNIT/test_$name.sh" ] && skip=0
		done
		[ "$skip" = 0 ] || continue
	fi
	echo "== $(basename "$t")"
	. "$t"
done

echo "$FAILURES failed"
[ "$FAILURES" -eq 0 ]
