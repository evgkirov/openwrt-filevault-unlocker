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
t_makefile "0. 1.0" 2
out=$(makefile_version "$WORK/t/Makefile" 2> "$WORK/t/err"); rc=$?
assert_eq "rc=2 out='' err='cannot read the version from $WORK/t/Makefile: PKG_VERSION must be X.Y.Z'" \
	"rc=$rc out='$out' err='$(cat "$WORK/t/err")'" "a space where a dot should be"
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
