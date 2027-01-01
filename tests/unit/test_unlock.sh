# test_unlock.sh - tests for unlock.sh. Sourced by tests/unit/run.sh.

load_module probe
load_module unlock

echo "-- classify_attempt_output"
test_begin
# t_attempt TEXT RESULT KEY_FAILED NAME: TEXT classifies as RESULT; the
# outcome is in ATTEMPT_OUTCOME as well as on stdout, and
# ATTEMPT_KEY_FAILED is 1 only for a host key failure.
t_attempt() {
	user=unlockuser
	host=192.168.1.10
	ATTEMPT_KEY_FAILED=unset
	ATTEMPT_OUTCOME=unset
	classify_attempt_output "$1" > "$WORK/t/out"
	assert_eq "$2 |$2 |$3" "$(cat "$WORK/t/out") |$ATTEMPT_OUTCOME |$ATTEMPT_KEY_FAILED" "$4"
}

t_attempt "$(printf '(unlockuser@192.168.1.10) Password: System successfully unlocked.\nYou may now use SSH to authenticate normally.\r\nConnection to 192.168.1.10 closed by remote host.')" \
	UNLOCKED "" "the Mac's unlock message makes an attempt UNLOCKED"
t_attempt "$(printf '(unlockuser@192.168.1.10) Password: Permission denied, please try again.\r\nunlockuser@192.168.1.10: Permission denied (keyboard-interactive).')" \
	REFUSED "" "a refusal after the prompt is REFUSED"
t_attempt "(unlockuser@192.168.1.10) Password: Connection closed by 192.168.1.10 port 22" \
	INCONCLUSIVE "" "a connection closed after the prompt is INCONCLUSIVE"
t_attempt "(unlockuser@192.168.1.10) Password: " INCONCLUSIVE "" \
	"a prompt with nothing after it is INCONCLUSIVE"
t_attempt "$(printf '(unlockuser@192.168.1.10) Password: \nTerminated')" INCONCLUSIVE "" \
	"a prompt ended by the timeout is INCONCLUSIVE"
t_attempt "$(printf 'SSHPASS: searching for prompt\nSSHPASS: read: (unlockuser@192.168.1.10) Password: \nSSHPASS: detected prompt. Sending password.\nSSHPASS: read: \n\nTerminated')" \
	INCONCLUSIVE "" "sshpass's own record of the prompt makes an attempt INCONCLUSIVE"
t_attempt "SSHPASS: searching for prompt\nssh: connect to host 192.168.1.10 port 22: Connection refused" \
	NOT_SENT "" "no prompt record from sshpass means nothing was sent"
t_attempt "$(printf 'SSHPASS: detected prompt. Sending password.\n\nTerminated')" \
	INCONCLUSIVE "" "sshpass's confirmation alone marks the password as sent"
t_attempt "ssh: connect to host 192.168.1.10 port 22: Connection refused" NOT_SENT "" \
	"no prompt means the password was not sent"
t_attempt "unlockuser@192.168.1.10: Permission denied (keyboard-interactive)." NOT_SENT "" \
	"a refusal without a prompt is not an attempt"
t_attempt "Host key verification failed." NOT_SENT 1 "a host key failure sends nothing and is flagged"
t_attempt "ssh-ed25519 host key for 192.168.1.10 has changed and you have requested strict checking." \
	NOT_SENT 1 "the strict-checking message sends nothing and is flagged"

# The pre-boot banner, exactly as the owner's Mac prints it (seen by hand
# over ssh, macOS 26): three wrapped lines that mention "password" and
# "successfully unlocked" with a line break inside it. None of that is a
# marker: the classifier must keep reading only its own texts.
real_banner=$(printf 'This system is locked. To unlock it, use a local\naccount name and password. Once successfully\nunlocked, you will be able to connect normally.')
t_attempt "$(printf '%s\r\n(unlockuser@192.168.1.10) Password: System successfully unlocked.\nYou may now use SSH to authenticate normally.\r\nConnection to 192.168.1.10 closed by remote host.' "$real_banner")" \
	UNLOCKED "" "the real banner before the unlock message still makes UNLOCKED"
t_attempt "$(printf '%s\r\n(unlockuser@192.168.1.10) Password: Permission denied, please try again.\r\nunlockuser@192.168.1.10: Permission denied (keyboard-interactive).' "$real_banner")" \
	REFUSED "" "the real banner before a refusal still makes REFUSED"
