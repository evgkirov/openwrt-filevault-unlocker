# release-lib.sh - the one reader of the package's version: PKG_VERSION and
# PKG_RELEASE from the OpenWrt Makefile, named the way the apk is. Sourced
# by next-version.sh and check-release-tag.sh, and by the tests; never run.
#
# makefile_version MAKEFILE: print <PKG_VERSION>-r<PKG_RELEASE>. On a
# missing file, a PKG_VERSION that is not X.Y.Z (each part 0 or a number
# without a leading zero, which shell arithmetic would read as octal) or a
# PKG_RELEASE that is not a number, a missing line counting as neither:
# nothing on stdout, the reason on stderr, return 2 — a return, not an
# exit, so a test can source this file and call it.

makefile_version() {
	makefile=$1
	if [ ! -f "$makefile" ]; then
		echo "cannot read the version from $makefile: no such file" >&2
		return 2
	fi
	version=$(sed -n 's/^PKG_VERSION:=//p' "$makefile")
	release=$(sed -n 's/^PKG_RELEASE:=//p' "$makefile")
	case "$version" in
	*[!0-9.]*)
		echo "cannot read the version from $makefile: PKG_VERSION must be X.Y.Z" >&2
		return 2
		;;
	esac
	set -- $(printf '%s\n' "$version" | tr '.' ' ')
	if [ $# -ne 3 ]; then
		echo "cannot read the version from $makefile: PKG_VERSION must be X.Y.Z" >&2
		return 2
	fi
	for part in "$@"; do
		case "$part" in
		*[!0-9]* | 0[0-9]*)
			echo "cannot read the version from $makefile: PKG_VERSION must be X.Y.Z" >&2
			return 2
			;;
		esac
	done
	case "$release" in
	'' | *[!0-9]*)
		echo "cannot read the version from $makefile: PKG_RELEASE must be a number" >&2
		return 2
		;;
	esac
	printf '%s-r%s\n' "$version" "$release"
}
