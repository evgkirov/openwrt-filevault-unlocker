# Mac setup for fvunlock

Every command here runs **on the Mac**, as your admin account. Do them once;
afterwards the router's `fvunlock setup` (see [README.md](../README.md))
only asks you to compare one fingerprint.

The idea and most of this recipe come from
[lime](https://github.com/regulad/lime) (AGPL-3.0, regulad); what differs
here is the router side. What the pre-boot SSH server is, and where every
claim below comes from, is documented in lime's *Sources* section — worth
reading once.

What this achieves: after an unplanned restart (a power cut, a kernel
panic), the Mac waits at the FileVault pre-boot screen, where a small SSH
server accepts a FileVault user's password and unlocks the disk. The
router notices that, checks the Mac's host key, and sends the password of
a dedicated unlock account. A Mac that is already booted never gets a
password: it advertises a marker that only a booted Mac can carry.

## 1. FileVault and automatic restart

```sh
sudo fdesetup status          # must say "FileVault is On"
sudo pmset -a autorestart 1   # start up again after a power failure
```

`pmset -a autorestart 1` matters only for a desktop Mac (the Mac mini
here): a laptop on battery never restarts on its own anyway. fvunlock
unlocks a Mac that has restarted; it cannot start one. On macOS 26 this
maps to System Settings › Energy › "Start up automatically after a power
failure" — check the box there if you prefer the GUI.

## 2. Remote Login

System Settings › General › Sharing › **Remote Login: on**, "Only these
users". (When "All users" is chosen the group in step 3 does not exist and
the `if` there simply skips itself.)

The unlock happens over SSH on your LAN, both before and after the disk
is unlocked; the Mac's own sshd is used only to tell a booted Mac apart
(step 4).

## 3. The unlock account

A separate, hidden, standard account whose only purpose is to carry a
FileVault password. Run this on the Mac, with your **admin account's
name** in place of `YOUR_ADMIN`:

```sh
# An unguessable name: 16 random lowercase letters, e.g. cpgjspoegwgrmymc.
# Keep it: it goes into the router's config as "user".
FVUSER=$(openssl rand -base64 96 | LC_ALL=C tr -dc 'a-z' | head -c 16); echo "$FVUSER"

# A standard user whose shell runs nothing. Your admin credentials grant
# it a Secure Token. Both -password and -adminPassword are "-" and are
# typed when asked, so nothing lands in your shell history.
sudo sysadminctl -addUser "$FVUSER" -fullName "FileVault unlock" -shell /usr/bin/true \
     -password - -adminUser YOUR_ADMIN -adminPassword -

# Check it got a Secure Token. If it says "DISABLED", grant one, then
# re-run the updatePreboot and fdesetup lines further down:
sudo sysadminctl -secureTokenStatus "$FVUSER"
#   sudo sysadminctl -secureTokenOn "$FVUSER" -password - -adminUser YOUR_ADMIN -adminPassword -

# Let it through Remote Login, if that allows only some users.
if dscl . -read /Groups/com.apple.access_ssh RecordName >/dev/null 2>&1; then
    sudo dseditgroup -o edit -a "$FVUSER" -t user com.apple.access_ssh
    dseditgroup -o checkmember -m "$FVUSER" com.apple.access_ssh   # must say "yes ..."
fi

# Hide it from the login window.
sudo dscl . -create "/Users/$FVUSER" IsHidden 1

sudo diskutil apfs updatePreboot /
sudo fdesetup list -extended          # the account must be listed

# Last, in System Settings › General › Sharing, keep the account out of
# Screen Sharing and File Sharing ("Allow access for: Only these users").
```

Give this account **a unique, strong password used nowhere else** — it is
the password the router will store.

Why it is set up this way:

- **A separate account:** any FileVault-enabled account can answer the
  pre-boot unlock. A dedicated one keeps *your* password off the router.
  If the router is compromised, the leak buys exactly one thing: a Mac
  sitting decrypted at its login window — no login, no admin, no remote
  session.
- **A random name:** unknown account names are refused without using any
  of the Mac's limited password attempts; 16 random lowercase letters stop
  a stranger on the network from burning them.
