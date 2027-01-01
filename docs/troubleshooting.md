# Troubleshooting fvunlock

Everything the daemon does ends up in one place:

```sh
logread -e fvunlock        # the whole story
fvunlock status            # the state right now
```

## States and what they mean

`fvunlock status` shows `state=…` (set by the daemon; `-` before it ever
ran) and `enabled=` (what the init script reads):

| State | The Mac | The daemon does |
|---|---|---|
| `DOWN` | No route / timeout / name does not resolve | probes every `poll_interval` |
| `BOOTING` | Port closed, or SSH not ready yet | probes every `poll_interval` |
| `LOCKED` | Advertises a password prompt (pre-boot, or booted without its drop-in) | one attempt, then again after `poll_interval`/backoff |
| `UNLOCKING` | An attempt is running | — (state for the log) |
| `POST_UNLOCK_WAIT` | Password accepted; macOS is starting | quiet for `post_unlock_wait`, then waits for `UP` |
| `UP` | Booted and marked (drop-in in place) | heartbeat only, **no password ever** |
| `UNKNOWN` | Host key mismatch, or an unexpected auth-method list | heartbeat, no password |
| `FAILED` | Refused 3×, or 3 inconclusive in a row | heartbeat, no attempts until `fvunlock reset` |

## Log events

Every line is `fvunlock: info|warn|err <event>: <detail>`:

- `state: <NEW> (was <OLD>)` — every state change.
- `probe: result=<…> list=<…>` — with `debug=1`, each probe.
- `unlocked: host=… user=…` — the password was accepted.
- `state_up: host=…` — the Mac finished booting after an unlock.
- `unlock_failed: attempts=N/3 host=…` — an explicit refusal (wrong
  password).
- `unlock_inconclusive: inconsecutive=N/3 hint=…` — password sent, no
  answer.
- `unlock_not_sent: host=…` — the Mac never asked for a password.
- `unknown_hostkey: seen=SHA256:… expected_file=…` — a foreign host key;
  **no password was sent**.
- `unexpected_auth_methods: list=…` — an SSH server with a list that is
  neither pre-boot nor the marker.
- `boot_timeout: waited=300s host=…` — no `UP` within `boot_timeout` of
  an unlock (logged once).
- `state_failed: reason=refused|inconclusive` — the daemon stopped
  trying.
- `reset: counters cleared` — `fvunlock reset`.
- `config: <what is missing>` — every heartbeat until fixed.

## The usual failures

**Nothing in the log at all.** The service is not running:
`/etc/init.d/fvunlock enabled?` — check `fvunlock status`'s `enabled=`
line and `ls /etc/rc.d/ | grep fvunlock`; enable and start it:
`/etc/init.d/fvunlock enable && /etc/init.d/fvunlock start`. Also check
`enabled` in `/etc/config/fvunlock` is `1`. A live state in `fvunlock
status` with an empty log means the daemon's output goes nowhere: a
package before `0.1.0-r2`, or one upgraded to it without a restart —
procd keeps a running instance whose command did not change, so the old
process keeps running with nothing to show for it. Upgrade, then
`/etc/init.d/fvunlock restart`.

**`config: …` every minute.** The named thing is missing: `host`/`user`
not set (`fvunlock setup`), password file empty, or
`config: host key file missing, run: fvunlock scan-hostkey` (the
daemon recovers by itself once the file exists again).

**`… not found in PATH; apk add openssh-…` or `…; apk add sshpass`** —
from `fvunlock setup` or `fvunlock scan-hostkey` before anything is
asked, or as `config: …` in the log: the named tool is not installed.
Run the named `apk add`. (A package before `0.1.0-r2` pulled in
`openssh-client` only, which carries `ssh` and `scp` and nothing else;
upgrading brings `openssh-client-utils` with `ssh-keyscan` and
`openssh-keygen` with the `ssh-keygen` that reads a fingerprint.)

**`scan-hostkey: no host key from <mac>: no answer from port 22 within
5 s`.** Nothing answers at that address: the Mac is off, or not where
the router looks for it — the usual cause, right after a DHCP
reservation the Mac has not taken yet. Check the address on the Mac
(`ipconfig getifaddr en0`, or System Settings › Network) and use the
one it has now. `…: connected, but the Mac offered no ed25519 key`
means something else answered: Remote Login is off, or it is not the
Mac. Any other text after the colon is `ssh-keyscan`'s own error, read
as it is.

**`unknown_hostkey: seen=SHA256:…`.** The Mac's address now has another
SSH server, or the Mac's host keys changed (a macOS reinstall does
this). Compare `seen` with `sudo ssh-keygen -lf
/etc/ssh/ssh_host_ed25519_key.pub` **on the Mac**; if it matches the
Mac, re-pin:

```sh
fvunlock scan-hostkey          # shows the line + fingerprint, asks
                                # "Write this key? [y/N]"
fvunlock reset                 # clears FAILED, if it got that far
```

**`unexpected_auth_methods` while the Mac is booted.** The drop-in is
missing or not in effect: [mac-setup.md](mac-setup.md) step 4, then
`sudo sshd -T -C user=<unlockuser>` must show the three lines.

