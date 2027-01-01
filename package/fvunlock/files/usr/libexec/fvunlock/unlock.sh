# unlock.sh - one unlock attempt and its bookkeeping. Sourced after
# common.sh and probe.sh.
#
# Expects host, user, password_file and hostkey_file set (config_ok does
# that). The password is read by sshpass -f from password_file and goes
# nowhere else: not into a variable, not onto a command line, not to disk.

# shows_password_sent TEXT: 0 when TEXT shows that sshpass was asked for
# the password and gave it. sshpass does not forward the output it matched
# the prompt in, so without its verbose mode an attempt that ends in a
# close, a reset or a hang leaves no prompt in the output at all: only
# sshpass's own record then tells "sent, no answer" from "never asked".
# With -v it prints the prompt it read and a line when it sends.
shows_password_sent() {
	case "$1" in
	*"($user@$host) Password:"* | *'detected prompt. Sending password.'*) return 0 ;;
	esac
	return 1
}

# classify_attempt_output TEXT: TEXT is the combined output of one attempt.
# The outcome is printed and left in ATTEMPT_OUTCOME; ATTEMPT_KEY_FAILED is
# 1 when the host key, not the password, ended the attempt.
#
#   UNLOCKED      the Mac said "System successfully unlocked."
#   REFUSED       the password was asked for and refused
#   INCONCLUSIVE  the password was asked for, then nothing conclusive:
#                 the connection closed, was reset, or hung until the
#                 timeout
#   NOT_SENT      sshpass was never asked for the password
classify_attempt_output() {
	ATTEMPT_KEY_FAILED=
	ATTEMPT_OUTCOME=NOT_SENT
	case "$1" in
	*'System successfully unlocked.'*)
		ATTEMPT_OUTCOME=UNLOCKED
		printf '%s\n' "$ATTEMPT_OUTCOME"
		return 0
		;;
	esac
	if shows_hostkey_failure "$1"; then
		ATTEMPT_KEY_FAILED=1
	elif shows_password_sent "$1"; then
		case "$1" in
		*'Permission denied'*) ATTEMPT_OUTCOME=REFUSED ;;
		*) ATTEMPT_OUTCOME=INCONCLUSIVE ;;
		esac
	fi
	printf '%s\n' "$ATTEMPT_OUTCOME"
}

# unlock_run: run one attempt. ATTEMPT_OUT holds the raw output (in memory
# only), ATTEMPT_OUTCOME and ATTEMPT_KEY_FAILED the classification, which
# is printed as well.
#
# sshpass answers the one keyboard-interactive prompt from the password
# file; -v makes it say when it did (shows_password_sent); -N guarantees no
# session is ever requested; the pinned ed25519 key and strict checking
# make sure the password can only reach the Mac.
unlock_run() {
	local unlock_timeout
	unlock_timeout=$(get_num unlock_timeout 60)
	ATTEMPT_OUT=$(run_with_timeout "$unlock_timeout" sshpass -v -f "$password_file" ssh -F /dev/null -N \
		-o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$hostkey_file" \
		-o GlobalKnownHostsFile=/dev/null -o HostKeyAlgorithms=ssh-ed25519 \
		-o PreferredAuthentications=keyboard-interactive -o PubkeyAuthentication=no \
		-o PasswordAuthentication=no -o NumberOfPasswordPrompts=1 \
		-o ConnectTimeout=5 -o ConnectionAttempts=1 -o UpdateHostKeys=no \
		-o ControlMaster=no -o ControlPath=none -o ForwardAgent=no -o ForwardX11=no \
		-o ClearAllForwardings=yes "$user@$host" 2>&1)
	log_debug "$ATTEMPT_OUT"
	classify_attempt_output "$ATTEMPT_OUT"
}

# is_failed: 0 once the attempt limits are reached: max_attempts refusals
# in a row, or max_inconclusive inconclusive attempts in a row.
is_failed() {
	[ "$(counter_get attempts 0)" -ge "$(get_num max_attempts 3)" ] \
		|| [ "$(counter_get inconsecutive 0)" -ge "$(get_num max_inconclusive 3)" ]
}

# attempt_record OUTCOME: count the attempt and log its event.
#
# Only an explicit refusal counts against max_attempts. An inconclusive
# attempt cannot be a wrong password (a wrong one is always refused), so it
# must not use up one of the Mac's ten attempts; it is capped by
# max_inconclusive instead, because a booted Mac without its drop-in
# accepts the password without ever saying "unlocked".
attempt_record() {
	local attempts inconsecutive backoff
	case "$1" in
	REFUSED)
		attempts=$(( $(counter_get attempts 0) + 1 ))
		backoff=$(counter_get backoff "$(get_num retry_backoff 30)")
		counter_set attempts "$attempts"
		counter_set next_try "$(( $(now) + backoff ))"
		backoff=$(( backoff * 2 ))
		[ "$backoff" -le 900 ] || backoff=900
		counter_set backoff "$backoff"
		counter_set inconsecutive 0
		counter_set reason refused
		log_warn "unlock_failed: attempts=$attempts/$(get_num max_attempts 3) host=$host"
		;;
	INCONCLUSIVE)
		inconsecutive=$(( $(counter_get inconsecutive 0) + 1 ))
		counter_set inconsecutive "$inconsecutive"
		counter_set next_try "$(( $(now) + $(get_num retry_backoff 30) ))"
		counter_set reason inconclusive
		log_warn "unlock_inconclusive: inconsecutive=$inconsecutive/$(get_num max_inconclusive 3) hint=if the Mac is booted, its sshd_config.d drop-in is missing"
		;;
	UNLOCKED)
		# The limits are on attempts in a row: an unlock starts them over.
		counter_set last_unlock "$(now)"
		counter_set attempts 0
		counter_set inconsecutive 0
		counter_set backoff "$(get_num retry_backoff 30)"
		counter_set next_try 0
		counter_set reason ''
		log_info "unlocked: host=$host user=$user"
		;;
	NOT_SENT)
		log_info "unlock_not_sent: host=$host"
		if [ "$ATTEMPT_KEY_FAILED" = 1 ]; then
			seen_fingerprint > /dev/null
			log_once "unknown_hostkey: seen=$PROBE_SEEN_FP host=$host expected_file=$hostkey_file"
		fi
		;;
	esac
}

# unlock_once: one attempt under the lock, recorded. The outcome is left in
# ATTEMPT_OUTCOME and in the exit status, and nothing is printed: the event
# lines reach the log the usual way (stdout and stderr), and a caller can
# capture or redirect without catching them.
#   0 UNLOCKED   1 REFUSED   2 INCONCLUSIVE   4 NOT_SENT
#   3 BUSY: another process holds the lock
unlock_once() {
	ATTEMPT_OUTCOME=BUSY
	lock_acquire || return 3
	unlock_run > /dev/null
	attempt_record "$ATTEMPT_OUTCOME"
	lock_release
	case "$ATTEMPT_OUTCOME" in
	UNLOCKED) return 0 ;;
	REFUSED) return 1 ;;
	INCONCLUSIVE) return 2 ;;
	esac
	return 4
}
