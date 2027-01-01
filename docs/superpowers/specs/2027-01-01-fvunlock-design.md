# fvunlock — design

An OpenWrt package that automatically unlocks a FileVault-encrypted Apple
silicon Mac (macOS 26+) after an unplanned restart, by answering the Mac's
pre-boot SSH prompt from the router. A port of the idea behind
[regulad/lime](https://github.com/regulad/lime) to OpenWrt (musl, BusyBox
`ash`, procd, no systemd, no TPM).

Status: approved by the owner on 2027-01-01. Supersedes the original
brief (`TASK.md`, deleted after approval; section 7 records the deviations).

## 1. Intent

A Mac mini with FileVault on reboots on its own (power cut, kernel panic,
auto-update) and stops at the FileVault pre-boot screen. Until someone
types a password, macOS, Tailscale, Screen Sharing and the normal sshd are
all down, and nobody is near the Mac. On macOS 26 the Mac runs a small SSH
server at pre-boot that accepts a FileVault user's password, unlocks the
disk, and continues booting.

The router (ASUS RT-AX53U, OpenWrt 25.12.x, apk) is on 24/7 in the same
L2 network. The owner wants a service there that notices the Mac waiting
at pre-boot, sends the password, waits for macOS to come up, and records
what happened in the system log. One owner, one Mac, no multi-tenancy.

## 2. Goals, non-goals, anti-goals

### Goals

1. Detect that the Mac is at pre-boot, without sending any secret unless
   the Mac is positively identified and positively at pre-boot.
2. Unlock it over SSH with the unlock account's password and confirm the
   Mac's own "System successfully unlocked." message.
3. Wait for the booted Mac and record the outcome (`unlocked`,
   `boot_timeout`, `unlock_failed`, `state_failed`, `unknown_hostkey`) in
   the system log, viewable with `logread -e fvunlock`.
4. Survive a router reboot unattended: the service starts on its own and
   re-derives its state from what the Mac shows.
5. Never lock the Mac out: at most `max_attempts` consecutive explicit
   refusals, then stop until `fvunlock reset`.
6. Installable as an `.apk` built from a package Makefile; configurable
   through UCI; a `fvunlock` CLI for setup, status, forced unlock and reset.
7. All documentation, comments and commit messages in English.

### Non-goals

- Unlocking without a router on the same L2 segment.
- Logging the user in to macOS after the unlock.
- Intel Macs, macOS below 26.
- Powering the Mac on (WoL, smart plugs) beyond documenting `pmset autorestart`.
- Tailscale integration: the service must not depend on it; the router
  only needs it for the owner's remote administration.
- mDNS discovery, a LuCI page, a Go implementation: optional later stages.

### Anti-goals (a failure even if it "works")

- Sending the password to a host whose pinned host key does not match.
- Sending the password to a booted Mac. If its drop-in is missing it
  cannot be told from pre-boot, so this is bounded instead: at most
  `max_inconclusive` attempts, then `FAILED`.
- Counting anything other than an explicit refusal against the attempt
  limit, or exceeding `max_attempts`.
- The password, or any derivative, appearing in `logread`, `ps`, or on a
  command line.
- A service that needs the Internet, Tailscale, or any host other than the Mac.

## 3. Constraints and established facts

### 3.1 Platform

- Router: ASUS RT-AX53U, MediaTek MT7621, `mipsel_24kc`, 128 MB RAM,
  256 MB flash. OpenWrt 25.12.x with `apk` (confirmed by the owner).
- Packages in the 25.12/24.10 feeds for `mipsel_24kc`: `openssh-client`
  9.9 (~1.0 MB, needs `libopenssl3`, `zlib`) and `sshpass` 1.10 (~70 KB).
  No compilation is needed; the package is shell only.
- Toolchain on the Mac: Docker 29.10 (OrbStack), Python 3.15, OpenSSH 10.6
  client. No Go, no `sshpass` on the host.

### 3.2 How the pre-boot unlock behaves (from lime and Apple sources)

These were not re-measured; stage 1 (section 8) confirms them on the real
Mac before the daemon is written.

