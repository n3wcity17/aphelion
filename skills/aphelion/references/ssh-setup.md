# SSH & `~/.ssh/config` Setup

Aphelion intentionally keeps all authentication, key management, bastion hops,
and user permissions outside the skill. If `ssh <host>` works non-interactively
from your terminal, Aphelion works.

## Recommended `~/.ssh/config` Entry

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

Why `ControlMaster auto` + `ControlPersist 10m` helps:
- `aphelion.sh` runs multiple short `ssh` / `rsync` calls during an edit → build
  → test loop. Connection multiplexing eliminates repeated TLS/SSH handshakes
  and keeps each round-trip fast.

## Verify Non-Interactive Access

`aphelion.sh` always passes `-o BatchMode=yes -o ConnectTimeout=10` so an agent
never hangs waiting for a password or passphrase prompt.

Test your host alias before using Aphelion:

```bash
ssh -o BatchMode=yes u26 true
```

If this exits `0` with no prompt, your SSH setup is ready.

## Troubleshooting

- **Permission denied (publickey):** Ensure your public key is in
  `~/.ssh/authorized_keys` on the remote host and `ssh-agent` has your key
  loaded (`ssh-add -l`) if the key has a passphrase.
- **Host key verification failed:** Run `ssh u26` manually once from your local
  terminal to inspect and accept the host fingerprint into `~/.ssh/known_hosts`.
- **Sandboxed agent environments:** Ensure the runtime allows outbound SSH to
  your target host and access to `~/.ssh` / `SSH_AUTH_SOCK`, or approve the
  command when prompted.
