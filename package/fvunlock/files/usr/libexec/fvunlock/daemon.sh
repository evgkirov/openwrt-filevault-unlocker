#!/bin/sh
# daemon.sh - the fvunlock daemon: probe the Mac, unlock it when it waits at
# the FileVault pre-boot screen, and log what happens. Run by procd (see
# /etc/init.d/fvunlock); stdout and stderr go to syslog, so "logread -e
# fvunlock" shows every event.
#
# The loop is a plain sequence: check the configuration, probe without any
# secret, act on the result, sleep. The lock and the attempt limits live in
# unlock.sh; the probe in probe.sh.
#
# Sourcing this file defines the functions only. Started directly, it loads
# the modules next to it and runs.

# set_state NEW: move to NEW. A change is logged with the state before it;
# FAILED also says why.
set_state() {
	local old
	old=$(state_get state '-')
	[ "$old" = "$1" ] && return 0
	state_set state "$1"
	state_set since "$(now)"
	log_info "state: $1 (was $old)"
	[ "$1" = FAILED ] && log_err "state_failed: reason=$(counter_get reason none)"
	return 0
}

# handle_probe RESULT: what one probe result means for the state machine,
# for every result but LOCKED (that is handle_locked). Leaves the seconds
# to wait in NEXT_SLEEP.
#
# Every result but LOCKED shows the Mac in some other state than "waiting
# for its password", so the count of inconclusive attempts in a row starts
# over. No password is ever sent from here.
handle_probe() {
	counter_set inconsecutive 0
	[ -n "$PROBE_LIST" ] && state_set last_list "$PROBE_LIST"
	case "$1" in
	DOWN | BOOTING)
		set_state "$1"
		NEXT_SLEEP=$(get_num poll_interval 10)
		;;
	UP)
		set_state UP
		NEXT_SLEEP=$(get_num heartbeat 60)
		;;
	UNKNOWN_KEY)
		set_state UNKNOWN
		log_once "unknown_hostkey: seen=$PROBE_SEEN_FP host=$host expected_file=$hostkey_file"
		NEXT_SLEEP=$(get_num heartbeat 60)
		;;
	UNMARKED)
		set_state UNKNOWN
		log_once "unexpected_auth_methods: list=$PROBE_LIST host=$host"
		NEXT_SLEEP=$(get_num heartbeat 60)
		;;
	esac
	return 0
}

# handle_locked: the Mac advertises a password prompt. The unlock path is
# added on top of this in the next step; for now it is only watched.
handle_locked() {
	set_state LOCKED
	NEXT_SLEEP=$(get_num poll_interval 10)
}

# on_term: procd stopping the service, or the harness: let go at once.
on_term() {
	[ -n "${SLEEP_PID:-}" ] && kill "$SLEEP_PID" 2>/dev/null
	lock_release
	exit 0
}

# main_loop: probe, act, sleep, again. Never returns. Every option is read
# again on the way round, so a config edit applies without a restart.
main_loop() {
	trap on_term TERM INT
	while :; do
		if ! config_ok; then
			log_err "config: $CONFIG_ERR"
			sleep_for "$(get_num heartbeat 60)"
			continue
		fi
		probe_host > /dev/null
		if [ "$(get_opt debug 0)" = 1 ]; then
			log_info "probe: result=$PROBE_RESULT list=$PROBE_LIST"
		fi
		case "$PROBE_RESULT" in
		LOCKED) handle_locked ;;
		*) handle_probe "$PROBE_RESULT" ;;
		esac
		sleep_for "$NEXT_SLEEP"
	done
}

case "$0" in
*daemon.sh)
	cd "$(dirname "$0")" || exit 1
	. ./common.sh
	. ./probe.sh
	. ./unlock.sh
	main_loop
	;;
esac