t_attempt "$(printf '%s\r\n(unlockuser@192.168.1.10) Password: Connection closed by 192.168.1.10 port 22' "$real_banner")" \
	INCONCLUSIVE "" "the real banner before a close still makes INCONCLUSIVE"
t_attempt "$(printf '%s\r\nssh: connect to host 192.168.1.10 port 22: Connection refused' "$real_banner")" \
	NOT_SENT "" "the real banner alone makes nothing sent"
# The other real ending, observed on the owner's Mac (macOS 26): after the
# unlock text the connection goes silent - by hand it takes a Ctrl-C, the
# daemon's timeout ends it. The text is already in the output, so the
# outcome does not depend on how the connection ended.
t_attempt "$(printf '%s\r\n(unlockuser@192.168.1.10) Password: System successfully unlocked.\nYou may now use SSH to authenticate normally.\r\nTerminated' "$real_banner")" \
	UNLOCKED "" "silence after the unlock text, ended by the timeout, is still UNLOCKED"

# t_counters: the attempt bookkeeping as one string.
t_counters() {
	printf 'attempts=%s inconsecutive=%s backoff=%s reason=%s' \
		"$(counter_get attempts 0)" "$(counter_get inconsecutive 0)" \
		"$(counter_get backoff none)" "$(counter_get reason none)"
}

# t_record CMD...: run the recorder with stdout and stderr captured, then
# compare both in one assertion.
t_record() {
	local name=$1 outcome=$2 expected=$3
	shift 3
	"$@" "$outcome" > "$WORK/t/out" 2> "$WORK/t/err"
	assert_eq "$expected" "out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" "$name"
}

# t_next_try NAME SECONDS: next_try is SECONDS (or one more, across a
# second boundary) after "before".
t_next_try() {
	local offset
	offset=$(( $(counter_get next_try 0) - before ))
	assert_eq "yes" "$([ "$offset" -ge "$2" ] && [ "$offset" -le "$(($2 + 1))" ] && echo yes)" \
		"$1 (in ${offset}s)"
}

echo "-- attempt_record: refusals"
t_ready
is_failed
assert_eq 1 $? "a fresh daemon is not FAILED"
before=$(now)
t_record "the first refusal is logged as unlock_failed" REFUSED \
	"out='' err='fvunlock: warn unlock_failed: attempts=1/3 host=192.168.1.10'" attempt_record
assert_eq "attempts=1 inconsecutive=0 backoff=60 reason=refused" "$(t_counters)" \
	"the first refusal counts and starts the backoff"
t_next_try "the next try is 30s away after the first refusal" 30
is_failed
assert_eq 1 $? "one refusal is not FAILED"
before=$(now)
t_record "the second refusal is logged" REFUSED \
	"out='' err='fvunlock: warn unlock_failed: attempts=2/3 host=192.168.1.10'" attempt_record
assert_eq "attempts=2 inconsecutive=0 backoff=120 reason=refused" "$(t_counters)" "the backoff doubles"
t_next_try "the next try is 60s away after the second refusal" 60
before=$(now)
t_record "the third refusal is logged" REFUSED \
	"out='' err='fvunlock: warn unlock_failed: attempts=3/3 host=192.168.1.10'" attempt_record
assert_eq "attempts=3 inconsecutive=0 backoff=240 reason=refused" "$(t_counters)" "the backoff keeps doubling"
t_next_try "the next try is 120s away after the third refusal" 120
is_failed
assert_eq 0 $? "three refusals in a row are FAILED"
attempt_record REFUSED 2> /dev/null
attempt_record REFUSED 2> /dev/null
assert_eq 900 "$(counter_get backoff)" "the backoff is capped at 900s"
attempt_record REFUSED 2> /dev/null
assert_eq 900 "$(counter_get backoff)" "the backoff stays at the cap"

echo "-- attempt_record: inconclusive attempts"
t_ready
before=$(now)
t_record "the first inconclusive attempt is logged with the hint" INCONCLUSIVE \
	"out='' err='fvunlock: warn unlock_inconclusive: inconsecutive=1/3 hint=if the Mac is booted, its sshd_config.d drop-in is missing'" \
	attempt_record
