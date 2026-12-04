# Aphelion

**Aphelion** is a lightweight Antigravity plugin and `SKILL.md` workflow for remote Linux development using `rsync` + `ssh`.

Instead of running a heavy remote IDE backend for everyday coding, Aphelion enables an autonomous agent loop:

> **Edit locally → Sync via `rsync` (or `--tar`) → Compile & test remotely over `ssh` → Read logs & fix errors**

---

## Why Aphelion?

| Dimension | CLion Remote (JVM Backend + Thin Client) | Antigravity + Aphelion (`rsync` + `ssh` Skill) | Manual `rsync` + `ssh` |
| --- | --- | --- | --- |
| **Driver** | Human in GUI with IDE AST & indexing | **Agent autonomous loop**: edit → sync → build/test → read stderr → fix | Human runs commands manually |
| **Sync** | Source lives on remote host | Rule-bound `rsync` with `.aphelionignore`, `--exclude`, dry-run checks, `--delete` off by default, and `--tar` fallback | Easy to forget excludes or mis-delete |
| **Multi-host & C/S** | Single remote toolchain per config | `-H <host>` / `-p <profile>` switching, role-based `--exclude`, and `bg` daemon management | Manual SSH scripts per host |
| **Build & Test** | GUI CMake profiles & tool windows | `--debug` / `--release` / `--build-dir` / `--target` switching with scoped + history logs | Manual log inspection |
| **Debugging** | Interactive breakpoints, variable/memory/thread views | Logs, unit tests, `bg` service logs, and `gdb --batch` backtraces | Interactive terminal `gdb`/`lldb` |
| **Footprint** | Heavy (client rendering + remote JVM backend) | **Minimal**: no local toolchain or remote IDE backend needed | Zero runtime overhead |

---

## Design Philosophy: Delegate Auth to `~/.ssh/config`

Aphelion does **not** store passwords, SSH keys, or permission logic inside the skill or scripts.

- Configure your remote host alias once in `~/.ssh/config` using key-based authentication (for example, `ssh u26` connects with zero prompts).
- All host permissions, jump hosts, ports, and keys are managed by SSH and the remote OS.
- `aphelion.sh` enforces `BatchMode=yes` so agent runs fail fast instead of hanging on SSH prompts (use `exec --tty` when an interactive remote PTY is needed, e.g. interactive `sudo`).

See [skills/aphelion/references/ssh-setup.md](./skills/aphelion/references/ssh-setup.md) for a recommended `~/.ssh/config` setup with `ControlMaster`.

---

## Repository Structure

```text
aphelion/
├── plugin.json                              # Antigravity plugin manifest
├── bin/
│   └── aphelion                             # Short symlink -> skills/aphelion/scripts/aphelion.sh
├── .aphelion.env.example                    # Per-project config template
├── .aphelionignore                          # Default rsync exclude patterns
├── .gitignore
├── skills/
│   └── aphelion/
│       ├── SKILL.md                         # Antigravity skill instructions
│       ├── scripts/
│       │   └── aphelion.sh                  # Portable Bash 3.2+ rsync+ssh CLI
│       └── references/
│           ├── ssh-setup.md                 # ~/.ssh/config & key auth guide
│           ├── remote-sudo.md               # Optional remote NOPASSWD sudo guide
│           └── workflows.md                 # Multi-host, release, bg daemons, gdb --batch
└── tests/
    └── test_aphelion.sh                     # Offline mock test suite
```

---

## Installation in Antigravity

### Option 1: Install as an Antigravity Plugin (recommended)

Clone or symlink this repository into `~/.gemini/config/plugins/aphelion`:

```bash
git clone https://github.com/n3wcity17/aphelion.git ~/.gemini/config/plugins/aphelion
```

### Option 2: Install just the Skill

Copy or symlink `skills/aphelion` into your global skills directory or a specific project:

```bash
# Global skill
ln -s /path/to/aphelion/skills/aphelion ~/.gemini/config/skills/aphelion

# Or project-local skill
mkdir -p .agents/skills
ln -s /path/to/aphelion/skills/aphelion .agents/skills/aphelion
```

### Optional: Global `aphelion` Short Command

Symlink the CLI into `~/.local/bin/aphelion` (ensure `~/.local/bin` is on your `PATH`):

```bash
mkdir -p ~/.local/bin
ln -sf ~/.gemini/config/plugins/aphelion/skills/aphelion/scripts/aphelion.sh ~/.local/bin/aphelion
```

---

## Quick Start

1. **Verify SSH key auth works non-interactively:**

   ```bash
   ssh -o BatchMode=yes u26 true
   ```

2. **Initialize config in your project root:**

   ```bash
   aphelion init
   # Or: ./bin/aphelion init
   ```

   Edit `.aphelion.env` (gitignored) to set `APHELION_HOST` (e.g. `u26`) and `APHELION_REMOTE_DIR` (e.g. `~/workspace/my-project`).
   For multi-host setups, create `.aphelion.<profile>.env` (e.g., `.aphelion.u25.env`, `.aphelion.u26.env`) and switch with `-p <profile>` (or `-H <host>`).

