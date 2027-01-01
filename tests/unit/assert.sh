# assert.sh - assertions and fixtures for the fvunlock unit tests.
# Sourced by tests/unit/run.sh into its shell; every test_*.sh runs in that
# same shell, so FAILURES survives. Nothing here ships with the package.

FAILURES=0

# assert_eq EXPECTED ACTUAL [NAME]: one behavior, compared as one string.
assert_eq() {
	if [ "$1" = "$2" ]; then
		echo "ok ${3:-assert_eq}"
	else
		FAILURES=$((FAILURES + 1))
		echo "FAIL ${3:-assert_eq}: expected '$1', got '$2'"
	fi
}

# assert_contains HAYSTACK NEEDLE [NAME]
assert_contains() {
	case "$1" in
	*"$2"*) echo "ok ${3:-assert_contains}" ;;
	*)
		FAILURES=$((FAILURES + 1))
		echo "FAIL ${3:-assert_contains}: expected '$1' to contain '$2'"
		;;
	esac
}

# test_begin: a clean slate for one group of checks: an empty config file
# (FVUNLOCK_CONF), an empty state directory (FVUNLOCK_STATE_DIR) and the
# PATH the runner started with.
test_begin() {
	rm -rf "$WORK/t"
	mkdir -p "$WORK/t/state" "$WORK/t/etc"
	: > "$WORK/t/etc/conf"
	FVUNLOCK_CONF="$WORK/t/etc/conf"
	FVUNLOCK_STATE_DIR="$WORK/t/state"
	PATH="$ORIG_PATH"
}

# stub_tools [TOOL...]: empty stand-ins for ssh tools on PATH (by default
# ssh, sshpass, ssh-keyscan and ssh-keygen), for tests of code that only
# looks the tools up and never runs them.
stub_tools() {
	mkdir -p "$WORK/t/bin"
	[ $# -gt 0 ] || set -- ssh sshpass ssh-keyscan ssh-keygen
	for tool in "$@"; do
		printf '#!/bin/sh\nexit 0\n' > "$WORK/t/bin/$tool"
		chmod +x "$WORK/t/bin/$tool"
	done
	PATH="$WORK/t/bin:$ORIG_PATH"
}

# t_conf KEY=VALUE...: write exactly these options to the config file.
t_conf() {
	: > "$FVUNLOCK_CONF"
	for kv in "$@"; do
		printf "%s='%s'\n" "${kv%%=*}" "${kv#*=}" >> "$FVUNLOCK_CONF"
	done
}

# load_module NAME: source the product module NAME.sh from the package. A
# module that does not exist yet is reported; the tests that need it then
# fail on "not found" instead of aborting the runner.
load_module() {
	if [ -f "$LIB/$1.sh" ]; then
		. "$LIB/$1.sh"
	else
		echo "$1.sh: not found"
	fi
}
