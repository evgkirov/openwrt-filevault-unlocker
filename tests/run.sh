#!/bin/sh
# Integration scenarios for fvunlock: the package's shell code runs in an
# Alpine "router" container with the real OpenSSH client and sshpass,
# against the paramiko "fake Mac", both in Docker Compose. Nothing here
# touches a real router or a real Mac.
#
#   sh tests/run.sh              every scenario, in order
#   sh tests/run.sh NAME...      the named scenarios
#   sh tests/run.sh down         stop and remove the containers
#
# Containers stay up after a run, so a scenario can be rerun on its own.
# Every scenario starts from the pristine test.conf, password and
# known_hosts, and from a reset fake.

cd "$(dirname "$0")" || exit 2
TESTS_DIR=$PWD
. ./lib.sh

RUNTIME=$TESTS_DIR/.runtime
ETC=$RUNTIME/etc-fvunlock
SCENARIOS="fake_lists fake_unlock_output booted_no_password down_no_attempt closed_is_booting unknown_key_no_password unmarked_no_password config_error_recovers unlock_clean wrong_password_failed drop_then_retry hang_timeout booted_unmarked_cap no_secret_leak fresh_start_booted"

# --- checks ---------------------------------------------------------------
# Each runs inside a scenario's subshell; a failed one ends the scenario.
fail() {
	echo "  FAIL $*" >&2
	exit 1
}
expect_contains() {	# HAYSTACK NEEDLE NAME
	case "$1" in
	*"$2"*) echo "  ok $3" ;;
	*) fail "$3: expected '$1' to contain '$2'" ;;
	esac
}
expect_lacks() {	# HAYSTACK NEEDLE NAME
	case "$1" in
	*"$2"*) fail "$3: expected '$1' not to contain '$2'" ;;
	*) echo "  ok $3" ;;
	esac
}
expect_eq() {	# ACTUAL EXPECTED NAME
	[ "$1" = "$2" ] && echo "  ok $3" || fail "$3: expected '$2', got '$1'"
}
expect_le() {	# VALUE LIMIT NAME
	[ "$1" -le "$2" ] && echo "  ok $3" || fail "$3: expected at most $2, got $1"
}

# --- setup ----------------------------------------------------------------
# install_file SRC DEST: replace DEST atomically (write beside it, rename).
# The daemon re-reads its files on every iteration; an in-place rewrite
# would let it see an empty or half-written file for a moment.
install_file() {
	cp "$1" "$2.fvunlock.tmp" || return 1
	chmod 600 "$2.fvunlock.tmp" || return 1
	mv "$2.fvunlock.tmp" "$2"
}

restore_files() {
	mkdir -p "$ETC"
	install_file router/test.conf "$ETC/test.conf" || return 1
	install_file router/password "$ETC/password" || return 1
	install_file "$RUNTIME/known_hosts.master" "$ETC/known_hosts" || return 1
}

prepare() {
	compose up -d --build || exit 1
	# The fake's pinned host key is baked into its image: read it once.
	printf 'fake %s\n' "$(compose exec -T fake cat /keys/host.pub)" > "$RUNTIME/known_hosts.master"
	restore_files
	n=0
	until curl -fsS "http://$API/stats" > /dev/null 2>&1; do
		n=$((n + 1))
		[ "$n" -lt 40 ] || {
			echo "the fake's control API did not come up" >&2
			compose logs --no-log-prefix fake | tail -n 20 >&2
			exit 1
		}
		sleep 0.5
	done
	# No daemon left over from an earlier run or scenario: every scenario
	# starts its own.
	stop_daemon
	set_mode booted
}

# --- the probe and the attempt, by hand -----------------------------------
# Exactly what probe.sh and unlock.sh run, against the fake.

PROBE='ssh -F /dev/null -N -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/etc/fvunlock/known_hosts -o GlobalKnownHostsFile=/dev/null -o HostKeyAlgorithms=ssh-ed25519 -o PubkeyAuthentication=no -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o ConnectTimeout=5 -o ConnectionAttempts=1 -o UpdateHostKeys=no -o ControlMaster=no -o ControlPath=none -o LogLevel=ERROR unlockuser@fake 2>&1'

