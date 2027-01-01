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
