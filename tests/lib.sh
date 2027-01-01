# lib.sh - helpers for the Docker scenarios. Sourced by tests/run.sh.
# Host side: docker compose, curl and python3 (to read the fake's JSON).
# Nothing here starts, stops or probes Docker itself.

API=127.0.0.1:18080
LOG_MARK=0

compose() { docker compose -f "$TESTS_DIR/docker-compose.yml" "$@"; }

# --- the fake Mac ---------------------------------------------------------
set_mode() { curl -fsS -X POST "http://$API/mode/$1" > /dev/null; }
reset_stats() { curl -fsS -X POST "http://$API/reset" > /dev/null; }
stats() { curl -fsS "http://$API/stats"; }

# stat_passwords MODE: how many passwords the fake received in MODE.
stat_passwords() {
	stats | python3 -c 'import json, sys; print(json.load(sys.stdin)["passwords_received"].get(sys.argv[1], 0))' "$1"
}

# all_passwords: the same over every mode.
all_passwords() {
	stats | python3 -c 'import json, sys; print(sum(json.load(sys.stdin)["passwords_received"].values()))'
}

# --- the router -----------------------------------------------------------
# router_log: everything the router container wrote, stdout and stderr
# together, numbered.
router_log() { compose logs --no-log-prefix router 2> /dev/null | tr -d '\r'; }

# mark_log: remember where the log ends now; wait_for_log looks after it.
mark_log() { LOG_MARK=$(router_log | wc -l | tr -d ' '); }

log_after_mark() { router_log | awk -v mark="$LOG_MARK" 'NR > mark'; }

# wait_for_log PATTERN TIMEOUT_SECS: wait for PATTERN in the lines written
# since the last mark. On timeout prints them and returns 1.
wait_for_log() {
	deadline=$(( $(date +%s) + $2 ))
	while :; do
		if log_after_mark | grep -q -- "$1"; then return 0; fi
		[ "$(date +%s)" -lt "$deadline" ] || break
		sleep 0.5
	done
	echo "timed out after ${2}s waiting for: $1" >&2
	log_after_mark | tail -n 40 >&2
	return 1
}

# start_daemon: the daemon's stdout and stderr go to the container's own, so
# that compose logs (and so router_log) have them.
start_daemon() {
	compose exec -d router sh -c \
		'exec sh /pkg/usr/libexec/fvunlock/daemon.sh >>/proc/1/fd/1 2>>/proc/1/fd/2'
}

stop_daemon() {
	compose exec -T router pkill -f daemon.sh > /dev/null 2>&1 || true
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		compose exec -T router pgrep -f daemon.sh > /dev/null 2>&1 || return 0
		sleep 0.5
	done
}

# restart_router: a fresh container, no state, the daemon started, the log
# marked just before the daemon's first line.
restart_router() {
	compose restart router > /dev/null 2>&1
	router_sh 'rm -rf /var/run/fvunlock'
	mark_log
	start_daemon
}

# cli ARGS...: the fvunlock CLI on the router.
cli() { compose exec -T router fvunlock "$@"; }

# router_sh COMMAND: a shell command on the router.
router_sh() { compose exec -T router sh -c "$1"; }