ATTEMPT='. /pkg/usr/libexec/fvunlock/common.sh && . /pkg/usr/libexec/fvunlock/probe.sh && . /pkg/usr/libexec/fvunlock/unlock.sh && host=fake user=unlockuser password_file=/etc/fvunlock/password hostkey_file=/etc/fvunlock/known_hosts && unlock_run; echo "outcome=$ATTEMPT_OUTCOME"'

# What the real client reads out of the fake's refusal, mode by mode.
scenario_fake_lists() {
	set_mode booted
	expect_contains "$(router_sh "$PROBE")" "Permission denied (keyboard-interactive)." \
		"booted: the marker list"
	set_mode preboot
	expect_contains "$(router_sh "$PROBE")" \
		"Permission denied (publickey,password,keyboard-interactive)." \
		"preboot: the default list"
	set_mode unknown-key
	expect_contains "$(router_sh "$PROBE")" "Host key verification failed." \
		"unknown-key: refused before any prompt"
	set_mode closed
	sleep 1
	expect_contains "$(router_sh "$PROBE")" "Connection refused" "closed: nothing listens"
}

# What the real client, fed by the real sshpass, gets out of an attempt.
scenario_fake_unlock_output() {
	set_mode preboot
	sleep 1
	out=$(router_sh "$ATTEMPT" 2>&1)
	expect_contains "$out" "System successfully unlocked." "preboot: the unlock message"
	expect_contains "$out" "outcome=UNLOCKED" "preboot: UNLOCKED"
	sleep 3	# the fake finishes booting
	set_mode preboot-drop
	sleep 1
	out=$(router_sh "$ATTEMPT" 2>&1)
	expect_contains "$out" "Password:" "preboot-drop: the prompt was seen"
	expect_lacks "$out" "successfully" "preboot-drop: no unlock message"
	expect_contains "$out" "outcome=INCONCLUSIVE" "preboot-drop: INCONCLUSIVE"
	set_mode preboot-hang
	sleep 1
	start=$(date +%s)
	out=$(router_sh "$ATTEMPT" 2>&1)
	elapsed=$(( $(date +%s) - start ))
	expect_contains "$out" "outcome=INCONCLUSIVE" "preboot-hang: INCONCLUSIVE"
	expect_le "$elapsed" 8 "preboot-hang: unlock_timeout ends the hang (took ${elapsed}s)"
}

# --- the daemon: what the probe makes of the Mac ---------------------------
# Every scenario starts the daemon on a fresh router (restart_router) and
# expects no password unless the Mac is positively at pre-boot.

scenario_booted_no_password() {
	set_mode booted
	restart_router
	wait_for_log 'state: UP' 30
	expect_eq "$(all_passwords)" 0 "booted: the daemon sends no password"
}

scenario_down_no_attempt() {
	restart_router
	# An address nobody answers: the Mac is off.
	sed "s/^host=.*/host='172.30.0.250'/" router/test.conf > "$ETC/hostless.conf"
	install_file "$ETC/hostless.conf" "$ETC/test.conf"
	mark_log
	wait_for_log 'state: DOWN' 30
	install_file router/test.conf "$ETC/test.conf"
	wait_for_log 'state: UP' 30
	expect_eq "$(all_passwords)" 0 "down: the daemon attempts nothing"
}

scenario_closed_is_booting() {
	set_mode closed
	restart_router
	wait_for_log 'state: BOOTING' 30
	set_mode booted
	wait_for_log 'state: UP (was BOOTING)' 30
	expect_eq "$(all_passwords)" 0 "closed: the daemon sends no password"
}

scenario_unknown_key_no_password() {
	set_mode unknown-key
	restart_router
	wait_for_log 'err unknown_hostkey: seen=SHA256:' 30
	set_mode booted
	wait_for_log 'state: UP (was UNKNOWN)' 30
	expect_eq "$(all_passwords)" 0 "unknown key: the daemon sends no password"
}

scenario_unmarked_no_password() {
	set_mode unmarked
	restart_router
	wait_for_log 'unexpected_auth_methods: list=publickey,keyboard-interactive' 30
	expect_eq "$(all_passwords)" 0 "unmarked: the daemon sends no password"
	set_mode booted
}

scenario_config_error_recovers() {
	set_mode booted
	rm "$ETC/known_hosts"
	restart_router
	wait_for_log 'err config: host key file missing' 30
	install_file "$RUNTIME/known_hosts.master" "$ETC/known_hosts"
	wait_for_log 'state: UP' 30
}

