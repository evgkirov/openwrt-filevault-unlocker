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

# t_locked_ready: t_ready with the attempt options set short, so that a
# hang or a backoff in a unit test costs no time.
t_locked_ready() {
	t_ready
	t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
		"hostkey_file=$WORK/t/known_hosts" poll_interval=2 heartbeat=9 \
		post_unlock_wait=1 boot_timeout=4 unlock_timeout=2
	config_ok
	t_sshpass_stub
	FAKE_SSH_SLEEP=
	export FAKE_SSH_SLEEP
}

echo "-- handle_locked: the limits and the backoff"
t_locked_ready
counter_set attempts 3
counter_set reason refused
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: System successfully unlocked."
export FAKE_SSH_OUT
t_run "a FAILED daemon makes no attempt" \
	"out='fvunlock: info state: FAILED (was -)' err='fvunlock: err state_failed: reason=refused'" \
	handle_locked
assert_eq "9 |none |" "$NEXT_SLEEP |$(counter_get last_unlock none) |$(cat "$STUB_DIR/sshpass.args" 2> /dev/null)" \
	"FAILED waits a heartbeat and never runs an attempt"
t_locked_ready
counter_set next_try "$(( $(now) + 100 ))"
t_run "before next_try no attempt is made" "out='fvunlock: info state: LOCKED (was -)' err=''" \
	handle_locked
assert_eq "2 |none |" "$NEXT_SLEEP |$(counter_get last_unlock none) |$(cat "$STUB_DIR/sshpass.args" 2> /dev/null)" \
	"the backoff holds the attempt back"

echo "-- handle_locked: an unlock, and what follows"
t_locked_ready
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: System successfully unlocked.
Connection to 192.168.1.10 closed by remote host."
export FAKE_SSH_OUT
t_run "an unlocked Mac is recorded and waited for" \
	"out='fvunlock: info state: UNLOCKING (was -)
fvunlock: info unlocked: host=192.168.1.10 user=unlockuser
fvunlock: info state: POST_UNLOCK_WAIT (was UNLOCKING)' err=''" handle_locked
assert_eq "POST_UNLOCK_WAIT |0 |1" "$(state_get state) |$NEXT_SLEEP |$(state_get await_up)" \
	"after an unlock the state waits for the boot, and the next probe follows at once"
[ -e "$FVUNLOCK_STATE_DIR/lock" ]
assert_eq 1 $? "the lock is released after the attempt"
PROBE_LIST=
t_run "BOOTING after an unlock is logged as the boot" \
	"out='fvunlock: info state: BOOTING (was POST_UNLOCK_WAIT)' err=''" handle_probe BOOTING
assert_eq 1 "$(state_get await_up)" "still waiting for UP"
PROBE_LIST=keyboard-interactive
t_run "UP after an unlock is the state_up event" \
	"out='fvunlock: info state_up: host=192.168.1.10
fvunlock: info state: UP (was BOOTING)' err=''" handle_probe UP
assert_eq "" "$(state_get await_up)" "the wait for UP is over"
t_run "UP without an unlock is just UP" "out='' err=''" handle_probe UP

echo "-- boot_timeout"
t_locked_ready
counter_set last_unlock "$(( $(now) - 10 ))"
state_set await_up 1
set_state POST_UNLOCK_WAIT > /dev/null
t_run "no UP within boot_timeout is boot_timeout" \
	"out='fvunlock: info state: BOOTING (was POST_UNLOCK_WAIT)' err='fvunlock: warn boot_timeout: waited=4s host=192.168.1.10'" \
	handle_probe BOOTING
assert_eq "" "$(state_get await_up)" "the wait is over once boot_timeout was logged"
set_state POST_UNLOCK_WAIT > /dev/null
t_run "boot_timeout is logged once per unlock" "out='fvunlock: info state: BOOTING (was POST_UNLOCK_WAIT)' err=''" \
	handle_probe BOOTING
PROBE_LIST=keyboard-interactive
t_run "UP after boot_timeout is a plain transition" "out='fvunlock: info state: UP (was BOOTING)' err=''" \
	handle_probe UP