- The pre-boot server presents **the same host keys as the booted Mac**
  (`sshd-keygen-wrapper/SSHDWrapper.swift` copies `/etc/ssh` host keys to
  the Preboot volume). A host key therefore identifies the Mac but cannot
  tell pre-boot from booted. This contradicts the brief's assumption that
  the pre-boot key differs; see 4.2.
- Pre-boot offers the OpenSSH defaults: `publickey,password,keyboard-interactive`.
  The booted Mac's sshd reads `/etc/ssh/sshd_config.d/*`; a `Match User`
  drop-in can restrict the unlock account to `keyboard-interactive` only.
  The drop-in cannot affect pre-boot (it lives on the encrypted volume).
- "System successfully unlocked." is sent by PAM during authentication as
  the **instruction** of a keyboard-interactive round with zero prompts,
  then the Mac pivots into macOS and tears the connection down (cleanly,
  with a reset, or by hanging).
- A wrong password always comes back as an explicit refusal.
- macOS slows down after a few wrong passwords and requires Recovery
  after 10. Unknown account names do not consume attempts.
- An unlock account whose shell is `/usr/bin/false` is refused by a booted
  Mac *after* the password is accepted; `/usr/bin/true` works.
- Wi-Fi at pre-boot works from macOS 26.5 (previously joined open or
  WPA2-Personal networks); Ethernet without 802.1X is preferred.

### 3.3 Verified in the OpenSSH source (master, 2027-01-01)

- Client, after the server rejects the `none` attempt and no client method
  is enabled: `fatal("%s@%s: Permission denied (%s).", user, host, authlist)`
  (`sshconnect2.c:545`). The list is the server's "authentications that can
  continue". Exit status 255.
- Server builds that list from enabled methods **filtered by
  `AuthenticationMethods`** (`auth2.c:505-531`, `auth2_method_allowed`).
  With the drop-in, a booted Mac advertises exactly `keyboard-interactive`
  for the unlock account.
- Server passes `PAM_TEXT_INFO` as the instruction of the next
  keyboard-interactive request with zero prompts (`auth-pam.c:889-896`,
  `auth2-chall.c:274-281`).
- Client prints a non-empty instruction to stderr at normal verbosity
  (`sshconnect2.c:2128-2131`), and displays the prompt as
  `(user@host) Password:` (`sshconnect2.c:2150`), which `sshpass` matches.
- Client prints `Permission denied, please try again.` on a refused
  password (`sshconnect2.c:1070`).

## 4. Approaches

### 4.1 Runtime: shell (chosen) or Go binary

- **A — `ash` scripts + `openssh-client` + `sshpass`** (chosen by the owner).
  Zero compilation, `PKGARCH:=all`, ~1.1 MB of dependencies, fast to debug
  on the router. Cost: parsing ssh's text output; covered by the fake-Mac
  tests (5.10) and by stage 1 transcripts.
- **B — Go binary (`golang.org/x/crypto/ssh`, `mipsle` softfloat).** Exact
  protocol control, no `sshpass`/`curl`. 5–8 MB on flash, needs a Go
  toolchain the owner does not have, slower iteration. Kept as the fallback
  if A fails acceptance (section 6).

### 4.2 Telling pre-boot from booted

- **Host key comparison** (as the brief proposed): impossible, the keys are the
  same in both stages (3.2). Dropped.
- **Send the password on every poll and classify the reply** (lime's
  "confirm booted by logging in"): violates acceptance criterion 3 and, with
  a wrong stored password, burns attempts on every heartbeat. Dropped.
- **Authentication-method probe with a Mac-side marker** (chosen). The
  router connects with every client auth method disabled, sends no
  password, and reads the list in `Permission denied (…)`. The Mac carries
  a `sshd_config.d` drop-in that restricts the unlock account to
  `keyboard-interactive` once booted. The host key is still pinned and
  checked on every connection, but for identification only.

### 4.3 Password storage

- **File on the router, `0600`, root** (chosen by the owner). Autonomous
  after any reboot, including a power cut that reboots the router too.
  Exposure equals router compromise; bounded by the unlock account being a
  hidden standard user with no shell, no admin rights and no Screen/File
  Sharing access: a leak yields a Mac sitting at its login window, nothing
  more.
- **`tmpfs` + manual entry after a router reboot**: not autonomous in the
  very scenario the service exists for. Rejected.