# --- the daemon: the unlock path -------------------------------------------
# Only a Mac that advertises a password prompt gets one, and the attempt
# limits and timeouts bound what can go wrong.

scenario_unlock_clean() {
	set_mode closed
	reset_stats
	restart_router
	set_mode preboot
	mark_log
	wait_for_log 'info unlocked:' 30
	wait_for_log 'state: BOOTING' 15
	wait_for_log 'state_up:' 20
	expect_eq 1 "$(stat_passwords preboot)" "unlock_clean: one password unlocked the Mac"
}

scenario_wrong_password_failed() {
	set_mode booted
	printf 'wrong\n' > "$ETC/wrong-password"
	install_file "$ETC/wrong-password" "$ETC/password"
	reset_stats
	restart_router
	set_mode preboot
	mark_log
	wait_for_log 'err state_failed: reason=refused' 40
	expect_eq 3 "$(stat_passwords preboot)" "wrong password: exactly max_attempts refusals, then FAILED"
	install_file router/password "$ETC/password"
	set_mode booted
}

scenario_drop_then_retry() {
	# A backoff longer than the poll keeps a third attempt from starting
	# before the mode is switched below (the daemon reads the config live).
	sed "s/^retry_backoff=.*/retry_backoff='5'/" router/test.conf > "$ETC/backoff.conf"
	install_file "$ETC/backoff.conf" "$ETC/test.conf"
	set_mode preboot-drop
	reset_stats
	restart_router
	mark_log
	wait_for_log 'unlock_inconclusive: inconsecutive=2/3' 30
	expect_eq 2 "$(stat_passwords preboot-drop)" "drop: two dropped attempts, two passwords"
	expect_lacks "$(log_after_mark)" "unlock_failed" "drop: an inconclusive attempt is not a refusal"
	set_mode preboot
	wait_for_log 'info unlocked:' 20
}

scenario_hang_timeout() {
	set_mode preboot-hang
	restart_router
	mark_log
	wait_for_log 'warn unlock_inconclusive' 12
}

scenario_booted_unmarked_cap() {
	set_mode booted-unmarked
	reset_stats
	restart_router
	mark_log
	wait_for_log 'err state_failed: reason=inconclusive' 40
	expect_eq 3 "$(stat_passwords booted-unmarked)" \
		"booted without the drop-in: exactly max_inconclusive attempts, then FAILED"
	sleep 5
	expect_eq 3 "$(stat_passwords booted-unmarked)" "booted without the drop-in: FAILED stops the attempts"
}

scenario_no_secret_leak() {
	set_mode preboot-hang
	restart_router
	mark_log
	wait_for_log 'warn unlock_inconclusive' 12
	# The next attempt is under way now; a hang lasts unlock_timeout.
	sleep 3
	ps_out=$(router_sh 'ps -o args')
	expect_contains "$ps_out" "sshpass -v -f /etc/fvunlock/password" \
		"no leak: ps shows the password file, not the password"
	expect_lacks "$ps_out" "$(cat router/password)" "no leak: the password is on no command line"
	set_mode preboot
	wait_for_log 'info unlocked:' 20
	expect_lacks "$(router_log)" "$(cat router/password)" "no leak: the password is in no log line"
}

scenario_fresh_start_booted() {
	set_mode booted
	restart_router
	wait_for_log 'state: UP' 30
	expect_lacks "$(log_after_mark)" "unlocked" "fresh start: a booted Mac is left alone"
}

# --- runner ---------------------------------------------------------------
if [ "${1:-}" = down ]; then
	compose down -v
	exit 0
fi

mkdir -p "$RUNTIME"
prepare

[ $# -gt 0 ] || set -- $SCENARIOS
for name in "$@"; do
	type "scenario_$name" > /dev/null 2>&1 || {
		echo "no scenario named $name" >&2
		exit 2
	}
	echo "-- $name"
	restore_files
	reset_stats
	set_mode booted
	( set -e; "scenario_$name" )
	rc=$?
	stop_daemon
	set_mode booted
	if [ "$rc" -eq 0 ]; then
		echo "ok $name"
	else
		echo "FAIL $name"
		echo "--- last router log lines:" >&2
		router_log | tail -n 40 >&2
		echo "containers are still up; stop them with: sh tests/run.sh down" >&2
		exit 1
	fi
done

echo "all scenarios passed; containers are still up, stop them with: sh tests/run.sh down"
