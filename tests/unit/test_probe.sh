# test_probe.sh - tests for probe.sh. Sourced by tests/unit/run.sh.

load_module probe

echo "-- classify_probe_output"
# t_probe TEXT RESULT LIST NAME: TEXT classifies as RESULT; the advertised
# list comes out in PROBE_LIST and the result in PROBE_RESULT as well as on
# stdout, for callers that cannot capture the output.
t_probe() {
	PROBE_LIST=unset
	PROBE_RESULT=unset
	classify_probe_output "$1" > "$WORK/t/out"
	assert_eq "$2 |$3 |$2" "$(cat "$WORK/t/out") |$PROBE_LIST |$PROBE_RESULT" "$4"
}

t_probe "unlockuser@mac: Permission denied (publickey,password,keyboard-interactive)." \
	LOCKED "publickey,password,keyboard-interactive" "a list with password is the pre-boot server"
t_probe "unlockuser@mac: Permission denied (password)." \
	LOCKED "password" "a list of only password is the pre-boot server"
t_probe "unlockuser@mac: Permission denied (keyboard-interactive)." \
	UP "keyboard-interactive" "a list of exactly keyboard-interactive is a booted Mac"
t_probe "unlockuser@mac: Permission denied (publickey,keyboard-interactive)." \
	UNMARKED "publickey,keyboard-interactive" "a list without password is unmarked software"
t_probe "unlockuser@mac: Permission denied (publickey)." \
	UNMARKED "publickey" "a list of only publickey is unmarked software"
# The real pre-boot banner (the owner's Mac, macOS 26) in front of the
# refusal: the word "password" in it must not be mistaken for the list.
t_probe "$(printf 'This system is locked. To unlock it, use a local\naccount name and password. Once successfully\nunlocked, you will be able to connect normally.\r\nunlockuser@192.168.1.10: Permission denied (publickey,password,keyboard-interactive).')" \
	LOCKED "publickey,password,keyboard-interactive" \
	"the real banner in front of the pre-boot refusal still reads the list"
t_probe "Host key verification failed." UNKNOWN_KEY "" "a host key that is not the pinned one"
t_probe "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @" UNKNOWN_KEY "" \
	"the changed-host-key banner"
t_probe "ssh-ed25519 host key for mac has changed and you have requested strict checking." \
	UNKNOWN_KEY "" "the strict-checking message for a changed key"
t_probe "No ssh-ed25519 host key is known for mac and you have requested strict checking." \
	UNKNOWN_KEY "" "the strict-checking message for an unknown key"
t_probe "ssh: connect to host 192.168.1.10 port 22: Connection refused" BOOTING "" "a closed port"
t_probe "kex_exchange_identification: Connection closed by remote host" BOOTING "" \
	"ssh not ready to talk"
t_probe "kex_exchange_identification: read: Connection reset by peer" BOOTING "" \
	"ssh reset during the handshake"
t_probe "Connection reset by 192.168.1.10 port 22" BOOTING "" "a reset connection"
t_probe "Connection closed by 192.168.1.10 port 22" BOOTING "" "a closed connection"
t_probe "ssh: connect to host 192.168.1.10 port 22: Connection timed out" DOWN "" "a connect timeout"
t_probe "ssh: connect to host 192.168.1.10 port 22: Connection timed out during banner exchange" \
	DOWN "" "a banner exchange timeout"
t_probe "ssh: connect to host 192.168.1.10 port 22: No route to host" DOWN "" "no route"
t_probe "ssh: connect to host 192.168.1.10 port 22: Operation timed out" DOWN "" \
	"a macOS client timeout"
t_probe "ssh: connect to host 192.168.1.10 port 22: Network is unreachable" DOWN "" "no network"
t_probe "ssh: Could not resolve hostname nope: Name or service not known" DOWN "" \
	"an unresolvable name"
t_probe "gibberish" DOWN "" "unrecognised text is never a reason to send anything"
t_probe "" DOWN "" "no output"

echo "-- probe_host"
test_begin
STUB_DIR="$WORK/t"
export STUB_DIR
mkdir "$STUB_DIR/bin"
cat > "$STUB_DIR/bin/ssh" <<'EOF'
#!/bin/sh
# A stand-in for ssh: records its arguments, prints canned output.
echo "$@" > "$STUB_DIR/ssh.args"
printf '%s\n' "$FAKE_SSH_OUT"
exit "${FAKE_SSH_RC:-0}"
EOF
chmod +x "$STUB_DIR/bin/ssh"
PATH="$STUB_DIR/bin:$ORIG_PATH"
FAKE_SSH_OUT="unlockuser@mac: Permission denied (publickey,password,keyboard-interactive)."
FAKE_SSH_RC=255
export FAKE_SSH_OUT FAKE_SSH_RC
user=unlockuser
host=192.168.1.10
hostkey_file=/etc/fvunlock/known_hosts
probe_host > "$STUB_DIR/out"
assert_eq "LOCKED" "$(cat "$STUB_DIR/out")" "probe_host prints the classification"
assert_eq "LOCKED |publickey,password,keyboard-interactive |$FAKE_SSH_OUT" \
	"$PROBE_RESULT |$PROBE_LIST |$PROBE_OUT" "probe_host sets result, list and raw output"