### 4.4 Notifications

The brief asked for ntfy/Telegram/Home Assistant notifications. **Removed
from the MVP by the owner**: events go to the system log only. Event names
are kept stable in log lines so a notifier can be added later without
touching the state machine. `notify_url`, `notify_on`, `fvunlock
test-notify` and the `curl` dependency are out.

### 4.5 Test harness

- **Paramiko "fake Mac" in Docker** (chosen). Full control over the three
  pre-boot endings (message, close, hang), the booted marker, a foreign host
  key, and counting received passwords.
- **Real `sshd` in a container**: cannot hang or drop on cue without
  custom PAM modules. Rejected.

## 5. Design

### 5.1 Package layout and dependencies

```
package/fvunlock/
├── Makefile                      # OpenWrt package Makefile, PKGARCH:=all
└── files/
    ├── etc/config/fvunlock       # UCI defaults, conffile
    ├── etc/init.d/fvunlock       # procd init script
    ├── usr/bin/fvunlock          # CLI
    └── usr/libexec/fvunlock/     # sourced shell modules + daemon loop
```

Runtime dependencies: `openssh-client`, `sshpass`. Nothing else: the port
check is the ssh probe itself (`netcat` and `curl` are not needed).

License: AGPL-3.0-only, the same as lime (its `Cargo.toml` says
`AGPL-3.0-only`). The repository root carries the full `LICENSE` text; the
package Makefile sets `PKG_LICENSE:=AGPL-3.0-only` and
`PKG_LICENSE_FILES:=LICENSE`; the README names the license and credits
lime for the idea and the Mac-side recipe (5.9).

State lives in `/var/run/fvunlock/` (tmpfs, mode `0700`, root) and
disappears on router reboot, which is what acceptance criterion 7 wants.
Secrets live in `/etc/fvunlock/` (`0700`, root), created by `fvunlock setup`.

### 5.2 Configuration (`/etc/config/fvunlock`)

```
config fvunlock 'main'
    option enabled '1'
    option host '192.168.1.10'                 # Mac IP, DHCP reservation required
    option user 'unlockuser'                   # FileVault-enabled unlock account
    option password_file '/etc/fvunlock/password'
    option hostkey_file '/etc/fvunlock/known_hosts'   # pinned, known_hosts format
    option poll_interval '10'                  # s, while DOWN/BOOTING/LOCKED/POST_UNLOCK_WAIT
    option heartbeat '60'                      # s, while UP/UNKNOWN/FAILED
    option max_attempts '3'                    # explicit refusals before FAILED
    option max_inconclusive '3'                # inconclusive attempts in a row before FAILED
    option retry_backoff '30'                  # s, doubles after each refusal, cap 900
    option unlock_timeout '60'                 # s, one attempt at most
    option post_unlock_wait '120'              # s, pause after UNLOCKED
    option boot_timeout '300'                  # s, from unlock to UP
    option debug '0'                           # log probe/attempt output (masked)
```

Differences from the brief's config: `mac`, `preboot_hostkey_file`,
`normal_hostkey_file`, `notify_url`, `notify_on` removed; `heartbeat` and
`unlock_timeout` added. `mac` (ARP check) is deferred: the probe's error
text already separates "port closed" from "host down".

Settings are read with `uci -q get fvunlock.main.<name>` when `uci` exists,
otherwise from the file named by `$FVUNLOCK_CONF` (`name='value'` lines).
The second path exists for the test harness (5.10) and is the only test
hook in the product code.

### 5.3 State machine

States: `DOWN`, `BOOTING`, `LOCKED` (pre-boot seen), `UNLOCKING`,
`POST_UNLOCK_WAIT`, `UP`, `UNKNOWN`, `FAILED`.

Every iteration: reload counters, take the probe result (5.4), then:

| Probe result | Meaning | Action | Next |
|---|---|---|---|
| `DOWN` | no route / timeout | log transition | wait `poll_interval` |
| `BOOTING` | port closed or SSH not ready | log transition | wait `poll_interval` |
| `UNKNOWN_KEY` | host key not the pinned one | log `unknown_hostkey` once per transition with the seen key's fingerprint; **no password** | wait `heartbeat` |
| `UNMARKED` | key matches, method list is neither pre-boot nor the marker | log `unexpected_auth_methods` once with the list; **no password** | wait `heartbeat` |
| `UP` | list is exactly `keyboard-interactive` | log transition to `UP` | wait `heartbeat` |
| `LOCKED` | list contains `password` | see below | |