assert_eq "attempts=0 inconsecutive=1 backoff=none reason=inconclusive" "$(t_counters)" \
	"an inconclusive attempt counts neither as a refusal nor changes the backoff"
t_next_try "the next try is retry_backoff away after an inconclusive attempt" 30
before=$(now)
t_record "the second inconclusive attempt is logged" INCONCLUSIVE \
	"out='' err='fvunlock: warn unlock_inconclusive: inconsecutive=2/3 hint=if the Mac is booted, its sshd_config.d drop-in is missing'" \
	attempt_record
assert_eq "attempts=0 inconsecutive=2 backoff=none reason=inconclusive" "$(t_counters)" "a second inconclusive attempt is counted"
is_failed
assert_eq 1 $? "two inconclusive attempts are not FAILED"
attempt_record INCONCLUSIVE 2> /dev/null
is_failed
assert_eq 0 $? "three inconclusive attempts in a row are FAILED"

t_ready
attempt_record REFUSED 2> /dev/null
attempt_record INCONCLUSIVE 2> /dev/null
attempt_record INCONCLUSIVE 2> /dev/null
assert_eq "attempts=1 inconsecutive=2 backoff=60 reason=inconclusive" "$(t_counters)" \
	"an inconclusive attempt leaves the refusals alone"
attempt_record REFUSED 2> /dev/null
assert_eq "attempts=2 inconsecutive=0 backoff=120 reason=refused" "$(t_counters)" \
	"a refusal starts the inconclusive count over"

echo "-- attempt_record: unlocked and not sent"
t_ready
attempt_record REFUSED 2> /dev/null
attempt_record REFUSED 2> /dev/null
attempt_record INCONCLUSIVE 2> /dev/null
before=$(now)
t_record "an unlocked Mac is logged" UNLOCKED \
	"out='fvunlock: info unlocked: host=192.168.1.10 user=unlockuser' err=''" attempt_record
assert_eq "attempts=0 inconsecutive=0 backoff=30 reason=" "$(t_counters)" \
	"an unlock clears the attempt bookkeeping"
offset=$(( $(counter_get last_unlock 0) - before ))
assert_eq "yes" "$([ "$offset" -ge 0 ] && [ "$offset" -le 1 ] && echo yes)" \
	"the unlock time is recorded (offset ${offset}s)"
assert_eq 0 "$(counter_get next_try -1)" "an unlock leaves no pending retry"

t_ready
ATTEMPT_KEY_FAILED=
t_record "a password that was not sent is logged" NOT_SENT \
	"out='fvunlock: info unlock_not_sent: host=192.168.1.10' err=''" attempt_record
[ -e "$FVUNLOCK_STATE_DIR/counters" ]
assert_eq 1 $? "a password that was not sent changes no counter"
ATTEMPT_KEY_FAILED=1
t_record "a host key failure during an attempt is logged once" NOT_SENT \
	"out='fvunlock: info unlock_not_sent: host=192.168.1.10' err='fvunlock: err unknown_hostkey: seen=unknown host=192.168.1.10 expected_file=$WORK/t/known_hosts'" \
	attempt_record
t_record "the same host key failure is not logged again" NOT_SENT \
	"out='fvunlock: info unlock_not_sent: host=192.168.1.10' err=''" attempt_record

echo "-- unlock_run"
t_ready
t_sshpass_stub
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: System successfully unlocked.
Connection to 192.168.1.10 closed by remote host."
FAKE_SSH_RC=255
export FAKE_SSH_OUT FAKE_SSH_RC
unlock_run > "$WORK/t/out" 2> "$WORK/t/err"
rc=$?
assert_eq "0 UNLOCKED |" "$rc $(cat "$WORK/t/out") |$(cat "$WORK/t/err")" \
	"unlock_run prints the outcome and is silent without debug"
assert_eq "$FAKE_SSH_OUT" "$ATTEMPT_OUT" "unlock_run keeps the raw output in ATTEMPT_OUT"
assert_eq UNLOCKED "$ATTEMPT_OUTCOME" "unlock_run leaves the outcome in ATTEMPT_OUTCOME"
args=$(cat "$STUB_DIR/sshpass.args")
assert_contains "$args" "-f $WORK/t/password" "unlock_run hands sshpass the password file"
case "$args" in
*"$(cat "$WORK/t/password")"*) leaked=yes ;;
*) leaked=no ;;
esac
assert_eq no "$leaked" "the password never appears on the command line"
assert_contains "$args" "unlockuser@192.168.1.10" "unlock_run attempts the configured user at the host"
assert_contains "$args" "PreferredAuthentications=keyboard-interactive" \
	"unlock_run forces keyboard-interactive"
