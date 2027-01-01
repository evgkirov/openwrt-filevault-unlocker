# common.sh - configuration, logging, state, lock and timeout helpers for
# fvunlock. Sourced by every module (daemon.sh, probe.sh, unlock.sh and the
# CLI); it defines functions only. BusyBox ash 1.36 compatible: no arrays,
# no [[, `local` is allowed.

# --- configuration --------------------------------------------------------

# get_opt NAME DEFAULT: the configured value of option NAME, or DEFAULT.
# From UCI (fvunlock.main.NAME) unless FVUNLOCK_CONF names a file of
# NAME='value' lines instead; that variable is the one test hook in the
# product.
get_opt() {
	local value
	if [ -n "${FVUNLOCK_CONF:-}" ]; then
		value=$(sed -n "s/^$1='\(.*\)'$/\1/p" "$FVUNLOCK_CONF" 2>/dev/null)
	else
		value=$(uci -q get "fvunlock.main.$1" 2>/dev/null)
	fi
	if [ -n "$value" ]; then printf '%s\n' "$value"; else printf '%s\n' "$2"; fi
}

# get_num NAME DEFAULT: option NAME as a positive integer, or DEFAULT when
# it is unset, not a number or zero.
get_num() {
	local value
	value=$(get_opt "$1" "$2")
	case "$value" in
	'' | 0 | *[!0-9]*) printf '%s\n' "$2" ;;
	*) printf '%s\n' "$value" ;;
	esac
}

# conf_set KEY VALUE: store option KEY in the configuration.
conf_set() {
	local tmp line replaced
	if [ -n "${FVUNLOCK_CONF:-}" ]; then
		tmp="$FVUNLOCK_CONF.tmp.$$"
		replaced=0
		if [ -f "$FVUNLOCK_CONF" ]; then
			while IFS= read -r line || [ -n "$line" ]; do
				if [ "$replaced" = 0 ] && [ "${line%%=*}" = "$1" ]; then
					printf "%s='%s'\n" "$1" "$2"
					replaced=1
				else
					printf '%s\n' "$line"
				fi
			done < "$FVUNLOCK_CONF" > "$tmp"
		fi
		[ "$replaced" = 1 ] || printf "%s='%s'\n" "$1" "$2" >> "$tmp"
		mv "$tmp" "$FVUNLOCK_CONF"
	else
		uci -q show fvunlock.main >/dev/null 2>&1 || uci -q set fvunlock.main=fvunlock
		uci -q set "fvunlock.main.$1=$2" && uci -q commit fvunlock
	fi
}

# now: seconds since the epoch.
now() { date +%s; }

# --- logging --------------------------------------------------------------
# One line per event: "fvunlock: info|warn|err <event>: <detail>". procd
# forwards stdout and stderr to syslog, so logread -e fvunlock shows them.

log_info() { printf 'fvunlock: info %s\n' "$*"; }
log_warn() { printf 'fvunlock: warn %s\n' "$*" >&2; }
log_err() { printf 'fvunlock: err %s\n' "$*" >&2; }

# log_masked OUTPUT PASSWORD_FILE: OUTPUT with every occurrence of the
# password (the first line of PASSWORD_FILE) replaced by ***. awk reads the
# password from the file itself; it never becomes a shell variable. index()
# is used instead of a regular expression, so a password made of regex
# characters is replaced as well. Carriage returns and empty lines are
# dropped, so that each line can be logged on its own.
log_masked() {
	printf '%s\n' "$1" | awk -v pwfile="$2" '
		BEGIN { pw = ""; getline pw < pwfile; sub(/\r$/, "", pw) }
		{
			sub(/\r$/, "")
			if ($0 == "") next
			if (pw != "") {
				out = ""
				while ((i = index($0, pw)) > 0) {
					out = out substr($0, 1, i - 1) "***"
					$0 = substr($0, i + length(pw))
				}
				$0 = out $0
			}
			print
		}'
}

