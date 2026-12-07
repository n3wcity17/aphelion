# Host Setup (`~/.ssh/config` & Remote `sudo`)

## SSH Config (`~/.ssh/config`)

```sshconfig
Host <alias>
  HostName <ip-or-hostname>
  User <remote-user>
  Port 22
  IdentityFile ~/.ssh/id_ed25519
  IdentitiesOnly yes
  ControlMaster auto
  ControlPath ~/.ssh/cm-%r@%h:%p
  ControlPersist 10m
  ServerAliveInterval 30
```

Verify: `ssh -o BatchMode=yes <alias> true`
- `publickey` error: add key to remote `~/.ssh/authorized_keys` and check `ssh-add -l`.
- `Host key verification failed`: run `ssh <alias>` once interactively.

## Remote `NOPASSWD` `sudo`

```bash
sudo visudo -f /etc/sudoers.d/<user>   # syntax-checked; no '.' or '~' in filename
```

- **Shared host (least privilege):** `<user> ALL=(ALL) NOPASSWD: /usr/bin/apt-get, /usr/bin/apt`
- **Dedicated dev host:** `<user> ALL=(ALL:ALL) NOPASSWD: ALL`
- If editing `/etc/sudoers` directly, place after `%sudo`.

```bash
sudo chmod 0440 /etc/sudoers.d/<user>
sudo -k && sudo -n true   # verify (revoke with: sudo rm /etc/sudoers.d/<user>)
```
