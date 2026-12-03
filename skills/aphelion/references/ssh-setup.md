# SSH & `~/.ssh/config` Setup

## Host Config (`~/.ssh/config`)

```sshconfig
Host u26
  HostName <remote-ip-or-hostname>
  User <remote-user>
  Port 22
  IdentityFile ~/.ssh/id_ed25519
  IdentitiesOnly yes
  ControlMaster auto
  ControlPath ~/.ssh/cm-%r@%h:%p
  ControlPersist 10m
  ServerAliveInterval 30
  ServerAliveCountMax 3
```

`ControlMaster auto` + `ControlPersist 10m` reuses the connection across rapid `ssh`/`rsync` calls.

## Verify

```bash
ssh -o BatchMode=yes u26 true
```

## Troubleshooting

- **Permission denied (publickey):** Add your public key to `~/.ssh/authorized_keys` on the remote host and ensure `ssh-agent` has your key (`ssh-add -l`).
- **Host key verification failed:** Run `ssh <host>` manually once to accept the fingerprint into `~/.ssh/known_hosts`.
- **Sandboxed agent runtime:** Ensure the runtime permits outbound SSH and access to `~/.ssh` / `SSH_AUTH_SOCK`.