**`state_failed: reason=refused`.** The stored password is wrong. Fix it
on the router (`fvunlock setup`, or rewrite the password file by hand),
then:

```sh
fvunlock reset
```

**`state_failed: reason=inconclusive`.** Three attempts got no answer.
The hint line says it: either the Mac is booted and missing its drop-in
(fix on the Mac, then `fvunlock reset`), or the network drops the
connection mid-attempt (see below).

**Attempts hang for `unlock_timeout` and end inconclusive.** Something
between the router and the Mac eats the connection after the password:
a very busy Wi-Fi link, an AP with aggressive idle timeouts, a
firewall. `logread -e fvunlock` with `debug '1'` in the config shows the
raw (masked) attempt output. An attempt that takes the whole
`unlock_timeout` and ends in `unlocked:` is not this: the Mac's
connection goes silent after the unlock text, the daemon ends it
itself, and the outcome is UNLOCKED — that is the normal unlock on the
Mac mini this was built for.

**`scp: Connection closed` while copying the package to the router.**
Since OpenSSH 9.0, `scp` speaks SFTP; the router's Dropbear serves none
(`ash: /usr/libexec/sftp-server: not found` is its shell saying so). Copy
it the README's way, through `ssh` and `cat`:

```sh
ssh root@<router> 'cat > /tmp/fvunlock-0.1.0-r2.apk' < bin/fvunlock-0.1.0-r2.apk
```

or use `scp -O`, which needs an `scp` on the router — a default image has
Dropbear's own.

## By hand: probe and attempt

Exactly what the daemon runs, with its exit codes. Both expect
`host='…'`, `user='…'` in `/etc/config/fvunlock`; the examples use
`unlockuser` and `192.168.1.10`.

The probe — **no password involved**, whatever the Mac answers:

```sh
ssh -F /dev/null -N -o BatchMode=yes -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile=/etc/fvunlock/known_hosts -o GlobalKnownHostsFile=/dev/null \
    -o HostKeyAlgorithms=ssh-ed25519 -o PubkeyAuthentication=no \
    -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
    -o ConnectTimeout=5 -o ConnectionAttempts=1 -o UpdateHostKeys=no \
    -o ControlMaster=no -o ControlPath=none -o LogLevel=ERROR \
    unlockuser@192.168.1.10
```

What it prints tells the stage:

| stderr | The Mac is |
|---|---|
| `Permission denied (keyboard-interactive).` | booted, marked — good |
| `Permission denied (publickey,password,keyboard-interactive).` | at pre-boot, or booted without its drop-in |
| `Host key verification failed.` | not the pinned host |
| `Connection refused` / `Connection closed` | booting / port closed |
| `Connection timed out` / `No route to host` | down |

One attempt — the password is read by `sshpass -f` from the file and goes
nowhere else:

```sh
timeout 60 sshpass -v -f /etc/fvunlock/password ssh -F /dev/null -N \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/etc/fvunlock/known_hosts \
    -o GlobalKnownHostsFile=/dev/null -o HostKeyAlgorithms=ssh-ed25519 \
    -o PreferredAuthentications=keyboard-interactive -o PubkeyAuthentication=no \
    -o PasswordAuthentication=no -o NumberOfPasswordPrompts=1 \
    -o ConnectTimeout=5 -o ConnectionAttempts=1 -o UpdateHostKeys=no \
    -o ControlMaster=no -o ControlPath=none -o ForwardAgent=no -o ForwardX11=no \
    -o ClearAllForwardings=yes unlockuser@192.168.1.10
```

Where BusyBox has no `timeout` applet (the RT-AX53U image has none),
leave `timeout 60` out and end a silent attempt with Ctrl-C; the daemon
ends its own attempts with a watchdog there.

At pre-boot with the right password it ends with:

```
This system is locked. To unlock it, use a local
account name and password. Once successfully
unlocked, you will be able to connect normally.
SSHPASS: searching for password prompt using match "assword"
SSHPASS: read: (unlockuser@192.168.1.10) Password:
SSHPASS: detected prompt. Sending password.
System successfully unlocked.
You may now use SSH to authenticate normally.
Connection to 192.168.1.10 closed by remote host.
```

How it goes on after the unlock text depends on the network: a clean
close (as above), a reset — or silence, in which case Ctrl-C ends a run
by hand and `unlock_timeout` ends it for the daemon. All three mean the
same thing: the password was accepted, the Mac is booting. (Exactly
where the banner lines land among the sshpass lines depends on how the
streams interleave; the daemon masks and logs every line it sees, and
only its own markers matter.)

A wrong password ends with `Permission denied
(publickey,password,keyboard-interactive).` — that is one spent attempt
of the Mac's ten, so prefer testing with the Mac booted, where `fvunlock
unlock` costs nothing.

Or just let the CLI do it and say the result:

```sh
fvunlock unlock      # 0 unlocked; 1 refused; 2 inconclusive; 3 busy; 4 not asked
```

**Do not run a manual attempt while the daemon might** — the lock
prevents double sends (`unlock: BUSY`, exit 3), and `logread -e fvunlock`
shows what the daemon itself decided.