On `LOCKED`:

1. If attempts ≥ `max_attempts` or `inconsecutive` ≥ `max_inconclusive`
   → state stays `FAILED` with its reason; log `state_failed` once per
   transition; no attempt.
2. Else if now < `next_try` → wait `poll_interval`.
3. Else → `UNLOCKING`: run one attempt (5.5). Outcome:
   - `UNLOCKED` → `last_unlock=now`, attempts, `inconsecutive` and the
     backoff back to their initial values (the limit is on *consecutive*
     refusals), log `unlocked`, state
     `POST_UNLOCK_WAIT`, sleep `post_unlock_wait`, then probe every
     `poll_interval` until `UP` (log `state_up`) or `boot_timeout` since
     the unlock (log `boot_timeout` at error level, then follow the probe).
   - `REFUSED` → attempts += 1, `next_try = now + retry_backoff`,
     backoff ×2 (cap 900 s), log `unlock_failed` with attempts/max;
     `inconsecutive` = 0; if attempts ≥ `max_attempts` → `FAILED`
     (reason `refused`, log `state_failed`).
   - `INCONCLUSIVE` → attempts unchanged, `inconsecutive` += 1,
     `next_try = now + retry_backoff`, backoff unchanged, log
     `unlock_inconclusive` with the hint "if the Mac is booted, its
     `sshd_config.d` drop-in is missing". If `inconsecutive ≥
     max_inconclusive` → `FAILED` (reason `inconclusive`, log
     `state_failed`). The password may have been accepted; the next probe
     tells.
   - `NOT_SENT` → nothing counted; state follows the probe.

`inconsecutive` also resets to 0 whenever a probe returns anything but
`LOCKED` (the Mac was seen booting, up, down or with a foreign key in
between). The cap exists because a booted Mac whose drop-in is missing
advertises the pre-boot list *and* accepts the password: it would
otherwise receive the password every cycle forever. `FAILED` therefore has
a reason, `refused` or `inconclusive`, shown by `status`.

`UNKNOWN` and `POST_UNLOCK_WAIT` are left purely by the next probe result.
`FAILED` is sticky across Mac reboots and is cleared only by `fvunlock
reset`; a router reboot clears it with the rest of `/var/run`.

Log levels: `unlocked`, `state_up`, transitions → info; `unlock_failed`,
`unlock_inconclusive`, `boot_timeout` → warning; `state_failed`,
`unknown_hostkey`, `unexpected_auth_methods` → error.

### 5.4 Probe (no secret involved)

```
ssh -F /dev/null -N \
    -o BatchMode=yes -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile="$hostkey_file" -o GlobalKnownHostsFile=/dev/null \
    -o HostKeyAlgorithms=ssh-ed25519 \
    -o PubkeyAuthentication=no -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
    -o ConnectTimeout=5 -o ConnectionAttempts=1 \
    -o UpdateHostKeys=no -o ControlMaster=no -o ControlPath=none \
    -o LogLevel=ERROR \
    "$user@$host"
```

Output and exit status classify the result:

| stderr contains | Result |
|---|---|
| `Permission denied (` … `)` → list L | `password` ∈ L → `LOCKED`; L = `keyboard-interactive` → `UP`; else `UNMARKED` |
| `Host key verification failed` or `REMOTE HOST IDENTIFICATION HAS CHANGED` | `UNKNOWN_KEY` |
| `Connection refused` | `BOOTING` |
| `Connection closed by remote host`, `Connection reset`, `kex_exchange_identification` | `BOOTING` |
| `Connection timed out`, `No route to host`, `Operation timed out`, `Network is unreachable` | `DOWN` |
| anything else | `DOWN`, text logged when `debug=1` |

Only one host key type is pinned (ed25519) and forced with
`HostKeyAlgorithms`, so the Mac cannot present a different, unpinned key of
another type.

### 5.5 Unlock attempt

```
timeout "$unlock_timeout" sshpass -f "$password_file" ssh -F /dev/null -N \
    -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile="$hostkey_file" -o GlobalKnownHostsFile=/dev/null \
    -o HostKeyAlgorithms=ssh-ed25519 \
    -o PreferredAuthentications=keyboard-interactive \
    -o PubkeyAuthentication=no -o PasswordAuthentication=no \
    -o NumberOfPasswordPrompts=1 \
    -o ConnectTimeout=5 -o ConnectionAttempts=1 \
    -o UpdateHostKeys=no -o ControlMaster=no -o ControlPath=none \
    -o ForwardAgent=no -o ForwardX11=no -o ClearAllForwardings=yes \
    "$user@$host"