3. **Run the read-only checks:**

   ```bash
   aphelion check
   aphelion status
   ```

4. **Sync, build, and test:**

   ```bash
   aphelion build
   aphelion test
   # Release build with separate log:
   aphelion build --release --target my_server --log-name release-server
   ```

5. **Run background services for Client/Server testing:**

   ```bash
   aphelion -p u25 bg start --name server -- ./cmake-build-debug/test_server
   aphelion -p u26 exec --log client -- ./cmake-build-debug/test_client
   aphelion -p u25 bg logs server
   aphelion -p u25 bg stop server
   ```

---

## Configuration (`.aphelion.env`)

Environment variables override values in `.aphelion.env` (or `-p <profile>` -> `.aphelion.<profile>.env`, or `-c <file>` / `$APHELION_CONFIG`); CLI flags override both.

| Variable | Default | Description |
| --- | --- | --- |
| `APHELION_HOST` | *(required)* | Host alias in `~/.ssh/config` (e.g., `u26`) |
| `APHELION_REMOTE_DIR` | *(required)* | Target project directory on remote host (e.g., `~/workspace/aphelion`) |
| `APHELION_BUILD_TYPE` | `Debug` | Default CMake build type (`Debug` / `Release`) |
| `APHELION_BUILD_DIR` | `cmake-build-debug` | Default build directory name |
| `APHELION_CMAKE_ARGS` | `""` | Extra arguments appended to `cmake -B ...` |
| `APHELION_BUILD_CMD` | `""` *(auto CMake)* | Custom build command; leave empty to enable `--debug`/`--release`/`--build-dir`/`--target` |
| `APHELION_TEST_CMD` | `""` *(auto CTest)* | Custom test command; leave empty to follow `--debug`/`--release`/`--build-dir` |
| `APHELION_RSYNC_DELETE` | `false` | Set `"true"` only if you want `push` to delete remote files missing locally |
| `APHELION_EXCLUDES_FILE` | `.aphelionignore` | Exclude patterns file passed via `--exclude-from` |
| `APHELION_EXCLUDES` | `""` | Space-separated extra exclude patterns (useful in profile files) |
| `APHELION_LOG_DIR` | `.aphelion-logs` | Relative remote directory for build/test/exec/bg logs |
| `APHELION_SSH_OPTS` | `""` | Optional extra flags passed to `ssh` |

---

## CLI Commands

| Command | Mode | Description |
| --- | --- | --- |
| `init` | Local write | Create `.aphelion.env` and `.aphelionignore` if missing |
| `check` | Read-only | Check `BatchMode=yes` SSH, remote OS, `rsync`, and remote dir |
| `status [--exclude <pat>]` | Read-only | Show active config, `rsync --dry-run` diff, and remote log timestamps |
| `push [--dry-run] [--delete] [--tar] [--exclude <pat>] [subpath]` | Sync L → R | Sync local project (or subpath) to `APHELION_REMOTE_DIR` |
| `pull [--dry-run] [--exclude <pat>] [subpath]` | Sync R → L | Pull remote files to local (never passes `--delete`) |
| `build [--no-sync] [--tar] [--debug\|--release] [--build-dir <d>] [--target <t>] [--log-name <n>] [--exclude <pat>] [-- args...]` | Sync + Remote | Sync and build remotely with scoped/latest log capture |
| `test [--sync] [--tar] [--debug\|--release] [--build-dir <d>] [--log-name <n>] [--exclude <pat>] [-- args...]` | Remote | Run tests remotely with log capture |
| `exec [--sync] [--tar] [-t\|--tty] [--log <n>] [--exclude <pat>] -- <cmd...>` | Remote | Run an arbitrary command inside `APHELION_REMOTE_DIR` |
| `bg start [--name <n>] [--sync] [--tar] [--exclude <pat>] -- <cmd...>` | Remote | Launch detached background service (`setsid` + PID + log) |
| `bg status [name]` | Read-only | Inspect background service status |
| `bg logs [name] [lines]` | Read-only | Tail background service log |
| `bg stop [name\|--all] [--force]` | Remote | Stop background service (`SIGTERM`, or `SIGKILL` with `--force`) |
| `logs [build\|test\|list\|name] [lines]` | Read-only | Tail remote log file or list logs (default: `build`, 100 lines) |

All commands accept `-H / --host <alias>`, `-p / --profile <name>`, and `-c / --config <file>` either before or after `<command>`.

---

## Development & Tests

Run the offline mock test suite (uses temporary mock `ssh` and `rsync` binaries; no remote host required):

```bash
./tests/test_aphelion.sh
```

## License

[MIT](./LICENSE)