args=$(cat "$STUB_DIR/ssh.args")
assert_contains "$args" "unlockuser@192.168.1.10" "probe_host probes the configured user at the host"
assert_contains "$args" "BatchMode=yes" "probe_host never prompts, so it never sends a password"
assert_contains "$args" "UserKnownHostsFile=/etc/fvunlock/known_hosts" "probe_host checks the pinned key"

FAKE_SSH_OUT="ssh-ed25519 host key for 192.168.1.10 has changed and you have requested strict checking."
cat > "$STUB_DIR/bin/ssh-keyscan" <<'EOF'
#!/bin/sh
echo "$@" > "$STUB_DIR/keyscan.args"
echo "192.168.1.10 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFake"
EOF
cat > "$STUB_DIR/bin/ssh-keygen" <<'EOF'
#!/bin/sh
echo "256 SHA256:fakefingerprint 192.168.1.10 (ED25519)"
EOF
chmod +x "$STUB_DIR/bin/ssh-keyscan" "$STUB_DIR/bin/ssh-keygen"
probe_host > "$STUB_DIR/out"
assert_eq "UNKNOWN_KEY" "$(cat "$STUB_DIR/out")" "probe_host reports a host key that is not pinned"
assert_eq "SHA256:fakefingerprint" "$PROBE_SEEN_FP" "probe_host records the seen key's fingerprint"
assert_eq "" "$PROBE_LIST" "no list is read from a host key failure"
keyscan_args=$(cat "$STUB_DIR/keyscan.args")
assert_eq "yes yes" "$(
	case "$keyscan_args" in *'-t ed25519'*) printf 'yes ' ;; *) printf 'no ' ;; esac
	case "$keyscan_args" in *'192.168.1.10'*) echo yes ;; *) echo no ;; esac
)" "probe_host scans the ed25519 key of the configured host"

FAKE_SSH_OUT="unlockuser@mac: Permission denied (keyboard-interactive)."
probe_host > "$STUB_DIR/out"
assert_eq "UP |" "$PROBE_RESULT |$PROBE_SEEN_FP" "a marked Mac is UP and no fingerprint is scanned"

echo "-- hostkey_scan"
# t_scan STDERR STDOUT [RC]: a stand-in ssh-keyscan that prints STDERR on
# stderr and STDOUT on stdout (\n escapes allowed), then exits RC (0 by
# default). hostkey_scan's exit status, SCAN_LINE and SCAN_REASON follow,
# and whatever hostkey_scan itself printed.
t_scan() {
	cat > "$STUB_DIR/bin/ssh-keyscan" <<EOF
#!/bin/sh
printf '%b' '$1' >&2
printf '%b' '$2'
exit ${3:-0}
EOF
	chmod +x "$STUB_DIR/bin/ssh-keyscan"
	SCAN_LINE=unset
	SCAN_REASON=unset
	hostkey_scan > "$STUB_DIR/out" 2> "$STUB_DIR/err"
	rc=$?
	printf '%s|%s|%s|%s' "$rc" "$SCAN_LINE" "$SCAN_REASON" "$(cat "$STUB_DIR/out" "$STUB_DIR/err")"
}
host=192.168.1.10
out=$(t_scan '# 192.168.1.10:22 SSH-2.0-OpenSSH_10.6\n' '192.168.1.10 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFake\n')
assert_eq "0|192.168.1.10 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFake||" "$out" \
	"hostkey_scan returns the key line and no reason"
assert_eq "gone" "$([ -e "/tmp/fvunlock.keyscan.$$" ] && echo left || echo gone)" \
	"hostkey_scan leaves no file behind"
out=$(t_scan '' '' 1)
assert_eq "1||no answer from port 22 within 5 s|" "$out" \
	"a host that says nothing: no answer within the timeout"
out=$(t_scan '' '# 192.168.1.10:22 SSH-2.0-OpenSSH_10.6\n' 1)
assert_eq "1||connected, but the Mac offered no ed25519 key|" "$out" \
	"a host that answers without an ed25519 key says so"
out=$(t_scan '# 192.168.1.10:22 SSH-2.0-OpenSSH_10.6\nwrite (192.168.1.10): Broken pipe\n' '' 1)
assert_eq "1||write (192.168.1.10): Broken pipe|" "$out" \
	"an error from ssh-keyscan is the reason, its last line"
out=$(t_scan 'getaddrinfo no-such.invalid: nodename nor servname provided, or not known\n' '' 1)
assert_eq "1||getaddrinfo no-such.invalid: nodename nor servname provided, or not known|" "$out" \
	"a name that does not resolve is the reason"
