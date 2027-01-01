# test_cli.sh - tests for the fvunlock CLI. The runner installs it the way
# the package does, /usr/bin/fvunlock with its modules in
# /usr/libexec/fvunlock, so it runs here as the command it is, and
# FVUNLOCK_CONF hands it a config file. The tools are stand-ins: nothing
# here touches the network.

# run_cli ARGS...: the CLI, with the test's stdin as its own. CLI_RC,
# CLI_OUT (stdout) and CLI_ERR (stderr) hold the result.
run_cli() {
	CLI_RC=0
	CLI_OUT=$(FVUNLOCK_CONF="$FVUNLOCK_CONF" fvunlock "$@" 2> "$WORK/t/cli.err") || CLI_RC=$?
	CLI_ERR=$(cat "$WORK/t/cli.err")
}

echo "-- without the tools"
# No ssh-keyscan on PATH, as on a router where the package's dependencies
# are not all in: the owner is told which tool is missing and what brings
# it, and setup stops before its first question, so no password is typed
# for a setup that cannot finish.
test_begin
stub_tools ssh sshpass ssh-keygen
run_cli scan-hostkey </dev/null
assert_eq "1" "$CLI_RC" "scan-hostkey: exit 1 without ssh-keyscan"
assert_eq "fvunlock: err scan-hostkey: ssh-keyscan not found in PATH; apk add openssh-client-utils" \
	"$CLI_ERR" "scan-hostkey: names the missing tool and its package"
run_cli setup </dev/null
assert_eq "1" "$CLI_RC" "setup: exit 1 without ssh-keyscan"
assert_eq "fvunlock: err setup: ssh-keyscan not found in PATH; apk add openssh-client-utils" \
	"$CLI_ERR" "setup: stops before its first question"
assert_eq "none" "$(get_opt host none)" "setup: wrote nothing to the configuration"
test_begin
stub_tools ssh ssh-keyscan ssh-keygen
run_cli setup </dev/null
assert_eq "fvunlock: err setup: sshpass not found in PATH; apk add sshpass" "$CLI_ERR" \
	"setup: names sshpass the same way"

echo "-- scan-hostkey when nothing answers"
# The reason is the owner's clue: an address that nothing answers is the
# usual one, right after a DHCP reservation the Mac has not taken yet.
test_begin
stub_tools
cat > "$WORK/t/bin/ssh-keyscan" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$WORK/t/bin/ssh-keyscan"
t_conf host=192.168.1.10
run_cli scan-hostkey </dev/null
assert_eq "1" "$CLI_RC" "scan-hostkey: exit 1 when nothing answers"
assert_eq "fvunlock: err scan-hostkey: no host key from 192.168.1.10: no answer from port 22 within 5 s" \
	"$CLI_ERR" "scan-hostkey: says why there is no key"
assert_eq "" "$CLI_OUT" "scan-hostkey: prints no key"

echo "-- scan-hostkey without a host"
test_begin
stub_tools
run_cli scan-hostkey </dev/null
assert_eq "1" "$CLI_RC" "scan-hostkey: exit 1 without a host"
assert_eq "fvunlock: err scan-hostkey: no host in the configuration; run: fvunlock setup" "$CLI_ERR" \
	"scan-hostkey: points at setup"
