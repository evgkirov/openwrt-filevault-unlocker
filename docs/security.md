# Security notes for fvunlock

## What the secret is

The unlock account's password — a dedicated, hidden, standard macOS
account with no shell, no admin rights, no Screen Sharing or File Sharing
access (see [mac-setup.md](mac-setup.md)). It is stored on the router in
`/etc/fvunlock/password`, mode `0600`, root, one line.

What a leak buys: a Mac sitting **decrypted at its login window**. No
login session, no admin, no remote access, no Recovery. Anyone who can
type at that Mac still needs a real account's password to get in. That
is the whole blast radius — and it is the same blast radius the Mac has
by simply being powered on in a locked room.

## Where the password goes and does not go

- Read by **`sshpass -f FILE`** only. Never an argument (`ps` shows the
  file path, nothing else), never a shell variable that is logged, never
  on disk outside `/etc/fvunlock`.
- Sent **only** to a host pinned by its ed25519 host key
  (`StrictHostKeyChecking=yes`, `UserKnownHostsFile` is the package's own
  `known_hosts`, `GlobalKnownHostsFile=/dev/null`, no other key type
  offered), **and only** when the Mac advertises a password prompt — the
  pre-boot server, or a booted Mac missing its drop-in. A booted Mac with
  its drop-in (`keyboard-interactive` only) never receives a password.
- Log lines are written through an `awk` filter that reads the password
  from its file and masks every occurrence (`***`), so a debug log of an
  attempt cannot contain it. `no_secret_leak` in the test harness asserts
  the same against `ps` and the logs.

## Threat model

| Who | Can they get the password? | What else could they do anyway? |
|---|---|---|
| Someone on the LAN | No. They can reach the pre-boot server (see below), but the router sends nothing to them: host key mismatch → no password. | They already share the network. |
| Root on the router | Yes — trivially, it's a root-readable file. | Root on the router owns the network anyway. |
| Root on the booted Mac | Not from fvunlock: it never sends the password to a booted Mac. | They already have the decrypted disk. |
| The router, stolen | The password file is on the router's flash. | Physical access to your network gear. |

Any unattended unlocker has the "root on the host = secret" property
(lime documents the same). The mitigations are the dedicated account and
what its password is worth (see above).

## Mandatory measures (do not skip any)

1. The unlock account's password is **unique and used nowhere else**.
2. `/etc/fvunlock/` is `0700`; `password` and `known_hosts` are `0600`,
   root. `fvunlock setup` creates them so; verify: `ls -l /etc/fvunlock/`.
3. The pinned key is taken from the Mac itself and compared by
   fingerprint during `fvunlock setup`.
4. The marker drop-in exists on the Mac ([mac-setup.md](mac-setup.md)
   step 4), so a booted Mac is recognizable without a password.

## Residual risks

- **The pre-boot server accepts passwords from the LAN whatever your
  `sshd_config` says.** It runs from the Preboot volume with its own
  built-in settings. The password that answers it must therefore be
  strong; that is Apple's design, not ours.
- **A booted Mac without its drop-in is indistinguishable from
  pre-boot.** fvunlock then sends the password to a booted Mac — pinned
  by host key, to an account that lands nowhere — but cannot learn it
  was wrong to do so. After three such attempts it stops
  (`state_failed: reason=inconclusive`) and says the drop-in is
  probably missing, rather than keep poking.
- **A wrong stored password costs attempts.** macOS delays after a few
  wrong tries and requires Recovery after ten. fvunlock sends at most
  three (`max_attempts`) before `FAILED`, with a doubling backoff between
  them, and never burns attempts while the Mac is merely booting, off,
  or up.
- **A foreign SSH server on the Mac's address** (IP conflict, spoof) is
  refused by the pinned host key before any password is sent
  (`unknown_hostkey`).

## The attempt budget

| Situation | Counted against | Cap |
|---|---|---|
| Password refused (`Permission denied`) | `attempts` | `max_attempts` = 3, then `FAILED` until `fvunlock reset` |
| Password sent, no answer (close, reset, hang) | `inconsecutive` | `max_inconclusive` = 3, then `FAILED` |
| Mac up, booting, off, unknown key, wrong address | nothing | — |

The daemon never sends a second password while one attempt is still
running (a lock), and `fvunlock unlock` by hand runs through the same
lock and the same counters, so it cannot get around the cap.
