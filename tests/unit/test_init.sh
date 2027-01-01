# test_init.sh - tests for /etc/init.d/fvunlock. Sourced by
# tests/unit/run.sh. The init script runs under /etc/rc.common, which
# sources it before anything else; this test sources it the same way, with
# the rc.common and procd functions standing in. Only the stubs below are
# defined here; the functions of the product modules are untouched.

INIT=package/fvunlock/files/etc/init.d/fvunlock

config_load() { :; }
config_get_bool() {	# VAR SECTION OPTION DEFAULT
	eval "$1=\$TEST_ENABLED"
}
procd_open_instance() { :; }
procd_close_instance() { :; }
procd_set_param() {	# PARAM VALUE...
	PROCD_CALLS="$PROCD_CALLS
$*"
}

if [ -f "$INIT" ]; then
	. "$INIT"
else
	echo "$INIT: not found"
fi

echo "-- start_service"
TEST_ENABLED=1
PROCD_CALLS=
start_service
assert_contains "$PROCD_CALLS" "command /bin/sh /usr/libexec/fvunlock/daemon.sh" \
	"the service runs the daemon"
assert_contains "$PROCD_CALLS" "respawn 3600 5 5" \
	"the daemon is respawned when it dies"
# procd carries a service's output to syslog only when asked for it: the
# daemon logs through stdout and stderr, so without these two logread
# stays empty, whatever the daemon does.
assert_contains "$PROCD_CALLS" "stdout 1" "the daemon's stdout reaches the log"
assert_contains "$PROCD_CALLS" "stderr 1" "the daemon's stderr reaches the log"
assert_contains "700" "$(stat -c %a /var/run/fvunlock 2>/dev/null)" \
	"the state directory is created 0700"

TEST_ENABLED=0
PROCD_CALLS=
start_service
assert_eq "" "$PROCD_CALLS" "a disabled service defines no instance"