- **The Secure Token** is what lets an account unlock FileVault. Creating
  it with your admin's credentials grants one; `diskutil apfs
  updatePreboot /` syncs it to the Preboot volume, and `fdesetup list
  -extended` must show the account for the pre-boot server to accept it.
- **`/usr/bin/true` as its shell, not `/usr/bin/false`:** macOS turns away
  an account whose shell is exactly `/usr/bin/false` after accepting its
  password. `true` also runs nothing: on a booted Mac sshd runs the
  drop-in's `ForceCommand` (step 4) through the account's shell, which
  ignores it. (An account that already has `/usr/bin/false` can be
  switched: `sudo dscl . -create "/Users/$FVUSER" UserShell /usr/bin/true`.)
- **Changing this password later:** do it with its old password or your
  admin's, so FileVault stays in step, then update the router's password
  file at once (`fvunlock setup` again). A wrong stored password costs
  one of the Mac's attempts on every retry.

## 4. The marker drop-in (required)

A booted Mac must be recognizable *without* sending it a password. This
drop-in restricts the unlock account to a password login — and nothing
else:

```sh
sudo tee /etc/ssh/sshd_config.d/50-fvunlock.conf <<EOF
Match User $FVUSER
    AuthenticationMethods keyboard-interactive
    KbdInteractiveAuthentication yes
    ForceCommand /usr/bin/false
    DisableForwarding yes
    PermitTTY no
EOF

sudo sshd -t                          # no output: the configuration is valid
sudo sshd -T -C user="$FVUSER" | grep -Ei '^(authenticationmethods|kbdinteractiveauthentication|forcecommand)'
```

It must print these three lines — in this order, with these capital
letters, which are how macOS's `sshd -T` names its directives (the grep
is case-insensitive, so it finds them either way):

```
KbdInteractiveAuthentication yes
ForceCommand /usr/bin/false
AuthenticationMethods keyboard-interactive
```

`AuthenticationMethods any` and no `ForceCommand` line mean the `Match`
did not apply: `$FVUSER` is unset in that shell (a new terminal — set it
again) or the drop-in was not saved.

What each line is for:

- **`AuthenticationMethods keyboard-interactive`** is the marker itself.
  The pre-boot server advertises OpenSSH's defaults
  (`publickey,password,keyboard-interactive`); the booted Mac offers
  exactly `keyboard-interactive` for this account. That difference is how
  the router tells the two stages apart, with no password involved.
- **`KbdInteractiveAuthentication yes`** keeps this account able to log
  in on a Mac whose password logins you have turned off
  (`PasswordAuthentication no` is usually paired with
  `KbdInteractiveAuthentication no`, which would drop the connection
  before the marker could ever be seen). Only this account is affected.
  If `sshd -T` still shows `no`, a `Match` block of yours that sshd reads
  earlier sets it first — the first value sshd reads wins.
- **`ForceCommand /usr/bin/false`, `DisableForwarding`, `PermitTTY no`:**
  the account lands nowhere: no shell, no command, no forwarding. (Unlike
  lime, fvunlock never sends a password to a booted Mac, but the account
  is still a real login-capable account; this dead-ends it.)

None of this reaches the pre-boot unlock: the file lives on the
FileVault-encrypted Data volume, which is still locked at that moment;
the pre-boot server reads only its own built-in settings. A macOS
reinstall recreates `/etc/ssh` from a template — **re-create the drop-in
after a reinstall**, or a booted Mac becomes indistinguishable from
pre-boot and the router stops after three attempts
(`state_failed: reason=inconclusive`) rather than ever sending a password.

## 5. The host key to pin

```sh
sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

fvunlock pins exactly one key: the Mac's ed25519 host key, presented both
at pre-boot and booted. The fingerprint this prints is what you compare
against what `fvunlock setup` / `fvunlock scan-hostkey` shows on the
router, in the same terminal session if you can. Take the key from the
Mac itself, not from an unverified `ssh-keyscan` from elsewhere.

## 6. A stable address

A DHCP reservation for the Mac on whatever hands out addresses on your
LAN, so the Mac always answers at the address in the router's config: on
the OpenWrt router itself when it is the gateway (LuCI › Network › DHCP
and DNS › Static Leases), otherwise on the main gateway — an OpenWrt box
that only bridges or gives access has no leases to reserve
(`cat /tmp/dhcp.leases` on it is empty). The router identifies the Mac
by host key, but it must be able to *reach* it.

## 7. Restarts you plan

```sh
sudo fdesetup authrestart
```

For a restart you plan, this unlocks the disk for that one boot and
nobody needs fvunlock. fvunlock is for the restarts nobody planned; both
can coexist.

## 8. Ethernet or Wi-Fi

Ethernet preferred. Over Wi-Fi, Apple lists previously joined open or
WPA2-Personal networks at pre-boot from **macOS 26.5** on; on 26.0–26.4 a
restarted Mac has no network until the disk is unlocked, and no unlocker
can reach it. A USB/TB Ethernet adapter stays off after a restart until
someone logs in and approves it, unless System Settings › Privacy &
Security › "Allow accessories to connect" is set to **Always**.
