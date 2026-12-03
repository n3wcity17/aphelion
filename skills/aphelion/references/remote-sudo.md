# Remote `sudo` Permissions (`NOPASSWD`)

Aphelion runs all SSH commands with `BatchMode=yes` and keeps privilege and
credential management strictly on the remote host. If a remote command invokes
`sudo` without a TTY or cached credentials, it fails immediately with:

```text
sudo: interactive authentication is required
```

or:

```text
sudo: a password is required
```

When normal workspace builds/tests do not need root, prefer running without
`sudo`. When an agent legitimately needs to install packages or manage system
services on a remote dev host, grant `NOPASSWD` on the remote machine via
`visudo`.

## Configure `NOPASSWD` on the Remote Host

Log in interactively to the remote host and create a drop-in file under
`/etc/sudoers.d/` using `visudo` (which validates syntax before saving):

```bash
sudo visudo -f /etc/sudoers.d/<username>
```

Choose **one** of the two scopes below and replace `<username>` with your remote
Linux username (check with `whoami`):

### Option A: Least-privilege (recommended for shared or multi-user hosts)

Allow passwordless `sudo` only for specific commands (for example, `apt` /
`apt-get`):

```sudoers
<username> ALL=(ALL) NOPASSWD: /usr/bin/apt-get, /usr/bin/apt
```

### Option B: Full `NOPASSWD` (convenient for dedicated dev VMs/containers)

```sudoers
<username> ALL=(ALL:ALL) NOPASSWD: ALL
```

Ensure strict `sudoers.d` permissions:

```bash
sudo chmod 0440 /etc/sudoers.d/<username>
```

## Common Pitfalls

1. **Invalid filename in `/etc/sudoers.d/`:** `sudo` silently ignores files
   whose names contain `.` or `~` (for example, `alice.conf` will be ignored;
   use `alice`).
2. **Rule order if editing `/etc/sudoers` directly:** `sudoers` uses the
   **last** matching rule. If you edit `/etc/sudoers` instead of
   `/etc/sudoers.d/`, place your `NOPASSWD` line **after**
   `%sudo ALL=(ALL:ALL) ALL` so the group rule does not override it.
3. **Never bypass `visudo`:** A syntax error in `/etc/sudoers` can lock out
   `sudo` for all users.

## Verify

On the remote host (clear cached sudo timestamp first with `sudo -k`):

```bash
sudo -k && sudo -n true
```

From your local machine over non-interactive SSH:

```bash
ssh -o BatchMode=yes <host> 'sudo -n true'
```

Both commands should exit `0` with no output or prompt.

## Revoke

To remove passwordless `sudo` access later:

```bash
sudo rm /etc/sudoers.d/<username>
```
