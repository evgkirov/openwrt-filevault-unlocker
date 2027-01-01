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
