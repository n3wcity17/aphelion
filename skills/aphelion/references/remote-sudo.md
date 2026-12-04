# Remote `sudo` Permissions (`NOPASSWD`)

`aphelion.sh` uses `BatchMode=yes` SSH, so non-TTY `exec` fails if `sudo` requires a password:
`sudo: interactive authentication is required` or `sudo: a password is required`.

For occasional interactive `sudo`, run `aphelion.sh exec --tty -- sudo ...` (allocates a remote PTY when you have an interactive terminal). For fully autonomous agent runs, configure `NOPASSWD` on the remote host as shown below.

## Configure on Remote Host

```bash
sudo visudo -f /etc/sudoers.d/<username>
```

Choose one scope (`<username>` from `whoami`):

- **Option A (Least-privilege, shared hosts):**
  ```sudoers
  <username> ALL=(ALL) NOPASSWD: /usr/bin/apt-get, /usr/bin/apt
  ```
- **Option B (Full access, dedicated dev hosts):**
  ```sudoers
  <username> ALL=(ALL:ALL) NOPASSWD: ALL
  ```

Set permissions:

```bash
sudo chmod 0440 /etc/sudoers.d/<username>
```

## Pitfalls

- Filenames in `/etc/sudoers.d/` containing `.` or `~` (e.g. `alice.conf`) are ignored by `sudo`.
- If editing `/etc/sudoers` instead, put the rule **after** `%sudo ALL=(ALL:ALL) ALL` (last match wins).

## Verify & Revoke

```bash
# On remote host:
sudo -k && sudo -n true

# From local machine:
ssh -o BatchMode=yes <host> 'sudo -n true'

# Revoke:
sudo rm /etc/sudoers.d/<username>
```
