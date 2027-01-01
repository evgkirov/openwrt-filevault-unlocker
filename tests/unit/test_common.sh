# test_common.sh - tests for common.sh. Sourced by tests/unit/run.sh.

echo "-- get_opt, get_num, conf_set"
test_begin
cat > "$FVUNLOCK_CONF" <<'EOF'
host='1.2.3.4'
num='12'
zero='0'
text='a'
empty=''
EOF
assert_eq "1.2.3.4" "$(get_opt host fallback)" "get_opt reads a value"
assert_eq "fallback" "$(get_opt zzz fallback)" "get_opt falls back when unset"
assert_eq "7" "$(get_num text 7)" "get_num falls back on non-numeric"
assert_eq "7" "$(get_num zero 7)" "get_num falls back on zero"
assert_eq "7" "$(get_num empty 7)" "get_num falls back on empty"
assert_eq "7" "$(get_num unset 7)" "get_num falls back on unset"
assert_eq "12" "$(get_num num 7)" "get_num reads a positive integer"
conf_set host '5.6.7.8'
conf_set new 'x'
assert_eq "5.6.7.8" "$(get_opt host fallback)" "conf_set creates a line"
assert_eq "x" "$(get_opt new fallback)" "conf_set appends a new key"
conf_set host '9.9.9.9'
assert_eq "9.9.9.9" "$(get_opt host fallback)" "conf_set rewrites an existing key"
assert_eq "x" "$(get_opt new fallback)" "conf_set keeps the other keys"

echo "-- logging"
test_begin
log_warn "boot_timeout: waited=5s" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='' err='fvunlock: warn boot_timeout: waited=5s'" \
	"out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" \
	"log_warn writes one warn line to stderr only"
log_info "unlocked: host=192.168.1.10" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='fvunlock: info unlocked: host=192.168.1.10' err=''" \
	"out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" \
	"log_info writes to stdout only"
log_err "state_failed: reason=refused" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='' err='fvunlock: err state_failed: reason=refused'" \
	"out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" \
	"log_err writes to stderr only"
log_once "unknown_hostkey: seen=x" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='' err='fvunlock: err unknown_hostkey: seen=x'" \
	"out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" "log_once writes a line that is new"
log_once "unknown_hostkey: seen=x" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='' err=''" "out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" \
	"log_once stays silent for the same line again"
log_once "unexpected_auth_methods: list=x" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='' err='fvunlock: err unexpected_auth_methods: list=x'" \
	"out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" "log_once writes a line that differs"

echo "-- log_masked, log_debug"
test_begin
printf 'a.b*c[d]\n' > "$WORK/t/pwfile"
assert_eq "pw is *** yes" "$(log_masked "pw is a.b*c[d] yes" "$WORK/t/pwfile")" \
	"log_masked replaces the password, regex characters in it included"
assert_eq "pw is *** and *** too" \
	"$(log_masked "pw is a.b*c[d] and a.b*c[d] too" "$WORK/t/pwfile")" \
	"log_masked replaces every occurrence"
assert_eq "nothing here" "$(log_masked "nothing here" "$WORK/t/pwfile")" \
	"log_masked leaves other text alone"
printf 'a.b*c[d]\nsecond line\n' > "$WORK/t/pwfile"
assert_eq "pw is *** yes" "$(log_masked "pw is a.b*c[d] yes" "$WORK/t/pwfile")" \
	"log_masked uses only the first line of the password file"
assert_eq "line one
line two" "$(log_masked "$(printf 'line one\r\nline two\r\n')" "$WORK/t/pwfile")" \
	"log_masked strips carriage returns and empty lines"
printf 'a.b*c[d]\n' > "$WORK/t/password"
t_conf "password_file=$WORK/t/password"
log_debug "$(printf 'pw is a.b*c[d]\nsecond line')" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='' err=''" "out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" \
	"log_debug is silent unless debug=1"