echo "-- handle_locked: refusals, hangs, foreign keys, a busy lock"
t_locked_ready
FAKE_SSH_OUT="$(printf '(unlockuser@192.168.1.10) Password: Permission denied, please try again.\nunlockuser@192.168.1.10: Permission denied (keyboard-interactive).')"
export FAKE_SSH_OUT
t_run "a refusal is counted and the state returns to LOCKED" \
	"out='fvunlock: info state: UNLOCKING (was -)
fvunlock: info state: LOCKED (was UNLOCKING)' err='fvunlock: warn unlock_failed: attempts=1/3 host=192.168.1.10'" \
	handle_locked
assert_eq "1 |2 |yes" "$(counter_get attempts 0) |$NEXT_SLEEP |$([ "$(counter_get next_try 0)" -gt "$(now)" ] && echo yes)" \
	"a refusal sets the next try by the backoff"
counter_set next_try 0
handle_locked > "$WORK/t/out" 2> "$WORK/t/err"
counter_set next_try 0
t_run "the third refusal in a row is FAILED" \
	"out='fvunlock: info state: UNLOCKING (was LOCKED)
fvunlock: info state: FAILED (was UNLOCKING)' err='fvunlock: warn unlock_failed: attempts=3/3 host=192.168.1.10
fvunlock: err state_failed: reason=refused'" handle_locked
assert_eq "FAILED |2" "$(state_get state) |$NEXT_SLEEP" "FAILED is left to the heartbeat on the next probe"

t_locked_ready
FAKE_SSH_OUT="$(printf '(unlockuser@192.168.1.10) Password: Connection closed by 192.168.1.10 port 22')"
export FAKE_SSH_OUT
t_run "a dropped attempt is inconclusive and the state returns to LOCKED" \
	"out='fvunlock: info state: UNLOCKING (was -)
fvunlock: info state: LOCKED (was UNLOCKING)' err='fvunlock: warn unlock_inconclusive: inconsecutive=1/3 hint=if the Mac is booted, its sshd_config.d drop-in is missing'" \
	handle_locked
assert_eq "0 |1" "$(counter_get attempts 0) |$(counter_get inconsecutive 0)" "an inconclusive attempt is not a refusal"

t_locked_ready
FAKE_SSH_OUT="Host key verification failed."
export FAKE_SSH_OUT
t_run "a foreign key during an attempt sends nothing and says so" \
	"out='fvunlock: info state: UNLOCKING (was -)
fvunlock: info unlock_not_sent: host=192.168.1.10
fvunlock: info state: LOCKED (was UNLOCKING)' err='fvunlock: err unknown_hostkey: seen=unknown host=192.168.1.10 expected_file=$WORK/t/known_hosts'" \
	handle_locked
assert_eq "0 |0" "$(counter_get attempts 0) |$(counter_get inconclusive 0)" "nothing was sent, nothing was counted"

t_locked_ready
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: "
FAKE_SSH_SLEEP=30
export FAKE_SSH_OUT FAKE_SSH_SLEEP
start=$(date +%s)
t_run "a hanging attempt ends as inconclusive after unlock_timeout" \
	"out='fvunlock: info state: UNLOCKING (was -)
fvunlock: info state: LOCKED (was UNLOCKING)' err='fvunlock: warn unlock_inconclusive: inconsecutive=1/3 hint=if the Mac is booted, its sshd_config.d drop-in is missing'" \
	handle_locked
elapsed=$(( $(date +%s) - start ))
assert_eq "yes" "$([ "$elapsed" -ge 2 ] && [ "$elapsed" -le 5 ] && echo yes)" \
	"unlock_timeout ends the hang (took ${elapsed}s)"

t_locked_ready
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: System successfully unlocked."
export FAKE_SSH_OUT
lock_acquire
t_run "a busy lock means no attempt from the daemon" "out='fvunlock: info state: UNLOCKING (was -)' err=''" \
	handle_locked
assert_eq "2 |none |" "$NEXT_SLEEP |$(counter_get last_unlock none) |$(cat "$STUB_DIR/sshpass.args" 2> /dev/null)" \
	"a busy lock is polled again, nothing is sent"
lock_release