assert_contains "$args" "StrictHostKeyChecking=yes" "unlock_run checks the pinned host key"
assert_contains "$args" "-v " "unlock_run runs sshpass verbose, so the password it sends leaves a trace"
FAKE_SSH_OUT="$(printf '(unlockuser@192.168.1.10) Password: Permission denied, please try again.\nunlockuser@192.168.1.10: Permission denied (keyboard-interactive).')"
export FAKE_SSH_OUT
unlock_run > "$WORK/t/out" 2> /dev/null
assert_eq "REFUSED" "$(cat "$WORK/t/out")" "unlock_run reports a refusal"

echo "-- unlock_run: debug output and timeout"
t_ready
t_sshpass_stub
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: got S3cret pw"
export FAKE_SSH_OUT
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts" debug=1
config_ok
unlock_run > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "INCONCLUSIVE |fvunlock: info ssh: (unlockuser@192.168.1.10) Password: got ***" \
	"$(cat "$WORK/t/out") |$(cat "$WORK/t/err")" \
	"debug output is logged to stderr with the password masked"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts" unlock_timeout=1
config_ok
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: "
FAKE_SSH_SLEEP=10
export FAKE_SSH_OUT FAKE_SSH_SLEEP
start=$(date +%s)
unlock_run > "$WORK/t/out" 2> /dev/null
rc=$?
elapsed=$(( $(date +%s) - start ))
assert_eq "0 INCONCLUSIVE" "$rc $(cat "$WORK/t/out")" "an attempt that hangs ends as INCONCLUSIVE"
assert_eq "yes" "$([ "$elapsed" -ge 1 ] && [ "$elapsed" -le 4 ] && echo yes)" \
	"an attempt that hangs ends after unlock_timeout (took ${elapsed}s)"

echo "-- unlock_once"
t_ready
t_sshpass_stub
FAKE_SSH_OUT="(unlockuser@192.168.1.10) Password: System successfully unlocked."
FAKE_SSH_SLEEP=
export FAKE_SSH_OUT FAKE_SSH_SLEEP
before=$(now)
unlock_once > "$WORK/t/out" 2> "$WORK/t/err"
rc=$?
assert_eq "0 UNLOCKED |fvunlock: info unlocked: host=192.168.1.10 user=unlockuser |" \
	"$rc $ATTEMPT_OUTCOME |$(cat "$WORK/t/out") |$(cat "$WORK/t/err")" \
	"unlock_once leaves the outcome in ATTEMPT_OUTCOME and the event in the log"
[ -e "$FVUNLOCK_STATE_DIR/lock" ]
assert_eq 1 $? "unlock_once releases the lock"
offset=$(( $(counter_get last_unlock 0) - before ))
assert_eq "yes" "$([ "$offset" -ge 0 ] && [ "$offset" -le 1 ] && echo yes)" \
	"unlock_once records the attempt"
lock_acquire
assert_eq 0 $? "the test takes the lock"
unlock_once > "$WORK/t/out" 2> "$WORK/t/err"
rc=$?
assert_eq "3 BUSY | |" "$rc $ATTEMPT_OUTCOME |$(cat "$WORK/t/out") |$(cat "$WORK/t/err")" \
	"unlock_once refuses to run while the lock is held"
assert_eq "$$" "$(cat "$FVUNLOCK_STATE_DIR/lock/pid")" "a refused unlock_once leaves the lock alone"
FAKE_SSH_OUT="ssh: connect to host 192.168.1.10 port 22: Connection refused"
export FAKE_SSH_OUT
lock_release
unlock_once > "$WORK/t/out" 2> "$WORK/t/err"
rc=$?
assert_eq "4 NOT_SENT |fvunlock: info unlock_not_sent: host=192.168.1.10 |" \
	"$rc $ATTEMPT_OUTCOME |$(cat "$WORK/t/out") |$(cat "$WORK/t/err")" \
	"unlock_once passes an attempt that sent nothing through, with its log line"
