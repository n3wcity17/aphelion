# Aphelion

Lightweight Antigravity plugin and portable Bash 3.2+ CLI (`rsync` + `ssh`) for autonomous remote Linux development. Authentication and host permissions are delegated entirely to `~/.ssh/config` (`BatchMode=yes`).

## Installation

```bash
# 1. Install as an Antigravity plugin
git clone https://github.com/n3wcity17/aphelion.git ~/.gemini/config/plugins/aphelion

# 2. Optional: expose `aphelion` on PATH
mkdir -p ~/.local/bin
ln -sf ~/.gemini/config/plugins/aphelion/skills/aphelion/scripts/aphelion.sh ~/.local/bin/aphelion
```

## Quick Start

```bash
ssh -o BatchMode=yes <host-alias> true   # Verify non-interactive SSH key auth
aphelion init                            # Create .aphelion.env and .aphelionignore
# Edit .aphelion.env to set APHELION_HOST and APHELION_REMOTE_DIR
aphelion check && aphelion status
aphelion build && aphelion test
```

For multi-host profiles (`-p <profile>` -> `.aphelion.<profile>.env`), role-specific `--exclude`, `--debug`/`--release`/`--target`, background daemons (`bg start|status|logs|stop`), and `--tar` fallback, run:

```bash
./bin/aphelion --help
```

See [.aphelion.env.example](./.aphelion.env.example) for all configuration variables and defaults, and [host-setup.md](./skills/aphelion/references/host-setup.md) for `~/.ssh/config` `ControlMaster` and remote `NOPASSWD` `sudo` setup.

## Development & Tests

```bash
./tests/lint_repo.sh && ./tests/test_aphelion.sh
```

## License

[MIT](./LICENSE)