t_conf "password_file=$WORK/t/password" debug=1
log_debug "$(printf 'pw is a.b*c[d]\nsecond line')" > "$WORK/t/out" 2> "$WORK/t/err"
assert_eq "out='' err='fvunlock: info ssh: pw is ***
fvunlock: info ssh: second line'" "out='$(cat "$WORK/t/out")' err='$(cat "$WORK/t/err")'" \
	"log_debug logs each masked line to stderr when debug=1"

echo "-- state, counters"
test_begin
rm -rf "$FVUNLOCK_STATE_DIR"
state_set state UP
state_set since 1700000000
counter_set attempts 2
assert_eq "UP" "$(state_get state)" "state_set then state_get"
assert_eq "1700000000" "$(state_get since)" "state_set keeps the other keys"
assert_eq "default" "$(state_get attempts default)" "state_get returns its default for a missing key"
assert_eq "2" "$(counter_get attempts)" "counter_set then counter_get"
assert_eq "0" "$(counter_get inconclusive 0)" "counter_get returns its default for a missing key"
assert_eq "700" "$(stat -c %a "$FVUNLOCK_STATE_DIR")" "the state dir is created 0700"
assert_eq "counters
state" "$(ls "$FVUNLOCK_STATE_DIR")" "state_set and counter_set leave no temporary files"

echo "-- lock"
test_begin
lock_acquire
assert_eq 0 $? "lock_acquire takes a free lock"
assert_eq "$$" "$(cat "$FVUNLOCK_STATE_DIR/lock/pid")" "lock_acquire records its owner pid"
lock_acquire
assert_eq 1 $? "lock_acquire refuses a lock held by a live process"
assert_eq "$$" "$(cat "$FVUNLOCK_STATE_DIR/lock/pid")" "a refused lock_acquire leaves the owner alone"
lock_release
rc=$?
[ -e "$FVUNLOCK_STATE_DIR/lock" ] && exists=yes || exists=no
assert_eq "0 no" "$rc $exists" "lock_release succeeds and removes the lock"
lock_acquire
assert_eq 0 $? "lock_acquire retakes a released lock"
lock_release
mkdir "$FVUNLOCK_STATE_DIR/lock"
echo 999999 > "$FVUNLOCK_STATE_DIR/lock/pid"
lock_acquire
assert_eq 0 $? "lock_acquire steals a lock left by a dead process"
assert_eq "$$" "$(cat "$FVUNLOCK_STATE_DIR/lock/pid")" "a stolen lock records the new owner"
lock_release

echo "-- sleep_for"
test_begin
start=$(date +%s)
sleep_for 2
elapsed=$(( $(date +%s) - start ))
assert_eq "yes" "$([ "$elapsed" -ge 2 ] && [ "$elapsed" -le 4 ] && echo yes)" \
	"sleep_for sleeps about the requested time (took ${elapsed}s)"
( trap 'echo interrupted; exit 0' TERM; sleep_for 30 ) > "$WORK/t/out" 2>&1 &
sleeper=$!
sleep 1
kill -TERM "$sleeper"
( sleep 5; kill -KILL "$sleeper" 2>/dev/null ) &
watchdog=$!
wait "$sleeper"
rc=$?
kill "$watchdog" 2>/dev/null
wait "$watchdog" 2>/dev/null
assert_eq "0 interrupted" "$rc $(cat "$WORK/t/out")" "sleep_for is interrupted by TERM"

echo "-- run_with_timeout, run_with_watchdog"
test_begin
start=$(date +%s)
run_with_timeout 1 sleep 5
rc=$?
elapsed=$(( $(date +%s) - start ))
assert_eq 124 "$rc" "run_with_timeout exits 124 on timeout"
assert_eq "yes" "$([ "$elapsed" -ge 1 ] && [ "$elapsed" -le 3 ] && echo yes)" \
	"run_with_timeout returns within about a second (took ${elapsed}s)"
out=$(run_with_timeout 10 sh -c 'echo out; exit 7')
rc=$?
assert_eq "7 out" "$rc $out" "run_with_timeout passes output and exit status through"
start=$(date +%s)
run_with_watchdog 1 sleep 5
rc=$?
elapsed=$(( $(date +%s) - start ))
assert_eq 124 "$rc" "run_with_watchdog exits 124 on timeout"
assert_eq "yes" "$([ "$elapsed" -ge 1 ] && [ "$elapsed" -le 3 ] && echo yes)" \
	"run_with_watchdog returns within about a second (took ${elapsed}s)"
