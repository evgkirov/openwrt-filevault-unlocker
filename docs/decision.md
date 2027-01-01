# Design decisions and what the owner verifies

The full reasoning lives in the design spec
(`docs/superpowers/specs/2027-01-01-fvunlock-design.md`); this file keeps
the decisions that shape how you use the thing, and the two stages you run
on the real hardware **before** trusting it with an unattended unlock.
Paste the output back to whoever helps you with this repository when
something differs from what is written here.

## Approach: ash daemon on the router (A), not a Go service (B)

- **A — chosen:** a BusyBox `ash` daemon with `openssh-client`,
  `openssh-keygen`, `openssh-client-utils` and `sshpass` as the package's
  runtime dependencies (the two middle ones bring `ssh-keyscan` and
  OpenSSH's `ssh-keygen`; see Stage 0). ~100 lines of
  shell, no cross-compiled binary, nothing to rebuild per architecture
  (`PKGARCH:=all`), debuggable with `logread` and `ssh` by hand. On
  MT7621 (128 MB RAM) the daemon sleeps between probes; one `ssh` process
  runs per probe.
- **B — rejected:** a Go (or Rust) daemon, like lime. One static binary,
  but a toolchain per target, an SDK build per architecture, and a
  black box on the box. The router side of this problem is a handful of
  `ssh` invocations; a compiled language buys nothing here that ash
  cannot say.

## Password storage: a file on the router

`/etc/fvunlock/password`, `0600`, root, written by `fvunlock setup`
(`sshpass -f` reads it; it is never an argument, never logged unmasked).
The alternative — tmpfs plus manual entry after each router reboot — is
not autonomous in the very scenario the service exists for (a power cut
reboots the router too). Exposure equals router compromise; the
mitigation is what the account itself is worth: a hidden, standard,
no-shell user whose password buys a decrypted Mac at its login window
(see [security.md](security.md)).

## Notifications: out of the MVP

The events end in the system log only (`logread -e fvunlock`); no
ntfy/Telegram/Home Assistant, no `curl` on the router. Event names are
stable, so a notifier can be added later without touching the state
machine. Decided with the owner; the config has no `notify_*` keys.

## License: AGPL-3.0-only

Same as lime, whose idea and Mac-side recipe this project builds on.
The package metadata (`PKG_LICENSE`, `PKG_LICENSE_FILES`) and the
repository root (`LICENSE`) carry it.

## The marker, in one paragraph

A booted Mac must be recognizable without a password: the
`sshd_config.d` drop-in restricts the unlock account to
`keyboard-interactive`, while the pre-boot server advertises OpenSSH's
defaults (`publickey,password,keyboard-interactive`). The router probes
with every client auth method disabled and reads the list in the
refusal — no secret involved. The Mac is identified by its pinned
ed25519 host key in both stages.

---

# Stage 0 — the router can host this (before installing fvunlock)

Run on the router. Everything needed later is either confirmed or
installed by hand here, so the package's dependencies are known to be
fetchable *before* the first real unlock needs them.

```sh
cat /etc/openwrt.release
#   expect: a 25.12.x release line, e.g. "OpenWrt 25.12.7 ... ramips/mt7621"

df -h /overlay
#   expect: tens of MB free; fvunlock + openssh-client + sshpass fit in ~5 MB

apk add openssh-client sshpass
#   expect: "OK: N MiB in M packages" after fetching both; remember the names

ls -l /dev/pts/0
#   expect: a character device exists — sshpass needs a pty

timeout --help
#   expect: BusyBox usage text (a "BusyBox v1.x.x multi-call binary" header)

command -v logread
#   expect: /sbin/logread
```

Findings (2027-01-01, read over ssh on the owner's RT-AX53U with the
package installed; anything that differs on another router goes here too):

```
openwrt_release: OpenWrt 25.12.7 mipsel_24kc
overlay_free_mb: 27.9 of 32.4
apk_add:         openssh-client 10.6_p2-r1 and sshpass 1.10-r1 came with fvunlock's dependencies; openssh-client-utils and openssh-keygen follow from 0.1.0-r2 on
dev_pts:         crw--w--w- /dev/pts/0
timeout:         not found: no such applet in BusyBox 1.37.0 — run_with_watchdog ends attempts instead (checked on the router: exit 124 right at the cap)
logread:         /sbin/logread
```

What this router taught, all of it in `0.1.0-r2`:

- `openssh-client` carries `ssh` and `scp` and nothing else: there was
  no `ssh-keyscan`, and `ssh-keygen` was Dropbear's, which cannot read a
  fingerprint (`Unknown argument -lf`). The package now depends on
  `openssh-client-utils` and `openssh-keygen`, and `fvunlock setup`,
  `fvunlock scan-hostkey` and the daemon's `config:` line name a missing
  tool with the package that brings it.
- The daemon's output never reached `logread`: procd carries a service's
  stdout and stderr to syslog only when the init script asks for it
  (`stdout 1`, `stderr 1`). The daemon had been running since the
  install with nothing to show for it; the init script asks now — stdout
  as `daemon.info`, stderr as `daemon.err`, each line tagged `sh[<pid>]`.
- The service is enabled and started as the package installs: OpenWrt's
  `default_postinst` does it for every init script in a package, and an
  upgrade only restarts it. The README says so, instead of claiming the
  service waits for `fvunlock setup`; what a half-configured daemon
  cannot do is send anything, because `config_ok` refuses it first.
- procd restarts a running instance only when attributes it compares
  change — the command, the environment, the user and the like — and
  `stdout 1`/`stderr 1` are not among them. So the upgrade to `0.1.0-r2`
  and `fvunlock setup`'s `start` applied the log settings without
  restarting the daemon from the first install, which kept writing to
  `/dev/null`. `/etc/init.d/fvunlock restart` is the step after any
  upgrade; the README and troubleshooting.md say so.

# Stage 1 — the Mac and the router agree (before enabling the daemon)

With the Mac **booted**, run on the router. The host key comes from the
Mac (mac-setup.md step 5); `192.168.1.10` and `unlockuser` stand for
your Mac's address and unlock account. The `ssh-keyscan` and
`ssh-keygen` here are the package's dependencies: install it first, or
`apk add openssh-client-utils`.

```sh
mkdir -p -m 700 /etc/fvunlock

# 1. Pin the key by hand, after comparing the fingerprint with the Mac's own:
ssh-keyscan -T 5 -t ed25519 192.168.1.10 > /tmp/hostkey
ssh-keygen -lf /tmp/hostkey
#   compare with: sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub  (on the Mac)
cp /tmp/hostkey /etc/fvunlock/known_hosts && chmod 600 /etc/fvunlock/known_hosts

# 2. The password file, 0600 (or wait and let fvunlock setup write it):
printf '%s\n' 'THE UNLOCK PASSWORD' > /etc/fvunlock/password
chmod 600 /etc/fvunlock/password
```

**Booted** — the probe must show the marker:

```sh
ssh -F /dev/null -N -o BatchMode=yes -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile=/etc/fvunlock/known_hosts -o GlobalKnownHostsFile=/dev/null \
    -o HostKeyAlgorithms=ssh-ed25519 -o PubkeyAuthentication=no \
    -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
    -o ConnectTimeout=5 -o ConnectionAttempts=1 -o UpdateHostKeys=no \
    -o ControlMaster=no -o ControlPath=none -o LogLevel=ERROR \
    unlockuser@192.168.1.10
```

Expected output and exit status:

```
Permission denied (keyboard-interactive).
```

**At pre-boot** — restart the Mac the plain way (`sudo shutdown -r now`),
wait for the FileVault screen, and run the same probe from the router:

Expected output:

```
Permission denied (publickey,password,keyboard-interactive).
```

Then one attempt, timed:

```sh
time timeout 60 sshpass -v -f /etc/fvunlock/password ssh -F /dev/null -N \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/etc/fvunlock/known_hosts \
    -o GlobalKnownHostsFile=/dev/null -o HostKeyAlgorithms=ssh-ed25519 \
    -o PreferredAuthentications=keyboard-interactive -o PubkeyAuthentication=no \
    -o PasswordAuthentication=no -o NumberOfPasswordPrompts=1 \
    -o ConnectTimeout=5 -o ConnectionAttempts=1 -o UpdateHostKeys=no \
    -o ControlMaster=no -o ControlPath=none -o ForwardAgent=no -o ForwardX11=no \
    -o ClearAllForwardings=yes unlockuser@192.168.1.10
```

Where BusyBox has no `timeout` applet (see the Stage 0 findings), drop
`timeout 60` and end a silent attempt with Ctrl-C; the daemon ends its
own attempts with a watchdog there.

Expected: `System successfully unlocked.`, then the connection ends —
cleanly (`Connection to 192.168.1.10 closed by remote host.`), by a
reset, or by silence. The silent ending is the one this Mac actually
shows: confirmed by hand over ssh before Stage 1, the connection just
sits there after the unlock text and a hand run needs Ctrl-C (the
daemon's `timeout` ends it instead). The unlock text is what the
classifier reads; how the connection ended changes nothing. Record it
anyway.

Then, still on the router, time how long the Mac takes from that
attempt to a probe showing the booted marker (the first command again,
polled by hand or with `fvunlock status` once the daemon is installed):
with the silent ending, count `unlock_timeout` (60 s) into the
attempt's own elapsed time.

Findings (paste here):

```
booted_probe_output: Permission denied (keyboard-interactive).   (2027-01-01, from the router to the booted Mac at 192.168.0.10; the key not pinned, nothing written)
preboot_probe_output: seen by the daemon, not by hand: a Mac mini powered on from off advertised the pre-boot list, and the daemon went UNLOCKING straight from DOWN (20:46:01). The list itself is logged only with debug '1'
attempt_output: not captured (debug '0'): the daemon logged `unlocked: host=… user=…` — the password was accepted, once
attempt_connection_end: silence — the attempt ran the whole unlock_timeout (20:46:01 → 20:47:01) and was ended by run_with_watchdog, there being no timeout applet on this router; still classified UNLOCKED, from the unlock text
attempt_elapsed_s: 60 (the cap; the password was accepted seconds in)
seconds_to_up_after_unlock: booted and marked 65 s after the attempt began (a probe by hand at 20:47:06); the daemon logged state_up and UP at 20:49:02, its first probe after post_unlock_wait — 3 min 1 s from the attempt's start to UP
```

The first real unlock, 2027-01-01 at 20:46, as `logread -e fvunlock`
shows it (the names are the README's examples):

```
Fri Jan  1 20:46:01 2027 daemon.info sh[9401]: fvunlock: info state: UNLOCKING (was DOWN)
Fri Jan  1 20:47:01 2027 daemon.info sh[9401]: fvunlock: info unlocked: host=192.168.1.10 user=cpgjspoegwgrmymc
Fri Jan  1 20:47:01 2027 daemon.info sh[9401]: fvunlock: info state: POST_UNLOCK_WAIT (was UNLOCKING)
Fri Jan  1 20:49:02 2027 daemon.info sh[9401]: fvunlock: info state_up: host=192.168.1.10
Fri Jan  1 20:49:02 2027 daemon.info sh[9401]: fvunlock: info state: UP (was POST_UNLOCK_WAIT)
```

Counters stayed at `0/3` and `0/3`. No stray `Terminated` line reached
the log when the watchdog killed the attempt.

Optional, and it costs one of the Mac's ten password attempts (owner's
call): one **wrong** password at pre-boot to record the refusal text.
Expected: `Permission denied
(publickey,password,keyboard-interactive).` after the prompt.

Both stages green ⇒ continue with [README.md](../README.md) ("Enabling
and the first real test").
