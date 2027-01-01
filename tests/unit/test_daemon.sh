# test_daemon.sh - tests for the state machine of daemon.sh. Sourced by
# tests/unit/run.sh. daemon.sh starts its loop only when run directly;
# loading it here defines the functions.

load_module probe
load_module unlock
load_module daemon

# t_state: the state, the next sleep, the inconclusive count and the last
# advertised list as one string, for checks on handle_probe.
t_state() {
	printf '%s |%s |%s |%s' "$(state_get state -)" "${NEXT_SLEEP:-}" \
		"$(counter_get inconsecutive 0)" "$(state_get last_list -)"
}

# t_run NAME EXPECTED CMD...: run CMD with stdout and stderr captured and
# compare both, in one assertion.
t_run() {
	local name=$1 expected=$2
	shift 2
	"$@" > "$WORK/t/out" 2> "$WORK/t/err"
	assert_eq "$expected" "out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" "$name"
}

echo "-- set_state"
t_ready
t_run "entering a state from nothing is logged" \
	"out='fvunlock: info state: UP (was -)' err=''" set_state UP
assert_eq "UP" "$(state_get state)" "set_state stores the state"
since=$(state_get since 0)
assert_eq "yes" "$([ "$since" -gt 1600000000 ] && echo yes)" "set_state stores when the state was entered"
t_run "staying in a state is not logged again" "out='' err=''" set_state UP
assert_eq "$since" "$(state_get since 0)" "the entry time is kept while the state does not change"
t_run "a change of state is logged with both states" \
	"out='fvunlock: info state: DOWN (was UP)' err=''" set_state DOWN
counter_set reason refused
t_run "entering FAILED also logs the reason" \
	"out='fvunlock: info state: FAILED (was DOWN)' err='fvunlock: err state_failed: reason=refused'" \
	set_state FAILED

echo "-- handle_probe"
t_ready
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts" poll_interval=3 heartbeat=7 debug=1
config_ok
counter_set inconsecutive 2
PROBE_LIST=
PROBE_SEEN_FP=SHA256:abc
t_run "a foreign host key is logged with its fingerprint" \
	"out='fvunlock: info state: UNKNOWN (was -)' err='fvunlock: err unknown_hostkey: seen=SHA256:abc host=192.168.1.10 expected_file=$WORK/t/known_hosts'" \
	handle_probe UNKNOWN_KEY
assert_eq "UNKNOWN |7 |0 |-" "$(t_state)" \
	"a foreign key means UNKNOWN, a heartbeat wait, and the inconclusive count starts over"
t_run "the same foreign key is not logged again on every probe" "out='' err=''" \
	handle_probe UNKNOWN_KEY
PROBE_LIST=publickey,keyboard-interactive
t_run "an unexpected list is logged" \
	"out='' err='fvunlock: err unexpected_auth_methods: list=publickey,keyboard-interactive host=192.168.1.10'" \
	handle_probe UNMARKED
assert_eq "UNKNOWN |7 |0 |publickey,keyboard-interactive" "$(t_state)" \
	"an unexpected list means UNKNOWN, a heartbeat wait, and the list is kept"
PROBE_LIST=
t_run "a closed port is BOOTING" \
	"out='fvunlock: info state: BOOTING (was UNKNOWN)' err=''" handle_probe BOOTING
assert_eq "BOOTING |3 |0 |publickey,keyboard-interactive" "$(t_state)" \
	"BOOTING is polled every poll_interval; the last list advertised stays known"
counter_set inconsecutive 2
t_run "a Mac that is down is DOWN" \
	"out='fvunlock: info state: DOWN (was BOOTING)' err=''" handle_probe DOWN
assert_eq "DOWN |3 |0 |publickey,keyboard-interactive" "$(t_state)" \
	"DOWN is polled every poll_interval and starts the inconclusive count over"
counter_set inconsecutive 2
PROBE_LIST=keyboard-interactive
t_run "a marked Mac is UP" \
	"out='fvunlock: info state: UP (was DOWN)' err=''" handle_probe UP
assert_eq "UP |7 |0 |keyboard-interactive" "$(t_state)" \
	"UP is polled every heartbeat, and the list is kept"