out=$(run_with_watchdog 10 sh -c 'echo out; exit 7')
rc=$?
assert_eq "7 out" "$rc $out" "run_with_watchdog passes output and exit status through"

echo "-- config_ok"
test_begin
stub_tools
printf 'secret\n' > "$WORK/t/password"
printf 'fake ssh-ed25519 AAAAC3Nz\n' > "$WORK/t/known_hosts"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts"
config_ok
assert_eq 0 $? "config_ok accepts a valid configuration"
assert_eq "host=192.168.1.10 user=unlockuser password_file=$WORK/t/password hostkey_file=$WORK/t/known_hosts" \
	"host=$host user=$user password_file=$password_file hostkey_file=$hostkey_file" \
	"config_ok loads the settings the modules read"
t_conf host=192.168.1.10 user=unlockuser
config_ok
assert_eq "1 password file missing or empty: /etc/fvunlock/password" "$? $CONFIG_ERR" \
	"config_ok falls back to the packaged paths when none are set"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password"
config_ok
assert_eq "1 host key file missing, run: fvunlock scan-hostkey" "$? $CONFIG_ERR" \
	"config_ok falls back to the packaged host key file"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts"
rm "$WORK/t/password"
config_ok
assert_eq "1 password file missing or empty: $WORK/t/password" "$? $CONFIG_ERR" \
	"config_ok rejects a missing password file"
: > "$WORK/t/password"
config_ok
assert_eq "1 password file missing or empty: $WORK/t/password" "$? $CONFIG_ERR" \
	"config_ok rejects an empty password file"
printf 'secret\n' > "$WORK/t/password"
rm "$WORK/t/known_hosts"
config_ok
assert_eq "1 host key file missing, run: fvunlock scan-hostkey" "$? $CONFIG_ERR" \
	"config_ok rejects a missing host key file"
printf 'fake ssh-ed25519 AAAAC3Nz\n' > "$WORK/t/known_hosts"
t_conf "host=a b" user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts"
config_ok
assert_eq "1 host must not contain spaces" "$? $CONFIG_ERR" "config_ok rejects a host with a space"
t_conf host=192.168.1.10 "user=a b" "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts"
config_ok
assert_eq "1 user must not contain spaces" "$? $CONFIG_ERR" "config_ok rejects a user with a space"
t_conf host= user=unlockuser "password_file=$WORK/t/password" "hostkey_file=$WORK/t/known_hosts"
config_ok
assert_eq "1 host must be set" "$? $CONFIG_ERR" "config_ok rejects an empty host"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/my password" \
	"hostkey_file=$WORK/t/known_hosts"
config_ok
assert_eq "1 password_file must not contain spaces" "$? $CONFIG_ERR" \
	"config_ok rejects a password file path with a space"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/my key"
config_ok
assert_eq "1 hostkey_file must not contain spaces" "$? $CONFIG_ERR" \
	"config_ok rejects a host key file path with a space"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts"
# ash keeps a found command path until PATH changes, so the lookups start
# from a fresh shell environment here.
test_begin
stub_tools ssh ssh-keyscan ssh-keygen
printf 'secret\n' > "$WORK/t/password"
printf 'fake ssh-ed25519 AAAAC3Nz\n' > "$WORK/t/known_hosts"
t_conf host=192.168.1.10 user=unlockuser "password_file=$WORK/t/password" \
	"hostkey_file=$WORK/t/known_hosts"
config_ok
assert_eq "1 sshpass not found in PATH; apk add sshpass" "$? $CONFIG_ERR" \
	"config_ok names a missing tool and the package that brings it"
stub_tools
PATH=/nonexistent
config_ok
rc=$?
PATH="$ORIG_PATH"
assert_eq "1 ssh not found in PATH; apk add openssh-client" "$rc $CONFIG_ERR" \
	"config_ok names ssh when no tool is on PATH"
