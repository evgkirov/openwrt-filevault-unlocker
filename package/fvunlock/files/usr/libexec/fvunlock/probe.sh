# probe.sh - the no-secret probe. Sourced after common.sh.
#
# The router connects with every client authentication method disabled and
# reads the method list the Mac advertises in its refusal. The pre-boot
# server offers OpenSSH's defaults (publickey,password,keyboard-interactive);
# a booted Mac whose sshd_config.d drop-in is in place offers the unlock
# account exactly keyboard-interactive. No password is ever sent here.
#
# Expects host, user and hostkey_file set (config_ok does that).

# shows_hostkey_failure TEXT: 0 when TEXT is how the OpenSSH client reports
# a host key that is not the pinned one. The first two are the well-known
# messages; the others are what it prints at LogLevel=ERROR, where the
# banner is suppressed, so a probe sees them instead.
shows_hostkey_failure() {
	case "$1" in
	*'Host key verification failed'* | *'REMOTE HOST IDENTIFICATION HAS CHANGED'* \
		| *'host key for '*' has changed'*'requested strict checking'* \
		| *"No "*" host key is known"*'requested strict checking'*)
		return 0
		;;
	esac
	return 1
}

# classify_probe_output TEXT: TEXT is the combined output of the probe
# command. The result is printed and left in PROBE_RESULT; the advertised
# method list is left in PROBE_LIST (empty when none was advertised).
#
#   LOCKED       the list contains password: the pre-boot server, or a
#                booted Mac without its drop-in
#   UP           the list is exactly keyboard-interactive: booted and marked
#   UNMARKED     any other list: unknown software
#   UNKNOWN_KEY  the host key is not the pinned one
#   BOOTING      the port is closed, or sshd is not ready to talk
#   DOWN         no route, a timeout, a name that does not resolve, or
#                anything else
classify_probe_output() {
	PROBE_LIST=
	PROBE_RESULT=DOWN
	if shows_hostkey_failure "$1"; then
		# The host key first: nothing else matters, and no password goes out.
		PROBE_RESULT=UNKNOWN_KEY
		printf '%s\n' "$PROBE_RESULT"
		return 0
	fi
	case "$1" in
	*'Permission denied ('*')'*)
		PROBE_LIST=${1#*Permission denied (}
		PROBE_LIST=${PROBE_LIST%%)*}
		case "$PROBE_LIST" in
		keyboard-interactive) PROBE_RESULT=UP ;;
		*password*) PROBE_RESULT=LOCKED ;;
		*) PROBE_RESULT=UNMARKED ;;
		esac
		;;
	*'Connection refused'* | *'Connection closed by'* | *'Connection reset'* \
		| *'kex_exchange_identification'*)
		PROBE_RESULT=BOOTING
		;;
	*'Connection timed out'* | *'No route to host'* | *'Operation timed out'* \
		| *'Network is unreachable'* | *'Could not resolve hostname'*)
		PROBE_RESULT=DOWN
		;;
	esac
	printf '%s\n' "$PROBE_RESULT"
}

# hostkey_scan: the Mac's ed25519 host key line, as ssh-keyscan prints it,
# in SCAN_LINE; returns 1 when there is none, and SCAN_REASON then says
# which of the three ways it went: nothing answered within the timeout,
# something answered without an ed25519 key, or ssh-keyscan's own last
# error line. The CLI shows the reason to the owner.
hostkey_scan() {
	local scan_out err_file
	err_file="/tmp/fvunlock.keyscan.$$"
	scan_out=$(ssh-keyscan -T 5 -t ed25519 "$host" 2>"$err_file")
	SCAN_LINE=$(printf '%s\n' "$scan_out" | grep -v '^#')
	SCAN_REASON=
	if [ -z "$SCAN_LINE" ]; then
		SCAN_REASON=$(grep -v '^#' "$err_file" | grep -v '^$' | tail -n 1)
		if [ -z "$SCAN_REASON" ]; then
			if printf '%s\n' "$scan_out" | grep -q '^#.*SSH-2\.0'; then
				SCAN_REASON="connected, but the Mac offered no ed25519 key"
			else
				SCAN_REASON="no answer from port 22 within 5 s"
			fi
		fi
	fi
	rm -f "$err_file"
	[ -n "$SCAN_LINE" ]
}

# seen_fingerprint: PROBE_SEEN_FP, the SHA256 fingerprint of the ed25519 key
# the host presents right now (what scan-hostkey shows for a pinned one), or
# "unknown" when it cannot be read. Printed as well.
seen_fingerprint() {
	PROBE_SEEN_FP=unknown
	set -- $(ssh-keyscan -T 5 -t ed25519 "$host" 2>/dev/null | ssh-keygen -lf - 2>/dev/null)
	[ -n "${2:-}" ] && PROBE_SEEN_FP=$2
	printf '%s\n' "$PROBE_SEEN_FP"
}

# probe_host: run the probe, classify its output and print the result.
# Leaves PROBE_RESULT, PROBE_LIST, PROBE_OUT (the raw output) and, on
# UNKNOWN_KEY, PROBE_SEEN_FP for the caller.
#
# BatchMode and the three disabled methods together mean ssh cannot prompt
# and cannot authenticate: the connection ends at the server's refusal.
# Only the pinned ed25519 key is accepted, and only from hostkey_file.
probe_host() {
	PROBE_OUT=$(ssh -F /dev/null -N -o BatchMode=yes -o StrictHostKeyChecking=yes \
		-o "UserKnownHostsFile=$hostkey_file" -o GlobalKnownHostsFile=/dev/null \
		-o HostKeyAlgorithms=ssh-ed25519 -o PubkeyAuthentication=no \
		-o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
		-o ConnectTimeout=5 -o ConnectionAttempts=1 -o UpdateHostKeys=no \
		-o ControlMaster=no -o ControlPath=none -o LogLevel=ERROR \
		"$user@$host" 2>&1)
	classify_probe_output "$PROBE_OUT" > /dev/null
	PROBE_SEEN_FP=
	[ "$PROBE_RESULT" = UNKNOWN_KEY ] && seen_fingerprint > /dev/null
	printf '%s\n' "$PROBE_RESULT"
}