```

Keyboard-interactive is forced because only that method carries the
"System successfully unlocked." instruction; `-N` guarantees no session is
ever requested. `sshpass -f` keeps the password off the command line.

The combined output is kept in a shell variable (never on disk) and
classified:

| Output | Outcome |
|---|---|
| contains `System successfully unlocked.` | `UNLOCKED` |
| contains `Permission denied` and not the unlock text | `REFUSED` |
| contains the prompt `(user@host) Password:`, neither of the above (close, reset, hang → `timeout`, exit 124) | `INCONCLUSIVE` |
| no prompt seen (refused, timed out, host key failure before the prompt) | `NOT_SENT`; a host key failure also raises `unknown_hostkey` |

Only `REFUSED` counts. An inconclusive attempt cannot be a wrong password
(a wrong one is always an explicit refusal), so it must not consume one of
the Mac's ten attempts.

`fvunlock unlock` runs exactly this attempt under the same lock and the
same counters, so it cannot bypass `max_attempts`; in `FAILED` it refuses
and points to `reset`.

### 5.6 Secrets and logging

- `/etc/fvunlock/` `0700`, `password` and `known_hosts` `0600`, root.
- The password is read only by `sshpass -f` (or the askpass helper, 5.11).
  It is never assigned in the daemon, never passed as an argument.
- The daemon writes info/notice to stdout and warnings/errors to stderr;
  procd forwards both to syslog under the instance name, so `logread -e
  fvunlock` works without `logger`. The test harness reads the same
  streams.
- With `debug=1`, the probe output (no secrets in it) and the attempt
  output are logged. Before logging, the attempt output is passed through
  `awk`, which reads the password from its file and replaces any
  occurrence with `***`; the raw output touches disk only as a `0600` file
  under `/tmp` (tmpfs), deleted in the same iteration.
- `ps` shows `sshpass -f /etc/fvunlock/password ssh …` and nothing else.

### 5.7 CLI `fvunlock`

- `status` — state, since, attempts/max, inconsecutive/max, `FAILED`
  reason, last advertised list, last unlock, next try, plus the hint
  `logread -e fvunlock`.
- `setup` — interactive: host, user, password twice with echo off
  (`stty -echo`), then `scan-hostkey` with a fingerprint check, writes UCI,
  the password file and permissions. It then asks whether the Mac is booted
  right now and runs one probe: list exactly `keyboard-interactive` →
  booted and marked, good; a list containing `password` → **stops without
  enabling the service** and says the drop-in is missing (5.9, step 4);
  host key failure → stops. Enables and starts the service only on
  success.
- `scan-hostkey` — `ssh-keyscan -t ed25519`, prints the fingerprint, asks
  to compare with `sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`
  on the Mac, writes `known_hosts` on confirmation. No `--preboot` /
  `--normal` flags: the key is the same in both stages.
- `unlock` — one attempt now (5.5).
- `reset` — zeroes attempts, `inconsecutive`, backoff and `next_try`,
  clears `FAILED`; the daemon reloads counters each iteration, so it picks
  this up within one interval.

### 5.8 Init script

`/etc/init.d/fvunlock`: `USE_PROCD=1`, `START=95`, starts
`/bin/sh /usr/libexec/fvunlock/daemon.sh` with `respawn 3600 5 5` only when
`enabled=1`. A change to the UCI config restarts the service through a
procd reload trigger.

### 5.9 Mac side (`docs/mac-setup.md`)

1. FileVault on; for a desktop Mac `sudo pmset -a autorestart 1`.
2. Remote Login on, "only these users".
3. Unlock account (lime's recipe, attributed): a random 16 lowercase
   letters name, standard (non-admin), shell `/usr/bin/true`, hidden from
   the login window, Secure Token verified with `sysadminctl
   -secureTokenStatus`, `diskutil apfs updatePreboot /`, listed by
   `fdesetup list -extended`, added to `com.apple.access_ssh`, kept out of
   Screen Sharing and File Sharing. A unique, strong password used nowhere
   else.
4. The marker drop-in `/etc/ssh/sshd_config.d/50-fvunlock.conf`:
   ```
   Match User <unlockuser>
       AuthenticationMethods keyboard-interactive
       KbdInteractiveAuthentication yes
       ForceCommand /usr/bin/false
       DisableForwarding yes
       PermitTTY no
   ```
   checked with `sshd -t` and `sshd -T -C user=<unlockuser>`. This is what
   lets the router recognise a booted Mac. It must be re-created after a
   macOS reinstall.
5. Host key: compare `/etc/ssh/ssh_host_ed25519_key.pub` with the
   fingerprint `fvunlock setup` / `scan-hostkey` shows.
6. A DHCP reservation for the Mac on the router.
7. Planned restarts: `sudo fdesetup authrestart`; the service is not needed.
8. Ethernet preferred; Wi-Fi at pre-boot from 26.5.

### 5.10 Tests (`tests/`)

- `fake-preboot-sshd/`: a paramiko server with a control HTTP port. Modes:
  `booted` (advertises `keyboard-interactive`, accepts the password, no
  session), `preboot` (advertises `publickey,password,keyboard-interactive`;
  correct password → zero-prompt info request "System successfully
  unlocked." then close; wrong → `USERAUTH_FAILURE`), `preboot-drop`
  (closes right after the password), `preboot-hang` (never answers after
  the password), `unknown-key` (different host key), `down` (not
  listening). It counts received passwords per mode. Mode
  `booted-unmarked` advertises the pre-boot list, accepts the password and
  never sends the unlock message (a booted Mac without the drop-in).
- `router/`: an Alpine container (BusyBox `ash`, `openssh-client`,
  `sshpass`) running `daemon.sh` with `FVUNLOCK_CONF`.
- `run.sh`: `docker compose` both, drive the modes, assert on the daemon's
  stderr/stdout and the fake's counters. Covers: criterion 3 (booted → zero
  passwords, state `UP`), 4 (wrong password → exactly `max_attempts`
  refusals, then `FAILED` and `state_failed`), 5 (`unknown-key` → zero
  passwords, `unknown_hostkey`), 6 (`down` → `DOWN`, zero attempts),
  9 (`preboot-drop`, `preboot-hang` → no count, retry after backoff;
  `preboot` after a drop → `UNLOCKED`), 10 (no password string in the
  log streams or in `ps` inside the router container), plus a fresh
  daemon start against `booted` (part of criterion 7), the
  `UNMARKED` case (list `publickey,keyboard-interactive` → zero passwords)
  and `booted-unmarked` → exactly `max_inconclusive` attempts, then
  `FAILED` with reason `inconclusive` and no further attempts.
- Criteria 1, 2, 7, 8 are manual on the real router and Mac.

### 5.11 Packaging and build

`package/fvunlock/Makefile`: `SECTION:=utils`, `DEPENDS:=+openssh-client
+sshpass`, `PKGARCH:=all`, `/etc/config/fvunlock` as conffile, installs
the files from 5.1. `scripts/build-package.sh` runs the OpenWrt 25.12 SDK
inside Docker, symlinks the package into the SDK, runs
`make package/fvunlock/compile`, and copies the `.apk` into `bin/`.
Install on the router: `apk add --allow-untrusted /tmp/fvunlock_*.apk`.

### 5.12 Documentation set

- `README.md`: the single self-service guide the owner follows on both
  the router and the Mac (the agent never touches either). Required parts:
  1. What it is and how it works, in five lines.
  2. Prerequisites: Mac mini with FileVault and Remote Login on Ethernet,
     the router with OpenWrt 25.12 and `apk`, a Mac with Docker for the
     build, a DHCP reservation for the Mac.
  3. Mac side: the complete command checklist from 5.9 (unlock account,
     marker drop-in and its `sshd -T` check, host key fingerprint,
     `pmset autorestart`, `fdesetup authrestart`).
  4. Building the package: one command (`scripts/build-package.sh`) that
     runs the OpenWrt 25.12 SDK in Docker and prints the path of the
     `.apk`; what to do if the SDK download or the build fails.
  5. Installing the package: copying the `.apk` to the router, `apk add
     --allow-untrusted`, what `apk add` pulls in, how to check
     `apk info`.
  6. Minimal working configuration: the full `/etc/config/fvunlock` with
     the defaults, the password file and `known_hosts` created by
     `fvunlock setup` (shown command by command, with the expected
     prompts and the fingerprint comparison), or written by hand; the
     permissions each file must have.
  7. Enabling, starting and verifying: `fvunlock status`, `logread -e
     fvunlock`, what the `UP` line looks like before the first real test,
     and how to run the real test (a plain restart of the Mac).
  8. States and log events, limitations, links to `docs/security.md`,
     `docs/troubleshooting.md`, `docs/decision.md`.
  9. License (AGPL-3.0-only) and credit to lime.
  Every command in the README is one the owner can paste unchanged, and
  every expected output is shown, so the owner never needs the agent to
  interpret what the router printed.
- `docs/mac-setup.md`: 5.9 with commands and the reasoning behind each
  step (why `/usr/bin/true`, why the drop-in, what the Secure Token is);
  the README carries the checklist itself.
- `docs/security.md`: threat model, mandatory measures, residual risks
  (router compromise → Mac at the login window; Wi-Fi pre-boot exposure;
  the pre-boot server accepts passwords from the LAN whatever sshd says),
  attempt budget.
- `docs/troubleshooting.md`: states, how to read logs, manual probe and
  manual unlock commands, `unknown_hostkey`, `unexpected_auth_methods`,
  `FAILED` and `reset`.
- `docs/decision.md`: A vs B, password storage, notifications cut; stage 0
  and stage 1 findings with exact transcripts and timings.

## 6. Acceptance criteria

| # | Scenario | Expected |
|---|---|---|
| 1 | Power cut, Mac on Ethernet | Mac unlocks unattended, macOS boots, normal SSH reachable, `logread -e fvunlock` shows `unlocked` then `state_up` |
| 2 | Same over Wi-Fi (26.5+) | Same, or a documented limitation |
| 3 | Mac already booted | No password ever sent (fake counters at zero), state `UP` |
| 4 | Wrong password | At most `max_attempts` refusals, then `FAILED` and `state_failed` |
| 5 | Foreign SSH server on the Mac's IP | No password sent, `unknown_hostkey` |
| 6 | Mac off | `DOWN`, no attempts |
| 7 | Router reboot | Service starts by itself, state derived from the Mac |
| 8 | `fdesetup authrestart` | `BOOTING` → `UP`, no attempts |
| 9 | Network breaks during unlock | `unlock_timeout`, no count, retry after backoff |
| 10 | Leak check | Password absent from `logread`, `ps`, test logs |

Resources: under 5 MB RAM and 1% CPU idle on MT7621 (a sleeping `ash` loop
plus one ssh process per probe).

## 7. Deviations from the original brief

The brief (`TASK.md`) was deleted once this design was approved. Each
departure from it is listed here so the reasoning stays available.

| Brief | This design | Why |
|---|---|---|
| §1.3, §2.3: pre-boot host key differs; state by key | Same key in both stages; state by advertised auth methods; one pinned key file | Fact from Apple's sources (3.2) |
| `scan-hostkey --preboot|--normal` | `scan-hostkey` | Same |
| §3.1 `mac`, two host key files, `notify_url`, `notify_on` | removed; `heartbeat`, `unlock_timeout` added | 4.2, 4.4, probe covers reachability |
| §3.3 notifications, `test-notify` | events in the system log only | Owner's decision |
| §2.3 loop polls uniformly every `poll_interval` | `heartbeat` while `UP` | ~8 600 refused probe connections a day would land in the Mac's logs otherwise |
| "Shell-сессия не открывается" verified by return code | `-N`, outcome by output text | Return codes do not distinguish the endings |
| §6 Mac setup | adds the drop-in and `/usr/bin/true` | Needed for detection and for lime's booted-Mac behaviour |

## 8. Verification on real hardware (plan stages 0 and 1)

**Who runs what.** The agent works on the owner's Mac only. It has no
access to the router (owner's decision), never reboots the Mac, never
spends a password attempt and never changes the live router: a failed
first unlock leaves the Mac at FileVault with nobody present, and a
reboot would kill the agent's own session if this Mac is the target.
Everything on the router and on the Mac at pre-boot is run by the owner
from the README (5.12); the plan gives the agent no step that presumes
otherwise. The agent's part is the Docker harness (5.10), the package,
the scripts and the documents; the owner pastes the router's output back
into the chat when a stage needs interpreting, and the agent records
what was learned in `docs/decision.md`. The Docker harness is built
before any hardware step because it does not depend on stage 1.

Before the daemon is written:

- Stage 0, on the router: `cat /etc/openwrt.release`, free flash, `apk add
  openssh-client sshpass` works, `/dev/pts/0` exists (sshpass needs a
  pty), `timeout --help` answers (BusyBox applet; otherwise a watchdog is
  used), `logread` present.
- Stage 1, router and Mac: scan the ed25519 key booted and at pre-boot
  (plain `sudo shutdown -r now`, not authrestart) and compare; run the
  probe in both stages and record the lists; run the attempt command with
  a `0600` password file and `-v`, record the output, exit status, how the
  connection ends and timings; time from unlock to a `UP` probe;
  optionally one wrong password at pre-boot to record the refusal text
  (costs one of ten; the owner decides whether to spend it).
  Findings go into `docs/decision.md` and fix the constants in 5.4/5.5.

## 9. Risks and fallbacks

- Pre-boot advertises a different list on the owner's Mac → the probe rule
  is adjusted to the stage 1 transcript; `UP` stays "exactly
  `keyboard-interactive`".
- `sshpass` misbehaves on musl/pty → `SSH_ASKPASS=/usr/libexec/fvunlock/askpass`
  with `SSH_ASKPASS_REQUIRE=force` (OpenSSH ≥ 8.4), the helper `cat`s the
  password file; "password was sent" is then observed through a marker
  file the helper creates.
- BusyBox `timeout` missing → background the attempt and `kill` it after
  `unlock_timeout`.
- Host keys change after a macOS reinstall → `unknown_hostkey`, re-pin with
  `scan-hostkey`; documented.
- `openssh-client` pulls `libopenssl3` (~2.5 MB): fits in 256 MB flash.
- Wi-Fi at pre-boot on 26.0–26.4 does not work: Ethernet, documented.
- Marker drop-in missing on a booted Mac: indistinguishable from pre-boot.
  `setup` refuses to enable the service; the daemon stops after
  `max_inconclusive` attempts with reason `inconclusive`.

## 10. Left to the builder

- Module split under `/usr/libexec/fvunlock/` and function names.
- Dockerfiles, compose file and the paramiko control API, as long as the
  modes and counters in 5.10 exist.
- The SDK Docker image and how the SDK is fetched.
- Exact wording of the docs; the sections in 5.12 are required.
- Whether `logger` is used in addition to procd's stream capture.

## 11. Decisions

| Decision | By |
|---|---|
| Approach A (shell + openssh-client + sshpass) | owner |
| Password in a file on the router | owner |
| No notifications in the MVP, log only | owner |
| OpenWrt 25.12.x / apk on the router | owner |
| Documentation, comments, commits in English | owner |
| License AGPL-3.0-only, same as lime; delete `TASK.md` once this design is approved | owner |
| No router access for the agent; README is the complete self-service installation guide (build, install, minimal config, Mac steps) | owner |
| State by advertised auth methods with a Mac-side drop-in | designer, from lime and OpenSSH sources; owner did not object |
| ed25519-only pin, `heartbeat`, `unlock_timeout`, refusal-only counting, procd log capture, paramiko fake | designer |
| Cap of `max_inconclusive` on inconclusive attempts, `setup` refusing to enable without the marker, hardware steps owner-run | designer, after the builder check |