# log_debug OUTPUT: with debug=1, every line of OUTPUT, masked, as its own
# "ssh: <line>" info line, on stderr: the attempt runs inside a captured
# substitution, and this way its debug lines still reach the log.
log_debug() {
	local line
	[ "$(get_opt debug 0)" = 1 ] || return 0
	log_masked "$1" "$(get_opt password_file '')" | while IFS= read -r line; do
		printf 'fvunlock: info ssh: %s\n' "$line" >&2
	done
}

# log_once LINE: log_err LINE, unless it is the last line log_once wrote.
# The daemon repeats a probe every few seconds; an error that is still
# there should fill the log once per occurrence, not once per probe.
log_once() {
	[ "$(state_get last_event)" = "$1" ] && return 0
	log_err "$1"
	state_set last_event "$1"
}

# --- state ----------------------------------------------------------------
# Everything below lives under $FVUNLOCK_STATE_DIR (tmpfs on the router, so
# a reboot starts clean): "state" for the state machine, "counters" for the
# attempt bookkeeping, "lock" for the single-writer lock. Files hold one
# KEY=VALUE per line; writes go through a temporary file and mv.

# state_dir_init: make sure the state directory exists, mode 0700, and set
# STATE_DIR.
state_dir_init() {
	STATE_DIR=${FVUNLOCK_STATE_DIR:-/var/run/fvunlock}
	mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"
}

# kv_get FILE KEY [DEFAULT]
kv_get() {
	local line
	[ -f "$1" ] || { printf '%s\n' "$3"; return 0; }
	while IFS= read -r line || [ -n "$line" ]; do
		[ "${line%%=*}" = "$2" ] || continue
		printf '%s\n' "${line#*=}"
		return 0
	done < "$1"
	printf '%s\n' "$3"
}

# kv_set FILE KEY VALUE
kv_set() {
	local tmp line
	tmp="$1.tmp.$$"
	if [ -f "$1" ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			[ "${line%%=*}" = "$2" ] || printf '%s\n' "$line"
		done < "$1" > "$tmp"
	fi
	printf '%s=%s\n' "$2" "$3" >> "$tmp"
	chmod 600 "$tmp"
	mv "$tmp" "$1"
}

state_get() { kv_get "${FVUNLOCK_STATE_DIR:-/var/run/fvunlock}/state" "$@"; }
state_set() { state_dir_init && kv_set "$STATE_DIR/state" "$1" "$2"; }
counter_get() { kv_get "${FVUNLOCK_STATE_DIR:-/var/run/fvunlock}/counters" "$@"; }
counter_set() { state_dir_init && kv_set "$STATE_DIR/counters" "$1" "$2"; }

# --- lock -----------------------------------------------------------------

# lock_acquire: 0 with the lock held, or 1 when a live process holds it.
# A lock whose owner is dead (a crash) is stolen.
lock_acquire() {
	local owner
	state_dir_init || return 1
	if mkdir "$STATE_DIR/lock" 2>/dev/null; then
		echo "$$" > "$STATE_DIR/lock/pid"
		return 0
	fi
	owner=$(cat "$STATE_DIR/lock/pid" 2>/dev/null)
	case "$owner" in '' | 0 | *[!0-9]*) owner=0 ;; esac
	if [ "$owner" -ne 0 ] && kill -0 "$owner" 2>/dev/null; then
		return 1
	fi
	rm -rf "$STATE_DIR/lock"
	mkdir "$STATE_DIR/lock" 2>/dev/null || return 1
	echo "$$" > "$STATE_DIR/lock/pid"
	return 0
}

lock_release() { rm -rf "${FVUNLOCK_STATE_DIR:-/var/run/fvunlock}/lock"; }

# --- sleeping and timeouts ------------------------------------------------

# sleep_for SECS: a sleep that a trapped TERM interrupts at once (a plain
# foreground sleep would only let the trap run once it ends).
sleep_for() {
	sleep "$1" &
	SLEEP_PID=$!
	wait "$SLEEP_PID" 2>/dev/null
	SLEEP_PID=
}

