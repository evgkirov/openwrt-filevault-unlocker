# fvunlock — a router that unlocks your FileVault Mac

When a FileVault-encrypted Mac restarts on its own — a power cut, a
kernel panic — it waits at a pre-boot screen for someone to type its
password. macOS 26 keeps a small SSH server alive there, and that server
accepts one password and unlocks the disk.

fvunlock is a daemon for an OpenWrt router on the same network. It
watches for the Mac, checks the Mac's own SSH host key, and answers that
one prompt with the password of a dedicated unlock account. Once the Mac
is booted, fvunlock never sends it a password again: a marker configured
on the Mac tells a booted Mac from one that is waiting, and no password
is ever sent without the Mac asking for one first.

Every event ends in the router's system log: `logread -e fvunlock`.

Built for an ASUS RT-AX53U (OpenWrt 25.12, `ramips/mt7621`), as shell
(`ash`) + `openssh-client` + `sshpass`, no notifications. AGPL-3.0-only;
the idea and the Mac-side recipe come from
[lime](https://github.com/regulad/lime) by regulad.

## Prerequisites

- A Mac (Apple silicon, macOS 26+) with FileVault on and Remote Login on,
  on **Ethernet** (Wi-Fi at pre-boot works from macOS 26.5).
- An OpenWrt 25.12 router with `apk` and free flash for ~5 MB of
  packages.
- Any Mac/Linux box with Docker, to build the package.
- The router and the Mac on the same network, with a **DHCP reservation
  for the Mac** on whatever hands out addresses there: that router when
  it is the gateway, otherwise the main gateway.

## Mac side

Run once, on the Mac, as your admin account. The why of every step is in
[docs/mac-setup.md](docs/mac-setup.md).

```sh
# FileVault on, restart after a power cut (a desktop Mac):
sudo fdesetup status
sudo pmset -a autorestart 1

# The unlock account: 16 random lowercase letters, no shell, hidden:
FVUSER=$(openssl rand -base64 96 | LC_ALL=C tr -dc 'a-z' | head -c 16); echo "$FVUSER"
sudo sysadminctl -addUser "$FVUSER" -fullName "FileVault unlock" -shell /usr/bin/true \
     -password - -adminUser YOUR_ADMIN -adminPassword -
sudo sysadminctl -secureTokenStatus "$FVUSER"
sudo dseditgroup -o edit -a "$FVUSER" -t user com.apple.access_ssh
sudo dscl . -create "/Users/$FVUSER" IsHidden 1
sudo diskutil apfs updatePreboot /
sudo fdesetup list -extended

# The marker drop-in (a booted Mac then answers keyboard-interactive only):
sudo tee /etc/ssh/sshd_config.d/50-fvunlock.conf <<EOF
Match User $FVUSER
    AuthenticationMethods keyboard-interactive
    KbdInteractiveAuthentication yes
    ForceCommand /usr/bin/false
    DisableForwarding yes
    PermitTTY no
EOF
sudo sshd -t
sudo sshd -T -C user="$FVUSER" | grep -Ei '^(authenticationmethods|kbdinteractiveauthentication|forcecommand)'

# The fingerprint the router will ask you to compare:
sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Keep the account out of Screen Sharing and File Sharing in System
Settings. System Settings › General › Sharing › Remote Login must be on
("Only these users" is fine — the account was added to that group
above).

Planned restarts don't need any of this: `sudo fdesetup authrestart`
unlocks the disk for that one boot.

## Building the package

Every release is on the repository's [Releases](https://github.com/evgkirov/openwrt-filevault-unlocker/releases) page — `fvunlock-<version>-r<release>.apk` and its `.sha256`, built by GitHub Actions from the tag of the same name. To build it yourself instead, on the machine with Docker, from the repository root:

```sh
./scripts/build-package.sh
```

It downloads the OpenWrt SDK (25.12.7, `ramips/mt7621`) into
`.build-cache/` on the first run, builds the package in a Docker image,
and prints the artifact path as its last line:

```
bin/fvunlock-0.1.1-r1.apk
```

Re-run it after any change: the SDK stays cached, a build takes a few
minutes. If the SDK download fails, re-run — it resumes from scratch but
`curl` retries three times; if the *build* fails on a missing host
tool, that tool is added to `scripts/sdk/Dockerfile`, never worked
around in the package.

## Installing on the router

```sh
# Copy the package over ssh: since OpenSSH 9.0, scp speaks SFTP, which the
# router's sshd does not serve ("scp: Connection closed"). scp -O works
# too on a default image, which carries Dropbear's own scp.
ssh root@<router> 'cat > /tmp/fvunlock-0.1.1-r1.apk' < bin/fvunlock-0.1.1-r1.apk
ssh root@<router>
apk add --allow-untrusted /tmp/fvunlock-0.1.1-r1.apk
```

`apk add` also pulls in the runtime dependencies: `openssh-client` (`ssh`),
`openssh-keygen` and `openssh-client-utils` (`ssh-keyscan`, and the
`ssh-keygen` that reads a fingerprint — Dropbear's cannot), and `sshpass`.
Afterwards `apk info fvunlock` introduces the package as `fvunlock-0.1.1-r1`
and describes it; `apk info -R fvunlock` lists its dependencies as `libc`,
`openssh-client`, `openssh-client-utils`, `openssh-keygen`, `sshpass`.

OpenWrt enables and starts the service as the package installs — its rule
for every package with an init script. With nothing configured yet the
daemon only logs `config: host must be set` once a minute and sends
nothing; `fvunlock setup`, or the configuration below, finishes it.

A later upgrade does not restart the running daemon by itself: procd
keeps an instance whose command did not change. After `apk add` of a new
version, run `/etc/init.d/fvunlock restart`; that is what makes the new
code run — and, on a router upgraded from `0.1.0-r1`, what makes the
daemon's lines reach the log at all.

## Minimal working configuration

The package ships `/etc/config/fvunlock` with every option and its
default:

```
# /etc/config/fvunlock - as the package ships it. fvunlock setup fills in
# host, user, the password file and the host key; the by-hand alternative
# is in README.md. Every option may also be missing: the code falls back
# to the same defaults, except that a missing enabled means 0.

config fvunlock 'main'
	# The daemon runs only when this is 1. The service is enabled as the
	# package installs (OpenWrt's rule for packages with an init script);
	# until fvunlock setup fills in host, user, password file and key, the
	# daemon only logs "config: ..." and sends nothing.
	option enabled '1'
	# The Mac's address (IP or host name); keep it stable with a DHCP
	# reservation on this router.
	option host ''
	# The FileVault-enabled unlock account on the Mac.
	option user ''
	# The unlock account's password, one line; only sshpass -f reads it.
	option password_file '/etc/fvunlock/password'
	# The pinned Mac host key (known_hosts format, ed25519 only).
	option hostkey_file '/etc/fvunlock/known_hosts'
	# Seconds between probes while DOWN, BOOTING, LOCKED, POST_UNLOCK_WAIT.
	option poll_interval '10'
	# Seconds between probes while UP, UNKNOWN, FAILED.
	option heartbeat '60'
	# Explicit refusals in a row before FAILED.
	option max_attempts '3'
	# Inconclusive attempts in a row before FAILED.
	option max_inconclusive '3'
	# Seconds before the first retry; doubles after each refusal, cap 900.
	option retry_backoff '30'
	# One attempt takes at most this many seconds.
	option unlock_timeout '60'
	# Seconds of quiet after UNLOCKED before probing the booting Mac again.
	option post_unlock_wait '120'
	# Seconds from the unlock to the first UP; past that, boot_timeout.
	option boot_timeout '300'
	# 1 logs the probe and attempt output, with the password masked.
	option debug '0'
```

### The guided way: fvunlock setup

On the router:

```sh
fvunlock setup
```

as it goes:

```
fvunlock: info setup: the Mac's address, the unlock account and its password, then its host key
Mac address (IP or host name): 192.168.1.10
Unlock account (user name on the Mac): cpgjspoegwgrmymc
Password of the unlock account: ********
Once more: ********
192.168.1.10 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI…
256 SHA256:AbCdEf… 192.168.1.10 (ED25519)
compare it on the Mac with: sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
Write this key? [y/N] y
Is the Mac booted right now? [y/N] y
fvunlock: info setup: the Mac is booted and marked; no password will be sent to it
setup: done
```

Between the two fingerprint lines is the one moment that matters:
compare the `SHA256:…` the router printed with what
`sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` printed on the
Mac ([mac-setup.md](docs/mac-setup.md) step 5), and only then answer
`y`. The passwords are typed blind (echo off). On the last question:
answer `y` **while the Mac is booted** — setup then runs the marker probe
itself and refuses to enable the service if the Mac doesn't answer
`keyboard-interactive` (it says what to fix, and does not enable
anything).

`setup` writes `/etc/fvunlock/password` and `/etc/fvunlock/known_hosts`
(`0600` in a `0700` directory), sets `host`, `user` and `enabled '1'`,
enables and starts the service, and prints `setup: done`.

### The by-hand alternative

```sh
mkdir -p -m 700 /etc/fvunlock
printf '%s\n' 'THE UNLOCK PASSWORD' > /etc/fvunlock/password
ssh-keyscan -T 5 -t ed25519 192.168.1.10 > /etc/fvunlock/known_hosts
ssh-keygen -lf /etc/fvunlock/known_hosts   # compare with the Mac's own fingerprint!
chmod 600 /etc/fvunlock/password /etc/fvunlock/known_hosts
uci set fvunlock.main.host='192.168.1.10'
uci set fvunlock.main.user='cpgjspoegwgrmymc'
uci set fvunlock.main.enabled='1'
uci commit fvunlock
```

## Enabling, starting, verifying

```sh
/etc/init.d/fvunlock enable
/etc/init.d/fvunlock start
```

(`fvunlock setup` already did both when it ended with `setup: done`.)

With the Mac booted, within a minute:

```sh
fvunlock status
```

```
state=UP
enabled=1
since=1767264000
attempts=0/3
inconsecutive=0/3
reason=
last_unlock=0
next_try=0
last_list=keyboard-interactive
hint=logread -e fvunlock
```

and the log shows the Mac recognized and left alone — one line, as
`logread -e fvunlock` prints it:

```
Sun Jan  4 09:15:02 2027 daemon.info sh[1234]: fvunlock: info state: UP (was -)
```

(`sh[1234]` is procd's tag for the daemon's output, its command's first
word and pid; `daemon.info` is a line the daemon wrote to stdout,
`daemon.err` one of its warnings or errors. Below, lines are shown
without the time and the tag. `was -` is the daemon's state before its
first probe. If the Mac is mid-boot or off when the daemon starts, the
first line reads `state: BOOTING (was -)` or `state: DOWN (was -)`
instead, and follows the Mac up; the `fvunlock: info probe: result=…`
lines appear with `debug '1'`.)

## Before the first real test

Two short checklists on the real hardware, in
[docs/decision.md](docs/decision.md):

- **Stage 0** — the router can host this: release, free flash, the
  dependencies install, sshpass gets its pty, `logread` exists, and
  whether BusyBox has `timeout` (without it — as on the RT-AX53U image —
  the daemon ends attempts with a watchdog of its own).
- **Stage 1** — the Mac and the router agree: the marker probe by hand,
  booted and at pre-boot, one timed attempt, and how long the Mac takes
  from unlock to `UP`.

Run both, and paste anything that differs from the documented
expectations back into the repository's chat.

## The first real test

With everything above green and the Mac booted (`fvunlock status` shows
`state=UP`), on the Mac — or switch it on from off, which is the same
from the router's point of view, starting from `DOWN`:

```sh
sudo shutdown -r now
```

On the router, watch it happen:

```sh
logread -f -e fvunlock
```

Expected — this is the first real unlock, as the router logged it (a
Mac mini powered on from off; the names are the README's examples):

```
Fri Jan  1 20:46:01 2027 daemon.info sh[9401]: fvunlock: info state: UNLOCKING (was DOWN)
Fri Jan  1 20:47:01 2027 daemon.info sh[9401]: fvunlock: info unlocked: host=192.168.1.10 user=cpgjspoegwgrmymc
Fri Jan  1 20:47:01 2027 daemon.info sh[9401]: fvunlock: info state: POST_UNLOCK_WAIT (was UNLOCKING)
Fri Jan  1 20:49:02 2027 daemon.info sh[9401]: fvunlock: info state_up: host=192.168.1.10
Fri Jan  1 20:49:02 2027 daemon.info sh[9401]: fvunlock: info state: UP (was POST_UNLOCK_WAIT)
```

How to read it. The attempt takes the whole `unlock_timeout` (60 s):
the Mac's connection goes silent after the unlock text, and the daemon
ends it itself — the password was accepted seconds in, and the counters
stay at `0/3`. The Mac booted about a minute after the attempt began;
`UP` follows once `post_unlock_wait` (120 s) is over, three minutes
after the switch-on. A Mac restarted from booted (`sudo shutdown -r
now`) is expected to begin with `state: BOOTING (was UP)` — its port
goes away while it restarts — and to go on the same way; `probe:` lines
appear only with `debug '1'`.

The Mac sits decrypted at its login window — that is the goal; nobody
is logged in. If the password were wrong, you would see
`unlock_failed: attempts=1/3 …` instead and, after the third,
`state_failed: reason=refused`, after which `fvunlock reset` (after
fixing the password) starts it over.

## States, events, limitations

- States: `DOWN`, `BOOTING`, `LOCKED`, `UNLOCKING`, `POST_UNLOCK_WAIT`,
  `UP`, `UNKNOWN`, `FAILED`; events and their meanings:
  [docs/troubleshooting.md](docs/troubleshooting.md) — the same table the
  log speaks in. The whole CLI: `fvunlock status`, `fvunlock setup`,
  `fvunlock scan-hostkey [--force]`, `fvunlock unlock` (one attempt, now,
  through the daemon's own lock and counters), `fvunlock reset`.
- What the password can and cannot cost, where it is stored, who can
  read it: [docs/security.md](docs/security.md).
- Limitations, plainly: the pre-boot SSH server accepts passwords from
  the LAN no matter what the Mac's `sshd_config` says (Apple's design —
  keep the LAN trusted and the password strong); a Mac without its
  drop-in is indistinguishable from pre-boot (fvunlock stops after three
  attempts and says so, rather than send more); Wi-Fi at pre-boot needs
  macOS 26.5+ (use Ethernet); after a macOS reinstall, re-create the
  drop-in and re-pin the host key (`fvunlock scan-hostkey`); the
  account's password, when changed, must be updated on the router at
  once.
- Why ash and not Go, why a password file, why no notifications:
  [docs/decision.md](docs/decision.md).
- What changed, release by release: [CHANGELOG.md](CHANGELOG.md).

## License and credit

AGPL-3.0-only; see [LICENSE](LICENSE). The approach — probe the
advertised auth methods, pin the host key, answer the pre-boot prompt
through a dedicated account — and the Mac-side setup recipe are taken
from [lime](https://github.com/regulad/lime) by regulad (AGPL-3.0);
this project ports the idea to OpenWrt in POSIX shell.