# run_with_timeout SECS CMD...: run CMD and exit 124 when it is still
# running after SECS. timeout(1) is used where the system has one; its exit
# status is normalised, because BusyBox's kills the command and exits 143.
# Without timeout(1), a watchdog of our own does the same job.
run_with_timeout() {
	local start rc
	if command -v timeout >/dev/null 2>&1; then
		start=$(now)
		timeout "$@"
		rc=$?
		if [ "$rc" -ge 128 ] && [ $(( $(now) - start )) -ge "$1" ]; then
			rc=124
		fi
		return "$rc"
	fi
	run_with_watchdog "$@"
}

# run_with_watchdog SECS CMD...: CMD in the background, killed after SECS.
run_with_watchdog() {
	local secs flag cmd_pid wd_pid rc
	secs=$1
	shift
	flag="/tmp/fvunlock.timedout.$$"
	rm -f "$flag"
	"$@" &
	cmd_pid=$!
	( sleep "$secs"; touch "$flag"; kill "$cmd_pid" 2>/dev/null ) &
	wd_pid=$!
	wait "$cmd_pid"
	rc=$?
	kill "$wd_pid" 2>/dev/null
	wait "$wd_pid" 2>/dev/null
	if [ -e "$flag" ]; then
		rm -f "$flag"
		rc=124
	fi
	return "$rc"
}

# --- the configuration check ----------------------------------------------

# contains_space VALUE: 0 when VALUE has any whitespace in it.
contains_space() {
	case "$1" in
	*[![:graph:]]*) return 0 ;;
	esac
	return 1
}

# missing_tool: the first of the tools fvunlock runs that is not on PATH,
# in MISSING_TOOL, with the OpenWrt package that brings it in
# MISSING_PACKAGE; both are empty when they are all there. Returns 1 when
# a tool is missing.
missing_tool() {
	local tool
	for tool in ssh:openssh-client sshpass:sshpass \
		ssh-keyscan:openssh-client-utils ssh-keygen:openssh-keygen; do
		command -v "${tool%%:*}" >/dev/null 2>&1 || {
			MISSING_TOOL=${tool%%:*}
			MISSING_PACKAGE=${tool#*:}
			return 1
		}
	done
	MISSING_TOOL=
	MISSING_PACKAGE=
}

# config_ok: 0 when every setting and tool the daemon needs is there, else
# 1 with the reason in CONFIG_ERR. On success host, user, password_file and
# hostkey_file are left set for the caller.
config_ok() {
	CONFIG_ERR=
	missing_tool || {
		CONFIG_ERR="$MISSING_TOOL not found in PATH; apk add $MISSING_PACKAGE"
		return 1
	}
	host=$(get_opt host '')
	user=$(get_opt user '')
	password_file=$(get_opt password_file /etc/fvunlock/password)
	hostkey_file=$(get_opt hostkey_file /etc/fvunlock/known_hosts)
	case "$host" in '') CONFIG_ERR="host must be set"; return 1 ;; esac
	if contains_space "$host"; then CONFIG_ERR="host must not contain spaces"; return 1; fi
	case "$user" in '') CONFIG_ERR="user must be set"; return 1 ;; esac
	if contains_space "$user"; then CONFIG_ERR="user must not contain spaces"; return 1; fi
	if contains_space "$password_file"; then
		CONFIG_ERR="password_file must not contain spaces"
		return 1
	fi
	if contains_space "$hostkey_file"; then
		CONFIG_ERR="hostkey_file must not contain spaces"
		return 1
	fi
	if [ ! -s "$password_file" ]; then
		CONFIG_ERR="password file missing or empty: $password_file"
		return 1
	fi
	if [ ! -f "$hostkey_file" ]; then
		CONFIG_ERR="host key file missing, run: fvunlock scan-hostkey"
		return 1
	fi
	return 0
}
